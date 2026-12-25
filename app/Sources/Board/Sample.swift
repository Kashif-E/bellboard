import Buddies
import Foundation
import Screen

/// The board from the design, with a pretend engine behind it. For pictures, and for trying the window out.
@MainActor
public enum Sample {
    public enum Scene: String, CaseIterable, Sendable {
        case main, read, review, everything, ask, choose, failed, split, voice, night, reviewNight, start, resume, agents, agentsNight
        public var isDark: Bool { self == .night || self == .reviewNight || self == .agentsNight }
    }

    public static func model(_ scene: Scene) -> BoardModel {
        let pretend = Pretend()
        // It is always four minutes past ten on that Thursday.
        let clock = Clockwork(now: { Pretend.now })
        let model = BoardModel(send: { command in pretend.hear(command) }, clock: clock, listener: Ear())
        pretend.answer = { [weak model] event in model?.hear(event) }
        var sessions = Pretend.sessions
        if scene == .agents || scene == .agentsNight { sessions[0].work = Pretend.work }
        if scene == .everything {
            sessions = sessions.map { session in
                guard case .permission(var ask)? = session.ask else { return session }
                var session = session
                ask.why = "May it run the booking migration on staging?"
                session.ask = .permission(ask)
                return session
            }
        }
        // Where each one was left. In the design only two have something new in them.
        let front: [SessionID] = switch scene {
        case .ask: ["harbour-site"]
        case .read: ["invoice-api"]
        case .choose: ["photo-import"]
        case .failed: ["notes-sync"]
        case .split: ["recipe-box", "harbour-site"]
        default: ["recipe-box"]
        }
        var kept = BoardModel.Kept()
        kept.panes = Panes(front.count > 1 ? .row(front.map { .init(0.5, .pane($0)) }) : .pane(front[0]))
        kept.front = front.last
        let notes: JSON
        do { notes = try JSON(kept) } catch {
            log.error("writing the sample's notes failed: \(String(describing: error), privacy: .public)")
            notes = .null
        }
        pretend.sessions = sessions
        model.hear(.hello(sessions: sessions, ui: notes))
        for session in sessions { model.hear(.items(id: session.id, from: 0, items: Pretend.items[session.id] ?? [])) }
        if let fox = model.talks["recipe-box"] { (fox.mark, fox.place) = (5, .end) }

        switch scene {
        case .review, .reviewNight: model.read("/work/recipe-box/TimerStore.swift", of: "recipe-box")
        case .everything: model.perform(.catchUp)
        case .agents, .agentsNight: model.perform(.details)
        case .start: model.perform(.newSession)
        case .resume: model.perform(.resume)
        case .voice:
            model.pretendVoice(Voice(
                id: "recipe-box", stage: .listening, settled: "Yes, and play a soft chime when the timer", guess: "ends",
                levels: [5, 9, 14, 8, 18, 24, 16, 10, 20, 26, 17, 9, 13, 22, 15, 7, 11, 19, 25, 14, 8, 16, 21, 12, 6, 10, 17, 23, 13, 7, 9, 5].map { ($0 - 5) / 21 }))
        default: break
        }
        return model
    }
}

/// Answers as the engine would, from memory.
@MainActor
private final class Pretend {
    var answer: (Event) -> Void = { _ in }
    var sessions: [Session] = []
    private var counts: [SessionID: Int] = [:]

    func hear(_ command: Command) {
        switch command {
        case .folders:
            answer(.folders(Self.folders.map { folder in
                var folder = folder
                folder.earlier.removeAll { one in sessions.contains { $0.id == one.id } }
                return folder
            }))
        case .changes(let id): answer(.changes(id: id, files: id == "recipe-box" ? Self.changes : []))
        case .seen(let id): change(id) { ($0.unread, $0.seen) = (false, self.count(id)) }
        case .say(let id, let text, let files):
            add(id, .you(text: text, files: files))
            work(id, "Reading your message")
        case .answer(let id, _, let reply):
            if case .choose(let answers) = reply { add(id, .you(text: answers.flatMap(\.self).joined(separator: ", "), files: [])) }
            if case .deny = reply { change(id) { ($0.state, $0.ask, $0.line) = (.stopped, nil, "Not run") } } else { work(id, "Carrying on") }
        case .stop(let id): change(id) { ($0.state, $0.line, $0.touched) = (.stopped, "Stopped", Self.at(0)) }
        case .mode(let id, let mode): change(id) { $0.mode = mode }
        case .stopJob(let id, let job):
            change(id) { session in
                for at in session.work.indices where session.work[at].id == job { (session.work[at].state, session.work[at].line, session.work[at].until) = (.stopped, "", Self.at(0)) }
            }
        case .close(let id):
            sessions.removeAll { $0.id == id }
            answer(.closed(id: id))
        case .open(let id, let folder, let resume, let copy, let say, let mode):
            let twice = sessions.count { $0.folder == folder }
            var new = Self.session(id, .next(for: folder, here: sessions.map(\.buddy)), .ready, "Ready", 0)
            (new.folder, new.copy, new.branch, new.mode) = (folder, copy, copy ? nil : "main", mode ?? .ask)
            new.name = folder.fileName + (twice > 0 ? " \(twice + 1)" : "")
            sessions.insert(new, at: 0)
            if resume, let one = Self.folders.flatMap(\.earlier).first(where: { $0.id == id }) { new.title = one.title }
            answer(.session(new))
            if let title = new.title { add(id, .you(text: title, files: [])); add(id, Self.say("Done. Tell me what comes next.")) }
            if let say { hear(.say(id: id, text: say, files: [])) }
        case .terminal(let id, let on, _, let columns, let lines):
            change(id) { $0.terminal = on }
            if on { answer(.screen(id: id, Self.screen(columns, lines))) }
        default: break
        }
    }

    private func change(_ id: SessionID, _ body: (inout Session) -> Void) {
        guard let at = sessions.firstIndex(where: { $0.id == id }) else { return }
        body(&sessions[at])
        answer(.session(sessions[at]))
    }

    private func count(_ id: SessionID) -> Int { counts[id] ?? Self.items[id]?.count ?? 0 }

    private func add(_ id: SessionID, _ item: Item) {
        let count = count(id)
        counts[id] = count + 1
        answer(.items(id: id, from: count, items: [item]))
    }

    private func work(_ id: SessionID, _ line: String) {
        change(id) { ($0.state, $0.ask, $0.line, $0.since, $0.touched) = (.working, nil, line, Self.at(0), Self.at(0)) }
    }

    // MARK: What it remembers

    /// Thursday 24 December 2026, 10:04 where you are.
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 10, minute: 4)) ?? .now
    static func at(_ minutesAgo: Double) -> Double { (now.timeIntervalSince1970 - minutesAgo * 60) * 1000 }

    static func session(_ name: String, _ buddy: Buddy, _ state: Session.State, _ line: String, _ ago: Double) -> Session {
        Session(
            id: name, name: name, folder: "/work/\(name)", branch: "main", copy: false, title: nil, buddy: buddy, state: state, line: line, gist: "",
            since: at(ago), touched: at(ago), unread: false, seen: items[name]?.count ?? 0, ask: nil, plan: [], files: [], terminal: false, mode: .ask)
    }

    static let sessions: [Session] = {
        var fox = session("recipe-box", .fox, .working, "Running every test", 2)
        (fox.branch, fox.mode) = ("cook-mode", .edits)
        fox.plan = [
            PlanStep(text: "Keep the screen awake while cooking", state: .done), PlanStep(text: "Let it sleep again on leaving", state: .done),
            PlanStep(text: "Keep the timer going when locked", state: .done), PlanStep(text: "Run every test", state: .now),
        ]
        fox.files = changes.map { FileNote(path: $0.path, name: $0.name, added: $0.added, removed: $0.removed) }

        var rabbit = session("harbour-site", .rabbit, .asking, "", 6)
        rabbit.branch = "bookings"
        rabbit.ask = .permission(.init(
            id: "migrate", title: "Run this on staging?", why: nil, detail: "npm run migrate -- --env staging", lines: [], always: "Always allow commands that start with `npm run migrate`"))
        rabbit.plan = [
            PlanStep(text: "Write the migration", state: .done), PlanStep(text: "Try it on staging", state: .now), PlanStep(text: "Update the booking form", state: .todo),
        ]
        rabbit.files = [
            FileNote(path: "/work/harbour-site/add_guest_count.sql", name: "add_guest_count.sql", added: 14, removed: 0),
            FileNote(path: "/work/harbour-site/bookings.ts", name: "bookings.ts", added: 22, removed: 9),
        ]

        var robot = session("invoice-api", .robot, .ready, "Found why the list is slow", 52)
        (robot.unread, robot.seen) = (true, 0)
        robot.gist = "Found why the invoice list is slow. It suggests one small change first."

        var frog = session("notes-sync", .frog, .failed, "Stopped: 2 tests failed", 24)
        frog.branch = "conflicts"
        frog.ask = .questions(id: "words", [Question(title: "Compare words instead of whole lines?", options: [
            Choice(label: "Go ahead", note: "Changes Merge.kt, then runs every test again."),
            Choice(label: "Not now", note: "Leaves the code as it is, with the two tests failing."),
        ], several: false)])

        var ghost = session("photo-import", .ghost, .asking, "", 12)
        ghost.ask = .questions(id: "photos", [Question(title: "What should happen to the duplicates?", options: [
            Choice(label: "Move them to a folder", note: "Nothing is deleted. You can look through them first."),
            Choice(label: "Keep the largest copy", note: "The smaller copies go to the Trash."),
            Choice(label: "Leave them where they are", note: "Only write the list to duplicates.csv."),
        ], several: false)])

        return [fox, rabbit, robot, frog, ghost, session("weather-widget", .bear, .asleep, "Closed", 60 * 46)]
    }()

    static let work: [Job] = {
        @MainActor func agent(_ id: String, _ name: String, _ state: Job.State, _ line: String, _ ago: Double, _ took: Double? = nil) -> Job {
            Job(id: id, kind: .agent, name: name, state: state, line: line, since: ago > 0 ? at(ago) : 0, until: took.map { at(ago - $0) }, phases: [])
        }
        return [
            agent("timers", "Look for other timers that stop", .done, "The egg timer has the same fault", 1.8, 0.7),
            agent("phones", "Try it on an older phone", .running, "Reading TimerStore.swift", 0.6),
            Job(id: "review", kind: .workflow, name: "Review every change", state: .running, line: "Review, 1 of 3 done", since: at(1.4), until: nil, phases: [
                .init(title: "Read", jobs: [agent("1", "Read: views", .done, "", 1.4, 0.4), agent("2", "Read: store", .done, "", 1.4, 0.3)]),
                .init(title: "Review", jobs: [
                    agent("3", "Review: battery", .done, "Holding the screen awake is let go in time", 0.9, 0.5), agent("4", "Review: wording", .running, "Reading CookModeView.swift", 0.9),
                    agent("5", "Review: tests", .waiting, "", 0),
                ]),
                .init(title: "Sum up", jobs: []),
            ]),
            Job(id: "watch", kind: .command, name: "Watch the test phone’s log", state: .running, line: "", since: at(12), until: nil, phases: []),
        ]
    }()

    private static func step(_ label: String, _ note: String, _ icon: Step.Icon, _ lines: [String], paths: [String] = [], failed: Bool = false) -> Step {
        Step(id: label + note, icon: icon, label: label, note: note, running: false, failed: failed, lines: lines, paths: paths)
    }

    private static func you(_ text: String) -> Item { .you(text: text, files: []) }
    private static func say(_ text: String) -> Item { .say(text: text, live: false) }

    static let items: [SessionID: [Item]] = [
        "recipe-box": [
            you("The screen dims while I’m cooking. Keep it awake in cook mode, and only there."),
            say("The timer view is the only place that knows you’re cooking. I’ll hold the screen awake from there and let it go as soon as you leave."),
            .steps([
                step("Edited 2 files", "+20", .edit, ["CookModeView.swift", "ScreenAwake.swift"], paths: ["/work/recipe-box/CookModeView.swift", "/work/recipe-box/ScreenAwake.swift"]),
                step("Ran the tests", "41 passed", .run, ["swift test", "41 tests passed in 6.2 seconds"]),
            ]),
            say("Done. I noticed one more thing: the timer stops if you lock the phone. Shall I fix that too?"),
            you("Yes, do it"),
            .steps([step("Edited TimerStore.swift", "+8 −8", .edit, ["Saves the end time instead of counting seconds"], paths: ["/work/recipe-box/TimerStore.swift"])]),
            say("The timer now remembers when it should end instead of counting down, so locking the phone no longer stops it. I’m running every test before I call it finished."),
        ],
        "harbour-site": [
            you("Move the booking table to the new layout, on staging first."),
            say("The migration is ready. It adds two columns and fills them from the old one, so nothing is lost."),
            .steps([step("Wrote the migration", "+14", .edit, ["add_guest_count.sql"], paths: ["/work/harbour-site/add_guest_count.sql"])]),
            say("I’d like to run it on staging now. It can be undone."),
        ],
        "invoice-api": [
            you("The invoice list takes ages to open. Find out why before you change anything."),
            .steps([
                step("Read 6 files", "", .read, ["invoices/views.py", "invoices/models.py", "and 4 more"]),
                step("Timed the page", "3.1 seconds", .run, ["201 queries", "2.9 seconds of it in the database"]),
            ]),
            say("""
            The list loads every line of every invoice just to show a total. That is where almost all the time goes.

            ## What happens now

            Opening the page asks for the invoices once, and then asks again for each one. With 200 invoices on the page, that is 201 trips to the database.

            ```python
            for invoice in invoices:
                invoice.total = sum(line.price for line in invoice.lines)
            ```

            ## What I would change

            - Ask the database for all the totals in a single query.
            - Load the lines only when someone opens an invoice.
            - Leave the sort order alone, because the export relies on it.

            The first change is small and brings most of the gain. The second touches the invoice page, so I would do it separately. Shall I start with the first?
            """),
        ],
        "notes-sync": [
            you("When two people edit the same note, keep both versions and let them choose."),
            .steps([
                step("Edited 3 files", "+66 −12", .edit, ["Merge.kt", "NoteStore.kt", "ConflictView.kt"], paths: ["/work/notes-sync/Merge.kt"]),
                step("Ran the tests", "2 of 58 failed", .run, [
                    "MergeTest: same line, both edited", "  expected 2 versions, found 1", "MergeTest: edit against delete", "  expected the edit to stay, it was removed",
                ], failed: true),
            ]),
            say("Both versions are kept when the edits are in different places. When both people change the same line, my merge still drops one of them."),
            say("The cause is in Merge.kt: it compares whole lines and keeps the newer one. Comparing the words instead should fix both tests."),
        ],
        "photo-import": [
            you("Find duplicate photos in the import, but don’t delete anything yet."),
            .steps([step("Compared the photos", "212 duplicates", .run, ["3,480 photos read", "212 are copies of another photo"])]),
            say("I found 212 duplicates. Most are the same picture saved twice at different sizes, once by the camera and once by the messages app."),
        ],
        "weather-widget": [
            you("Make the text larger on the small widget."),
            say("Done. The temperature is larger and the city name moves below it."),
        ],
    ]

    static let folders: [Folder] = [
        Folder(path: "/work/tide-tables", name: "tide-tables", used: at(60 * 24), open: false, git: true, earlier: [
            .init(id: "tide-1", title: "Round the times to the minute", said: "the times on the tide page have seconds, nobody needs those", used: at(60 * 24), elsewhere: nil),
            .init(id: "tide-2", title: "Add the harbour at Falmouth", said: "can you add falmouth too", used: at(60 * 72), elsewhere: nil),
        ]),
        Folder(path: "/work/recipe-box", name: "recipe-box", used: at(2), open: true, git: true, earlier: [
            .init(id: "recipe-1", title: "Sort the shopping list by aisle", said: "I walk past the milk three times", used: at(60 * 72), elsewhere: nil),
            .init(id: "recipe-2", title: "Halve a recipe without odd numbers", said: "0.5 eggs is not a thing", used: at(60 * 50), elsewhere: nil),
            .init(id: "recipe-3", title: "Import recipes from a photo", used: at(60 * 24 * 12), elsewhere: nil),
        ]),
        Folder(path: "/work/garden-notes", name: "garden-notes", used: at(60 * 24 * 9), open: false, git: true, earlier: [
            .init(id: "garden-1", title: "When to plant what, by month", said: "make a page I can print and hang in the shed", used: at(60 * 24 * 9), elsewhere: nil),
            .init(id: "garden-2", title: "Find the photo of the blue iris", used: at(60 * 5), elsewhere: "Terminal"),
        ]),
    ]

    static let changes: [Change] = [
        change("CookModeView.swift", "Cook mode takes hold of the screen when it opens and lets go when it closes, however you leave.", from: 11, """
             struct CookModeView: View {
                 let recipe: Recipe
            +    let awake: ScreenAwake
             
                 var body: some View {
                     TimerList(recipe.timers)
                         .padding()
            +            .onAppear { awake.hold() }
            +            .onDisappear { awake.release() }
                 }
             }
            """),
        change("ScreenAwake.swift", "A small helper that keeps the screen on for as long as something holds it, and no longer.", from: 1, """
            +final class ScreenAwake {
            +    private var holders = 0
            +
            +    func hold() {
            +        holders += 1
            +        apply()
            +    }
            +
            +    func release() {
            +        holders = max(0, holders - 1)
            +        apply()
            +    }
            +
            +    private func apply() {
            +        screen.staysOn = holders > 0
            +    }
            +}
            """),
        change(
            "TimerStore.swift",
            "The timer used to subtract a second at a time, which stops when the phone locks. It now saves the moment it should end.", from: 18, """
             final class TimerStore {
            -    private var secondsLeft = 0
            +    private var endsAt: Date?
             
                 func start(seconds: Int) {
            -        secondsLeft = seconds
            -        tick()
            +        endsAt = clock.now + Double(seconds)
            +        save(endsAt)
                 }
             
            -    private func tick() {
            -        secondsLeft -= 1
            -        if secondsLeft == 0 { ring() }
            -        else { again(after: 1) }
            -    }
            +    var secondsLeft: Int {
            +        guard let endsAt else { return 0 }
            +        let left = endsAt - clock.now
            +        return max(0, Int(left.rounded(.up)))
            +    }
             }
            """),
    ]

    private static func change(_ name: String, _ why: String, from first: Int, _ text: String) -> Change {
        var number = first - 1
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Line in
            let mark: Line.Mark = switch line.first { case "+": .added; case "-": .removed; default: .same }
            if mark != .removed { number += 1 }
            return Line(mark: mark, number: mark == .removed ? 0 : number, text: String(line.dropFirst()))
        }
        return Change(
            path: "/work/recipe-box/\(name)", name: name, added: lines.count { $0.mark == .added }, removed: lines.count { $0.mark == .removed }, why: why, lines: lines)
    }

    private static func screen(_ columns: Int, _ lines: Int) -> Frame {
        let words = ["Claude’s own screen", "", "This is a sample, so nothing runs here."]
        return Frame(
            columns: columns, lines: lines,
            rows: (0..<lines).map { at in words.indices.contains(at) && !words[at].isEmpty ? [.init(at: 0, cells: words[at].count, text: words[at])] : [] },
            cursor: .init(column: 0, line: 4, shape: .block), back: 0)
    }
}

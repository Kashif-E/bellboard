import AppKit
import SwiftUI
@testable import Board
@testable import Buddies

/// Hears what the film says, and never opens the microphone.
final class FilmEar: Listener, @unchecked Sendable {
    private var out: AsyncStream<Ear.Heard>.Continuation?
    private var words = ""
    func start(names: [String]) async -> AsyncStream<Ear.Heard> {
        let (stream, out) = AsyncStream.makeStream(of: Ear.Heard.self)
        self.out = out
        out.yield(.listening)
        return stream
    }
    @MainActor func tell(_ heard: Ear.Heard) {
        if case .words(let settled, let guess) = heard { words = (settled + " " + guess).trimmingCharacters(in: .whitespaces) }
        out?.yield(heard)
    }
    func finish() async { out?.yield(.done(words)); out?.finish() }
    func cancel() async { out?.finish() }
}

struct Spoken: Codable {
    struct Word: Codable { let word: String, at: Double }
    let words: [Word], levels: [Double], from: Double, each: Double
    /// How much later the night begins than it did in the first script.
    let late: Double
}

@MainActor final class Backstage {
    var evening = false
    /// The last thing the window asked of the engine.
    var last: Command?
}

@MainActor enum Script {
    /// Without the lines that came later.
    static let length = 95.6

    static func board() -> (BoardModel, Pretend, FilmEar, Backstage) {
        let crew = Pretend(), ear = FilmEar(), stage = Backstage()
        let clock = Clockwork(now: { stage.evening ? Pretend.now.addingTimeInterval(12.6 * 3600) : Pretend.now })
        var hear: (Event) -> Void = { _ in }
        let model = BoardModel(send: { command in
            stage.last = command
            if case .terminal(let id, true, _, let columns, let lines) = command {
                crew.change(id) { $0.terminal = true }
                hear(.screen(id: id, Crew.screen(columns, lines)))
            } else { crew.hear(command) }
        }, clock: clock, listener: ear)
        hear = { [weak model] in model?.hear($0) }
        crew.answer = { [weak model] in model?.hear($0) }
        // The day starts with everyone at work.
        var sessions = Pretend.sessions.map { session in
            var session = session
            session.seen = Pretend.items[session.id]?.count ?? 0
            switch session.id {
            case "harbour-site": (session.state, session.ask, session.line, session.since) = (.working, nil, "Writing the migration", Pretend.at(6))
            case "invoice-api": (session.state, session.unread, session.line, session.since) = (.working, false, "Timing the page", Pretend.at(4))
            case "notes-sync": (session.state, session.ask, session.line, session.since) = (.working, nil, "Running the tests", Pretend.at(3))
            case "photo-import": (session.state, session.ask, session.line, session.since) = (.working, nil, "Comparing 3,480 photos", Pretend.at(9))
            default: break
            }
            return session
        }
        sessions.insert(Crew.extra[0].0, at: 4)
        sessions.insert(Crew.extra[1].0, at: 6)
        crew.sessions = sessions
        var kept = BoardModel.Kept()
        (kept.panes, kept.front) = (Panes(.pane("recipe-box")), "recipe-box")
        let notes: JSON
        do { notes = try JSON(kept) } catch { fatalError("the board's notes could not be written: \(error)") }
        model.hear(.hello(sessions: sessions, ui: notes))
        for session in sessions {
            let items = Pretend.items[session.id] ?? Crew.extra.first { $0.0.id == session.id }?.1 ?? []
            model.hear(.items(id: session.id, from: 0, items: items))
        }
        return (model, crew, ear, stage)
    }

    static func play(_ d: Director, _ ear: FilmEar, _ stage: Backstage, _ spoken: Spoken) async throws {
        let model = d.model, crew = d.crew
        func original(_ id: SessionID) -> Session { Pretend.sessions.first { $0.id == id }! }
        func ask(_ id: SessionID) { crew.change(id) { ($0.state, $0.ask, $0.line, $0.touched) = (original(id).state, original(id).ask, original(id).line, Pretend.at(0)) } }
        func wide(_ at: Double, _ taking: Double = 1.2) { d.shot(at, taking, 640, 380, 1) }

        // Morning.
        d.shot(0, 0, 168, 300, 1.85)
        try await d.at(0)
        wide(2.5, 2.4)
        try await d.at(5.2)
        Crew.finish(crew, "invoice-api", "Found why the list is slow", unread: true)
        crew.change("invoice-api") { ($0.gist, $0.seen) = (original("invoice-api").gist, 0) }

        // The rabbit asks.
        try await d.at(7.75)
        ask("harbour-site")
        d.shot(7.5, 1.1, 330, 330, 1.45)
        try await d.key("⌘ J", "Next one waiting", .nextWaiting, at: 10.0)
        d.shot(10.1, 1.2, 740, 500, 1.4)
        d.show(12.9, 15.6)
        let yes = CGPoint(x: 552, y: 604)
        try await d.move(to: yes, by: 14.0, taking: 0.9)
        try await d.click(at: 14.28)
        d.check(stage.last == .answer(id: "harbour-site", ask: "migrate", reply: .allow), "the rabbit was not allowed once")
        crew.change("harbour-site") { $0.line = "Running it on staging" }
        wide(15.5, 1.1)

        // Everyone who waits, on one page.
        try await d.at(15.9)
        ask("notes-sync")
        try await d.at(16.4)
        ask("photo-import")
        try await d.key("⌘ E", "Catch up", .catchUp, at: 18.65)
        d.shot(18.9, 1.1, 780, 330, 1.22)
        d.show(19.9, 25.2)
        try await d.move(to: CGPoint(x: 640, y: 200), by: 21.0)
        try await d.click(at: 21.15)
        d.check(model.held["notes-sync"] != nil, "the frog was not answered")
        try await d.move(to: CGPoint(x: 640, y: 396), by: 22.1, taking: 0.7)
        try await d.click(at: 22.25)
        d.check(model.held["photo-import"] != nil, "the ghost was not answered")
        try await d.move(to: CGPoint(x: 1038, y: 338), by: 23.7, taking: 0.8)
        try await d.click(at: 23.95)
        d.check(model.held["photo-import"] == nil, "the answer was not taken back")
        wide(25.0, 1.1)

        // All of them.
        try await d.key("⌘ G", "Grid of all sessions", .grid, at: 26.95, for: 2.4)
        try await d.at(29.2)
        crew.change("notes-sync") { $0.line = "Comparing the words" }
        let bear = d.pane("weather-widget")
        d.shot(29.3, 1.1, bear.minX + 190, bear.minY + 10, 1.7)
        wide(31.3, 1.1)
        let robot = d.pane("invoice-api")
        d.show(32.2, 34.2)
        try await d.move(to: CGPoint(x: robot.midX, y: robot.midY + 30), by: 33.3)
        d.say("Double-click to come closer", 32.6, 34.1)
        try await d.click(at: 33.45, twice: true)
        d.check(model.single && model.front == "invoice-api", "the robot was not enlarged")
        try await d.key("⇧ ⌘ ↩", "And back", .enlargePane, at: 34.75, for: 1)
        try await d.key("⌥ ⌘ 2", "Two at once", .two, at: 36.15, for: 0.8)
        try await d.key("⌥ ⌘ 3", "Three at once", .three, at: 37.2, for: 0.45)
        try await d.key("⌥ ⌘ 4", "Four at once", .four, at: 37.85, for: 0.6)
        try await d.key("⌘ G", "Everyone", .grid, at: 38.75, for: 1.1)

        // Where you want them.
        try await d.at(40.3)
        model.perform(.one)
        d.show(41.2, 46.9)
        d.say("Drag the line between them", 45.0, 46.9)
        try await d.move(to: d.row("recipe-box"), by: 42.6, taking: 0.9)
        d.say("Drag a session anywhere", 42.4, 44.7)
        try await d.at(42.95)
        d.notes.presses.append([42.95, 44.4])
        d.press()
        try await d.move(to: CGPoint(x: 1120, y: 400), by: 44.3, taking: 1.15, dragging: true)
        try await d.at(44.42)
        d.release()
        try await Task.sleep(for: .milliseconds(80))
        d.check(model.panes.ids == ["invoice-api", "recipe-box"], "the fox did not land beside the robot")
        try await d.move(to: CGPoint(x: 780, y: 420), by: 45.2, taking: 0.6)
        try await d.at(45.25)
        d.notes.presses.append([45.25, 46.6])
        d.press()
        try await d.move(to: CGPoint(x: 690, y: 420), by: 46.5, taking: 1.15, dragging: true)
        try await d.at(46.6)
        d.release()

        // Reading what changed.
        try await d.at(47.3)
        crew.add("recipe-box", .steps([Crew.step("Ran every test", "43 passed", .run, ["swift test"])]))
        crew.add("recipe-box", .say(text: "The timer is fixed. It keeps going when the phone is locked, and every test passes.", live: false))
        Crew.finish(crew, "recipe-box", "The timer is fixed", unread: false)
        crew.change("recipe-box") { session in session.plan = session.plan.map { PlanStep(text: $0.text, state: .done) } }
        try await d.key("⇧ ⌘ ↩", "Enlarge", .enlargePane, at: 49.9, for: 1.2)
        d.shot(50.6, 1.4, 700, 420, 1.2)
        d.show(51.5, 58.0)
        try await d.move(to: CGPoint(x: 536, y: 344), by: 52.85, taking: 0.9)
        try await d.click(at: 52.95)
        d.check(model.review != nil, "the changes did not open")
        d.shot(53.1, 1.0, 830, 330, 1.25)
        try await d.move(to: CGPoint(x: 700, y: 728), by: 56.0, taking: 1.0)
        wide(55.6, 1.0)
        try await d.click(at: 56.15)
        d.check(model.review == nil, "the changes did not close")
        try await d.key("⌥ ⌘ P", "Plan and changes", .details, at: 56.75, for: 1.35)

        // Saying it.
        d.shot(58.2, 1.0, 640, 520, 1.35)
        try await d.key("⌘ R", "Talk", .talk, at: 58.95, for: 1.6)
        for step in 0..<spoken.levels.count {
            let time = spoken.from + Double(step) * spoken.each
            try await d.at(time)
            ear.tell(.level(spoken.levels[step]))
            let said = spoken.words.filter { $0.at <= time - 0.1 }.map(\.word)
            if !said.isEmpty { ear.tell(.words(settled: said.dropLast().joined(separator: " "), guess: said.last ?? "")) }
        }
        ear.tell(.words(settled: spoken.words.map(\.word).joined(separator: " "), guess: ""))
        d.notes.caps.append(.init(at: 62.75, until: 64.2, keys: "↩", words: "Send"))
        try await d.at(62.9)
        model.endVoice(.send)
        try await Task.sleep(for: .milliseconds(120))
        d.check(model.talks["recipe-box"]?.session.state == .working, "what was said was not sent")
        d.say("Turned into words on this Mac only", 64.4, 67.0)
        try await d.at(64.0)
        crew.change("recipe-box") { $0.line = "Adding the chime" }
        let reply = "I’ll add it where the timer ends, and leave the rest alone."
        let count = crew.count("recipe-box")
        crew.add("recipe-box", .say(text: "I’ll", live: true))
        for (at, _) in reply.split(separator: " ").enumerated().dropFirst() {
            try await d.at(64.0 + Double(at) * 0.11)
            model.hear(.items(id: "recipe-box", from: count, items: [.say(text: reply.split(separator: " ").prefix(at + 1).joined(separator: " "), live: true)]))
        }
        model.hear(.items(id: "recipe-box", from: count, items: [.say(text: reply, live: false)]))
        wide(66.6, 1.2)

        // Someone new.
        try await d.at(67.7)
        model.perform(.details)
        try await d.key("⌘ N", "New session", .newSession, at: 68.2, for: 1.5)
        crew.change("recipe-box") { $0.line = "Running every test" }
        d.show(68.4, 71.2)
        try await d.move(to: CGPoint(x: 560, y: 192), by: 69.35)
        try await d.click(at: 69.45)
        d.check(model.start.chosen?.copies == true, "the folder was not picked")
        d.shot(70.0, 1.3, 740, 510, 1.35)
        let task = "Let people double a recipe"
        for (at, _) in task.enumerated() {
            try await d.at(70.1 + Double(at) * 0.075)
            model.start.task = String(task.prefix(at + 1))
        }
        d.notes.caps.append(.init(at: 73.9, until: 75.0, keys: "↩", words: "Start"))
        try await d.at(74.05)
        model.begin()
        try await Task.sleep(for: .milliseconds(80))
        guard let new = model.front, new != "recipe-box" else { return d.check(false, "nobody new came") }
        crew.change(new) { $0.line = "Reading the recipes" }
        wide(74.5, 1.2)
        try await d.at(74.9)
        crew.add(new, .say(text: "I’ll start with the amounts, then the shopping list.", live: false))
        Crew.finish(crew, "recipe-box", "Plays a soft chime", unread: false)
        crew.add("recipe-box", .steps([Crew.step("Edited TimerStore.swift ", "+3", .edit, ["Plays a chime"], paths: ["/work/recipe-box/TimerStore.swift"]), Crew.step("Ran every test ", "44 passed", .run, ["swift test"])]))
        crew.add("recipe-box", .say(text: "Done. A soft chime plays when the timer ends, and your next tap stops it.", live: false))

        // The screen everybody knows.
        d.show(75.6, 77.6)
        try await d.move(to: d.row("recipe-box"), by: 76.9)
        try await d.click(at: 77.0)
        d.check(model.front == "recipe-box", "the fox did not come to the front")
        try await d.key("⌥ ⌘ T", "Claude’s own screen", .terminal, at: 78.3, for: 1.5)
        d.check(model.frontTalk?.frame != nil, "Claude's own screen did not come")
        d.shot(78.5, 1.0, 700, 330, 1.2)
        try await d.at(80.1)
        model.perform(.terminal)
        wide(80.1, 0.9)
        try await d.key("⌘ W", "Close a session", .closeSession, at: 81.15, for: 1.1)
        d.check(model.slip?.undo != nil, "there is no way back")
        d.show(81.3, 83.4)
        try await d.move(to: CGPoint(x: 852, y: 34), by: 82.4, taking: 0.8)
        try await d.click(at: 82.55)
        d.check(model.talks["recipe-box"] != nil && model.order.contains("recipe-box"), "the fox did not come back")

        // Small kindnesses.
        try await d.at(83.8)
        model.perform(.one)
        d.shot(84.1, 1.0, 330, 270, 1.5)
        try await d.key("⌘ F", "Find a session", .find, at: 85.2, for: 1.2)
        for (at, words) in [(85.5, "p"), (85.75, "pr")] {
            try await d.at(at)
            model.query = words
        }
        d.check(model.found.map(\.id) == ["piano-practice"], "two letters did not find the cat")
        d.shot(86.35, 1.0, 760, 470, 1.15)
        try await d.at(86.45)
        model.query = ""
        model.go(to: "piano-practice")
        d.notes.caps.append(.init(at: 86.85, until: 88.6, keys: "⌘ +", words: "Larger text"))
        for time in [87.0, 87.3, 87.6, 87.9] {
            try await d.at(time)
            model.perform(.larger)
        }
        wide(88.4, 1.0)

        // Night.
        let late = spoken.late
        d.notes.late = late
        try await d.at(83.9 + late)
        model.perform(.normalSize)
        model.perform(.grid)
        d.check(model.showsAll, "not everyone is in the grid")
        try await d.at(86.45 + late)
        d.notes.fades.append(d.now)
        stage.evening = true
        d.window.appearance = NSAppearance(named: .darkAqua)
        d.shot(86.6 + late, 5.5, 640, 380, 0.93)
        func sleep(_ id: SessionID, _ time: Double, _ minutes: Double) async throws {
            try await d.at(time)
            crew.change(id) { ($0.state, $0.ask, $0.line, $0.unread, $0.touched) = (.asleep, nil, "Closed", false, Pretend.at(-minutes)) }
        }
        for (step, id) in ["trail-map", "piano-practice", "harbour-site", "notes-sync", "invoice-api", new, "recipe-box", "photo-import"].enumerated() {
            try await sleep(id, 87.55 + late + Double(step) * 0.36, 720 + Double(step) * 5)
        }
        let ghost = d.pane("photo-import")
        d.shot(91.7 + late, 1.6, ghost.midX - 40, ghost.midY, 1.5)
        // One of them is a ghost, after all.
        try await d.at(93.3 + late)
        crew.change("photo-import") { ($0.state, $0.ask, $0.line) = (.asking, original("photo-import").ask, "") }
        try await d.at(length + late)
    }
}

import AppKit
import Buddies
import SwiftUI
import Testing
@testable import Board

/// Draws every scene. Set BELLBOARD_PICTURES to a folder to look at them.
@Suite(.serialized) @MainActor
struct PictureTests {
    @Test(arguments: Sample.Scene.allCases)
    func scene(_ scene: Sample.Scene) async throws {
        try await Stage(Sample.model(scene), dark: scene.isDark).keep(scene.rawValue)
    }

    // MARK: What the design does not show

    @Test func empty() async throws {
        try await Stage(Rig().model).keep("x-empty")
    }

    @Test func small() async throws {
        let size = CGSize(width: 720, height: 480)
        try await Stage(Sample.model(.main), size).keep("x-small")
        try await Stage(Sample.model(.ask), size).keep("x-small-ask")
        try await Stage(Sample.model(.review), size).keep("x-small-review")
        try await Stage(Sample.model(.everything), size).keep("x-small-everything")
        try await Stage(Sample.model(.resume), size).keep("x-small-resume")
    }

    @Test func resume() async throws {
        let model = Sample.model(.resume)
        let stage = await Stage(model, dark: true)
        try stage.keep("x-resume-night")
        model.resume.query = "recipe photo"
        await stage.settle()
        try stage.keep("x-resume-found")
        model.resume.query = "submarine"
        await stage.settle()
        try stage.keep("x-resume-nothing")
        model.leaveResume()
        model.find()
        model.query = "submarine"
        await stage.settle()
        try stage.keep("x-resume-sidebar")
    }

    @Test func thirtySessions() async throws {
        let states: [Session.State] = [.working, .ready, .asking, .stopped, .asleep, .starting, .failed]
        let sessions = (0..<30).map { at -> Session in
            var one = Session.plain("s\(at)", states[at % 7], unread: at % 7 == 1, ask: at % 7 == 2 ? .run("r\(at)") : nil)
            one.name = at == 3 ? "a-project-with-a-name-nobody-would-ever-choose" : ["shop", "notes", "api", "maps", "mail"][at % 5] + "-\(at)"
            (one.buddy, one.line) = (Buddy.allCases[at % 8], ["Reading the tests", "", "", "Stopped", "", "Starting", "The connection dropped twice, so nothing was saved"][at % 7])
            one.gist = "Found it."
            (one.touched, one.since) = (1_798_185_510_000 - Double(at) * 3_000_000, 1_798_185_510_000)
            return one
        }
        let rig = Rig(sessions)
        rig.model.hear(.items(id: "s0", from: 0, items: says(3)))
        let stage = await Stage(rig.model)
        try stage.keep("x-thirty")
        rig.model.perform(.catchUp)
        await stage.settle()
        try stage.keep("x-thirty-everything")
    }

    /// The design's own sessions, and made-up ones in every state after them.
    private func crowd(_ count: Int) -> Rig {
        let sample = Sample.model(.main)
        let own = sample.order.compactMap { sample.talks[$0] }
        let states: [Session.State] = [.working, .ready, .asking, .stopped, .asleep, .starting, .failed, .ready, .asking, .ready, .asking, .ready, .asking, .asleep]
        let asks: [Int: Ask] = [
            2: .permission(.init(id: "edit", title: "Change Invoice.swift?", why: nil, detail: "/work/api/Sources/Invoice.swift", lines: [Line(mark: .added, number: 1, text: "import Foundation")], always: nil)),
            8: .permission(.init(id: "long", title: "Run this command?", why: "Moves the staging tables", detail: MarkdownTests.command, lines: [], always: nil)),
            10: .plan(id: "plan", text: "## Plan\n\n1. Write the test\n2. Fix `total()`\n3. Run everything"), 12: .trust(id: "trust", folder: "/work/maps"),
        ]
        let names = ["shop", "a-project-with-a-name-nobody-would-ever-choose", "api", "tide-tables", "garden", "mail", "ledger", "atlas", "backups", "blog", "calendar", "radio", "maps", "archive"]
        let gists = [
            1: "The search now finds words with accents. I also removed the old index, which nothing used any more, and wrote down how to build the new one.",
            3: "I had changed the first two of the five tables when you stopped me.", 4: "The paths are swept and the list of plants is in order.",
            6: "The export ran for an hour and then lost its connection.", 7: "Done.", 9: "The draft is ready to read.", 11: "It plays.", 13: "Everything from last year is packed.",
        ]
        let made = names.enumerated().map { at, name -> Session in
            var one = Session.plain(name, states[at], unread: [1, 7].contains(at), ask: asks[at])
            (one.buddy, one.gist) = (Buddy.allCases[(at + 5) % 8], gists[at] ?? "")
            one.line = [0: "Reading the tests", 3: "Stopped", 5: "Starting", 6: "Stopped: the connection dropped"][at] ?? ""
            if at == 9 { one.background = "Watch the log" }
            one.terminal = at == 11
            one.since = 1_798_185_510_000 - Double(at) * 200_000
            return one
        }
        let sessions = Array((own.map(\.session) + made).prefix(count))
        let rig = Rig(sessions)
        for talk in own where rig.model.order.contains(talk.id) { rig.model.hear(.items(id: talk.id, from: 0, items: talk.items)) }
        return rig
    }

    @Test(arguments: [2, 5, 9, 20], [false, true])
    func grid(count: Int, dark: Bool) async throws {
        let rig = crowd(count)
        rig.model.perform(.grid)
        let stage = await Stage(rig.model, dark: dark)
        #expect(rig.model.visible.count == count)
        try stage.keep("grid-\(count)\(dark ? "-night" : "")")
        guard count == 9 else { return }
        for id in ["harbour-site", "photo-import"] {
            rig.model.go(to: id)
            await stage.settle()
            try stage.keep("grid-9-\(id)\(dark ? "-night" : "")")
        }
    }

    @Test func gridOddSizes() async throws {
        for (count, size) in [(7, CGSize(width: 1280, height: 820)), (12, CGSize(width: 1280, height: 820)), (9, CGSize(width: 1000, height: 640)), (20, CGSize(width: 1920, height: 1080))] {
            let rig = crowd(count)
            rig.model.width = size.width
            rig.model.stage = CGRect(x: 280, y: 0, width: size.width - 280, height: size.height)
            rig.model.perform(.grid)
            try await Stage(rig.model, size).keep("grid-\(count)-in-\(Int(size.width))")
        }
        let rig = crowd(20)
        for _ in 0..<5 { rig.model.perform(.larger) }
        rig.model.perform(.grid)
        try await Stage(rig.model).keep("grid-20-larger")
        let nine = crowd(9)
        nine.model.go(to: "harbour-site")
        nine.model.write("Use the other table, and", in: nine.talk("harbour-site"))
        nine.model.perform(.grid)
        try await Stage(nine.model).keep("grid-9-writing")
    }

    @Test func aFewAtOnce() async throws {
        for (name, action) in [("two", BoardAction.two), ("three", .three), ("four", .four)] {
            let model = Sample.model(.main)
            model.perform(action)
            let stage = await Stage(model)
            await stage.settle()
            try stage.keep("grid-at-once-\(name)")
        }
    }

    static let long = """
    # Sync is **three** problems, not one

    I read `SyncEngine.swift` and the *two* files it leans on. See [the notes](https://example.com/notes) or `retry(after:)`.
    A single line break stays a line break.

    1. Writes race when two devices are online.
    2. The queue is lost on quit:
       - it lives in memory
       - nothing saves it
    3. Errors are swallowed.

    | Case | Before | After |
    |---|---|---|
    | Same line, both edited | One is lost | Both are kept |
    | Offline for a day | `409` from the server | Merged on return |
    | Deleted elsewhere | Comes back | Stays away, and says so in one line |

    > The server wins, unless it never saw the change.
    > That was the old rule.

    - [x] Read the code
    - [ ] Write the test first

    ---

    ```swift
    let queue = try Queue(at: folder.appending(path: "queue.json"), limit: 500, keepsOrder: true, whenFull: .dropOldest)
    try queue.save()
    ```

    That is all of it.
    """

    @Test func longReply() async throws {
        for dark in [false, true] {
            let rig = Rig([.plain("sync")])
            rig.model.hear(.items(id: "sync", from: 0, items: [.say(text: Self.long, live: false), .problem("The connection dropped. Claude tries again by itself.")]))
            rig.talk("sync").place = .item(0, below: 90)
            try await Stage(rig.model, CGSize(width: 1280, height: 1240), dark: dark).keep(dark ? "x-long-night" : "x-long")
        }
    }

    @Test func threeQuestions() async throws {
        let questions = [
            Question("Which way?", ["Fast", "Safe"]),
            Question(title: "What should be kept?", options: [
                Choice(label: "Names", note: "Everyone who booked."), Choice(label: "Times", note: "To the minute."), Choice(label: "Notes", note: ""),
            ], several: true),
            Question("When?", ["Now", "Later"]),
        ]
        let rig = Rig([.plain("shop", ask: .questions(id: "q", questions))])
        rig.model.hear(.items(id: "shop", from: 0, items: says(3)))
        rig.model.pick("Safe", in: rig.talk("shop"))
        rig.model.pick("Names", in: rig.talk("shop"))
        try await Stage(rig.model).keep("x-questions")
    }

    @Test func otherAsks() async throws {
        let lines = [Line(mark: .same, number: 11, text: "func total() -> Double {"), Line(mark: .removed, number: 0, text: "    lines.sum()"),
                     Line(mark: .added, number: 12, text: "    lines.reduce(0) { $0 + $1.price }"), Line(mark: .same, number: 13, text: "}")]
        let asks: [(String, Ask)] = [
            ("edit", .permission(.init(id: "e", title: "Change Invoice.swift?", why: nil, detail: "/work/shop/Sources/Invoice.swift", lines: lines, always: nil))),
            ("plan", .plan(id: "p", text: "## Plan\n\n1. Write the test\n2. Fix `total()`\n3. Run everything\n\nNothing else changes.")),
            ("trust", .trust(id: "t", folder: "/work/shop")),
            ("always", .permission(.init(id: "r", title: "Run this command?", why: "Moves the staging tables to the new layout", detail: MarkdownTests.command, lines: [],
                                         always: "Always allow commands that start with `aws ssm put-parameter --name /shop/staging`"))),
            ("always-moves", .permission(.init(id: "m", title: "Change Invoice.swift?", why: nil, detail: "/work/shop/Sources/Invoice.swift", lines: lines,
                                               always: "Allow file changes, moves and deletions until it sleeps"))),
        ]
        for (name, ask) in asks {
            let rig = Rig([.plain("shop", ask: ask)])
            rig.model.hear(.items(id: "shop", from: 0, items: says(3)))
            try await Stage(rig.model).keep("x-\(name)")
            if name.hasPrefix("always") { try await Stage(rig.model, CGSize(width: 720, height: 700), dark: true).keep("x-\(name)-snug") }
        }
    }

    /// Taller than its pane, a question would lie on top of the pane above it.
    @Test func noQuestionOutgrowsItsPane() async throws {
        let lines = (1...30).map { Line(mark: .added, number: $0, text: "let line\($0) = \($0)") }
        let few = (1...3).map { Choice(label: "Answer number \($0) of the three", note: "What it means, in a sentence that goes on for more than a line.") }
        let asks: [Ask] = [
            .questions(id: "q", [Question(title: "What should happen to the duplicates that were found?", options: few, several: false)]),
            .questions(id: "s", [Question(title: "Which of these?", options: few + few.map { Choice(label: $0.label + ", again", note: $0.note) }, several: true)]),
            .permission(.init(id: "m", title: "Change Invoice.swift?", why: "Because the total is wrong", detail: "/work/shop/Invoice.swift", lines: lines, always: "Allow file changes until it sleeps")),
            .permission(.init(id: "r", title: "Run this command?", why: nil, detail: MarkdownTests.command, lines: [], always: "Always allow commands that start with `aws ssm`")),
            .plan(id: "p", text: (1...30).map { "\($0). Do a thing" }.joined(separator: "\n")),
        ]
        for ask in asks {
            let rig = Rig([.plain("shop", ask: ask), .plain("other")])
            rig.model.openBeside("other")
            let talk = try #require(rig.model.talks["shop"])
            for step in 0...1 {
                if step == 1 { (0..<5).forEach { _ in rig.model.perform(.larger) } }
                for size in [CGSize(width: 333, height: 300), CGSize(width: 333, height: 380), CGSize(width: 500, height: 420), CGSize(width: 1000, height: 480)] {
                    let host = NSHostingController(rootView: PaneView(model: rig.model, talk: talk, width: size.width, height: size.height).environment(\.plainGlass, true))
                    host.view.frame.size = size
                    host.view.layoutSubtreeIfNeeded()
                    let tall = host.sizeThatFits(in: size).height
                    #expect(tall <= size.height + 0.5, "\(ask.id) at \(size), text step \(rig.model.step): \(tall)")
                }
            }
        }
    }

    /// The list a pane opens, which has a window of its own.
    private static func halted(_ job: Job) -> Job {
        var one = job
        if [.running, .waiting].contains(one.state) { (one.state, one.line, one.until) = (.stopped, "", one.since + 90_000) }
        one.phases = one.phases.map { Job.Phase(title: $0.title, jobs: $0.jobs.map(halted)) }
        return one
    }

    @Test func atWork() async throws {
        for dark in [false, true] {
            let model = Sample.model(dark ? .agentsNight : .agents)
            let talk = try #require(model.talks["recipe-box"])
            let card = NSHostingView(rootView: WorkCard(model: model, talk: talk).background(Color.page))
            card.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let stage = await Stage(model, card.fittingSize)
            (stage.window.appearance, stage.window.contentView) = (card.appearance, card)
            await stage.settle()
            try stage.keep(dark ? "x-at-work-night" : "x-at-work")
        }
        // Beside each other the panes are narrow, and there is no side panel.
        let model = Sample.model(.agents)
        model.perform(.details)
        model.openBeside("harbour-site")
        try await Stage(model).keep("x-at-work-beside")
        model.openBeside("invoice-api")
        model.openBeside("photo-import")
        try await Stage(model).keep("x-at-work-four")
        let quiet = Sample.model(.agents)
        if var one = quiet.talks["recipe-box"]?.session {
            (one.state, one.mode) = (.ready, .ask)
            quiet.hear(.session(one))
        }
        try await Stage(quiet, CGSize(width: 1000, height: 780)).keep("x-at-work-ready")
        // One was stopped halfway, in a pane as narrow as a pane to read in can be, and Claude has something to say.
        for wide in [300, 360, 420] {
            let halted = Sample.model(.agents)
            halted.perform(.details)
            if var one = halted.talks["recipe-box"]?.session {
                (one.state, one.mode) = (wide == 300 ? .ready : .working, .edits)
                if wide != 360 { one.work = one.work.map(Self.halted) }
                halted.hear(.session(one))
                if wide == 300 { halted.hear(.trouble(id: one.id, words: "Claude cannot change to that mode here. It says: not on this plan")) }
            }
            let pane = NSHostingView(rootView: PaneView(model: halted, talk: try #require(halted.talks["recipe-box"]), width: CGFloat(wide), height: 420).frame(width: CGFloat(wide), height: 420).background(Color.page))
            let stage = await Stage(halted, CGSize(width: wide, height: 420))
            stage.window.contentView = pane
            await stage.settle()
            try stage.keep("x-at-work-\(wide)")
            let list = NSHostingView(rootView: WorkCard(model: halted, talk: try #require(halted.talks["recipe-box"])).background(Color.page))
            let sheet = await Stage(halted, list.fittingSize)
            sheet.window.contentView = list
            await sheet.settle()
            if wide == 420 { try sheet.keep("x-at-work-halted") }
        }
        let small = Sample.model(.agents)
        small.perform(.details)
        try await Stage(small, CGSize(width: 720, height: 480)).keep("x-at-work-small")
    }

    @Test func aside() async throws {
        for dark in [false, true] {
            let model = Sample.model(.main)
            model.perform(.details)
            model.attach(["/work/recipe-box/kitchen.png", "/work/recipe-box/A long name for a file that says too much.pdf"], to: "recipe-box")
            try await Stage(model, dark: dark).keep(dark ? "x-details-night" : "x-details")
        }
        let own = Sample.model(.read)
        own.perform(.terminal)
        try await Stage(own).keep("x-own-screen")
    }

    @Test func largerText() async throws {
        for (name, scene) in [("read", Sample.Scene.read), ("ask", .ask), ("split", .split), ("review", .review)] {
            let model = Sample.model(scene)
            for _ in 0..<5 { model.perform(.larger) }
            if name == "read" { model.perform(.details) }
            try await Stage(model).keep("x-larger-\(name)")
        }
    }

    /// Scrolled up while something is asked: no words behind the buddy.
    @Test func askWhileReading() async throws {
        let rig = Rig([.plain("shop", ask: .run("r"))])
        rig.model.hear(.items(id: "shop", from: 0, items: (0..<40).map { .say(text: "Line \($0) of something long enough to run behind whoever stands on the box, if anything did.", live: false) }))
        rig.talk("shop").place = .item(10, below: 100)
        try await Stage(rig.model).keep("x-ask-reading")
    }

    // MARK: Small things in the sidebar

    /// The colour furthest from the ground, in a part of a picture given in points.
    private func strongest(_ picture: NSBitmapImageRep, _ part: CGRect) throws -> Double {
        let ground = try #require(picture.colorAt(x: Int(part.minX * 2), y: Int(part.minY * 2))).brightnessComponent
        var most = 0.0
        for y in Int(part.minY * 2)..<Int(part.maxY * 2) { for x in Int(part.minX * 2)..<Int(part.maxX * 2) {
            most = max(most, abs((picture.colorAt(x: x, y: y)?.brightnessComponent ?? ground) - ground))
        } }
        return most
    }

    /// On glass a field draws its own prompt paler than it was told to, so the word is not the field's.
    @Test(arguments: [false, true])
    func searchCanBeRead(dark: Bool) async throws {
        let stage = await Stage(Sample.model(.main), dark: dark)
        let field = try #require(stage.find(NSTextField.self).first), view = try #require(stage.window.contentView?.superview)
        #expect((field.placeholderString ?? "").isEmpty && (field.placeholderAttributedString?.string ?? "").isEmpty)
        let frame = field.convert(field.bounds, to: view), top = view.isFlipped ? frame.minY : view.bounds.height - frame.maxY
        let word = CGRect(x: frame.minX - 1, y: top, width: 60, height: frame.height), glass = CGRect(x: frame.minX - 24, y: top, width: 18, height: frame.height)
        let picture = try stage.picture()
        #expect(try strongest(picture, word) > strongest(picture, glass) * 0.95)

        // It makes way for the first letter, even one that still waits for the rest of itself.
        #expect(stage.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await stage.settle()
        let right = CGRect(x: word.minX + 20, y: word.minY, width: 40, height: word.height)
        #expect(try strongest(try stage.picture(), right) < 0.1)
        editor.unmarkText()
        editor.string = ""
        editor.didChangeText()
        await stage.settle()
        #expect(try strongest(try stage.picture(), right) > 0.3)
    }

    /// The three buttons at the top of the sidebar belong together.
    @Test func theTrayIsAsTallAsThePlus() async throws {
        let picture = try await Stage(Sample.model(.main)).picture()
        func tall(_ left: Int) throws -> Double {
            let ground = try #require(picture.colorAt(x: left * 2, y: 28)).brightnessComponent
            let rows = (28..<100).filter { y in
                (left * 2..<(left + 36) * 2).contains { x in abs((picture.colorAt(x: x, y: y)?.brightnessComponent ?? ground) - ground) > 0.3 }
            }
            return Double(try #require(rows.last) - (try #require(rows.first)) + 1) / 2
        }
        let (grid, tray, plus) = (try tall(162), try tall(198), try tall(234))
        #expect(plus > 10 && abs(tray - plus) <= 1 && abs(grid - plus) <= 1, "the grid \(grid), the tray \(tray), the plus \(plus)")
    }

    @Test func aStepDoesNotLookLikeAButtonForANewMessage() {
        #expect(StepView.symbol(.edit) == "pencil")
    }

    // MARK: Code and tables that wrap

    static let paths = """
    ## The total lives in `Sources/Invoices/InvoiceTotals.swift` and `InvoiceRepository.swift` now

    I moved it out of `Sources/Invoices/ListController.swift`, so **the list** and `invoice-export --format csv` read **one** number.

    - `Sources/Invoices/InvoiceRepository.swift` asks once, then `Sources/Invoices/ListController.swift` keeps the answer.
    - Run `npm run migrate -- --env staging --only invoices --overwrite` before the next deploy, **not after**.
      - **`Tests/InvoicesTests/InvoiceTotalsTests.swift`** covers `total(of:)`.

    1. Check `DATABASE_URL` in `config/environments/staging.env.example` first.

    | File | What changed |
    |---|---|
    | `Sources/Invoices/ListController.swift` | Reads the total once |
    | `Tests/InvoicesTests/InvoiceTotalsTests.swift` | New, covers `total(of:)` and a list with nothing in it |

    > It was in `Sources/Invoices/LegacyInvoiceCalculator.swift` before that.

    ```sh
    aws ssm put-parameter --name /shop/staging/total --value 10 --type String --overwrite --region us-east-1
        if you indent a line that is long enough to wrap, --it goes on under itself and not at the edge
    ```
    """

    static let tables = """
    | File | What changed | Why | Risk |
    |---|---|---|---|
    | InvoiceRepository.swift | Asks for all lines at once | One question for every row made the list slow | Low |
    | ListController.swift | Keeps the answer | It asked again on every scroll | Low |
    | InvoiceTotalsTests.swift | New | Nothing covered an empty list | None |

    | Case | Before | After |
    |---|---|---|
    | First open | 3.1 s | 0.4 s |
    | Again | 2.9 s | 12 ms |

    | Setting | Default | What it does |
    |---|---|---|
    | `keepsOrder` | `true` | Sends changes in the order they were made, even when an earlier one has to wait for the network to come back |
    | `limit` | `500` | How many wait |

    | File | Lines | Added | Removed | Tests | Who |
    |---|---|---|---|---|---|
    | `InvoiceRepository.swift` | 214 | 38 | 112 | 9 of 9 | Kim |
    | `ListController.swift` | 96 | 4 | 31 | 12 of 12 | Sam |

    | `Sources/Invoices/InvoiceRepository.swift` | `Tests/InvoicesTests/InvoiceRepositoryTests.swift` |
    |---|---|
    | Asks once | Nine cases |

    | Command | Does | Needs | Time |
    |---|---|---|---|
    | `npm run migrate -- --env staging` | Moves the tables | `DATABASE_URL` | 40 s |
    """

    /// The two widths a reply has most often: one session, and two side by side.
    @Test(arguments: [(592.0, 17.0), (440, 15)], [false, true])
    func codeAndTablesThatWrap(_ room: (width: Double, size: Double), dark: Bool) throws {
        for (name, text) in [("paths", Self.paths), ("tables", Self.tables)] {
            let view = ProseView()
            view.show(Markdown.lay(text, size: room.size))
            try Stage.keep(view, width: room.width, dark: dark, "x-\(name)-\(Int(room.width))\(dark ? "-night" : "")")
        }
    }
}

extension Stage {
    /// One piece of text on the page, with a margin around it.
    static func picture(_ view: ProseView, width: CGFloat, dark: Bool = false) throws -> NSBitmapImageRep {
        let margin: CGFloat = 16, edge = ProseView.edge, height = view.size(width + 2 * edge).height
        let page = NSView(frame: NSRect(x: 0, y: 0, width: width + 2 * margin, height: height + 2 * margin))
        page.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        page.wantsLayer = true
        view.frame = NSRect(x: margin - edge, y: margin, width: width + 2 * edge, height: height)
        page.addSubview(view)
        let picture = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(page.bounds.width * 2), pixelsHigh: Int(page.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        picture.size = page.bounds.size
        page.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            Ink.page.setFill()
            page.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        page.cacheDisplay(in: page.bounds, to: picture)
        return picture
    }

    static func keep(_ view: ProseView, width: CGFloat, dark: Bool, _ name: String) throws {
        let picture = try picture(view, width: width, dark: dark)
        #expect(picture.colorCount() > 4, "\(name) came out blank")
        guard let folder = ProcessInfo.processInfo.environment["BELLBOARD_PICTURES"] else { return }
        try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
}

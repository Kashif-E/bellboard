import AppKit
import Testing
@testable import Board

/// The list as it is drawn: what stays put, what follows, and how long it takes.
@Suite(.serialized) @MainActor
struct ConversationTests {
    private func open(_ items: [Item], place: Place = .end) async throws -> (Rig, Stage, ConversationView) {
        let rig = Rig([.plain("a")])
        rig.model.hear(.items(id: "a", from: 0, items: items))
        rig.talk("a").place = place
        let stage = await Stage(rig.model)
        stage.rig = rig
        return (rig, stage, try #require(stage.find(ConversationView.self).first))
    }

    /// As long as real ones: words, code, steps, tables.
    static func mixed(_ count: Int) -> [Item] {
        (0..<count).map { at in
            switch at % 6 {
            case 0: .you(text: "Message \(at): why does the list take so long to open on a slow line?", files: [])
            case 1: .steps((0..<3).map { Step(id: "\(at)-\($0)", icon: .read, label: "Read \($0 + 2) files", note: "", running: false, failed: false, lines: ["a.swift", "b.swift"], paths: []) })
            case 2: .say(text: "It is **\(at)** trips to the database, where `one` would do.\n\n- Ask once.\n- Keep the answer.\n- Say so when it is old.", live: false)
            case 3: .say(text: "```swift\nlet all = try store.lines(for: ids)\nfor line in all { total += line.price }\n// \(at)\n```\n\nThat is the whole change.", live: false)
            case 4: .say(text: "| Case | Before | After |\n|---|---|---|\n| First open | 3.1 s | 0.4 s |\n| Again | 2.9 s | \(at) ms |", live: false)
            default: .say(text: String(repeating: "A longer paragraph that wraps over a few lines, as most of them do. ", count: 4) + "\(at)", live: false)
            }
        }
    }

    @Test func onlyWhatCanBeSeenExists() async throws {
        let (_, _, list) = try await open(Self.mixed(2000))
        #expect(list.shownRows < 40)
        #expect(abs(list.bottom) < 1)
    }

    @Test func atTheEndItFollows() async throws {
        let (rig, stage, list) = try await open(Self.mixed(60))
        rig.model.hear(.items(id: "a", from: 60, items: [.say(text: "A new", live: true)]))
        await stage.settle()
        #expect(abs(list.bottom) < 1)
        rig.model.hear(.items(id: "a", from: 60, items: [.say(text: String(repeating: "A new reply that goes on. ", count: 40), live: true)]))
        await stage.settle()
        #expect(abs(list.bottom) < 1)
    }

    @Test func furtherUpNothingMoves() async throws {
        let (rig, stage, list) = try await open(Self.mixed(60), place: .item(20, below: 200))
        #expect(abs(try #require(list.top(of: 20)) - 200) < 1)
        rig.model.hear(.items(id: "a", from: 60, items: Self.mixed(5)))
        await stage.settle()
        #expect(abs(try #require(list.top(of: 20)) - 200) < 1)
        #expect(rig.talk("a").away)
        // What stands above turns out to have another height.
        rig.model.hear(.items(id: "a", from: 0, items: [.say(text: String(repeating: "Much longer now. ", count: 200), live: false)] + Array(Self.mixed(60).dropFirst())))
        await stage.settle()
        #expect(abs(try #require(list.top(of: 20)) - 200) < 1)
    }

    /// Heights are only guessed until a row is drawn. The words under the eyes must not jump when the guess was wrong.
    @Test func scrollingUpThroughWhatWasNeverDrawnDoesNotJump() async throws {
        let (_, stage, list) = try await open(Self.mixed(400))
        for _ in 0..<60 {
            let known = (0..<400).first { (list.top(of: $0) ?? -1) > 100 } ?? 0
            let before = try #require(list.top(of: known))
            list.scroll(by: -90)
            stage.window.contentView?.layoutSubtreeIfNeeded()
            #expect(abs(try #require(list.top(of: known)) - before - 90) < 1.5)
        }
    }

    @Test func anOpenedStepStaysWhereItIs() async throws {
        let (rig, stage, list) = try await open(Self.mixed(62))
        let step = 61
        let before = try #require(list.top(of: step))
        rig.talk("a").steps["61-0"] = true
        await stage.settle()
        #expect(abs(try #require(list.top(of: step)) - before) < 1)
        #expect(list.bottom > 20)
        // The rows never lie on each other.
        let rows = try #require(list.documentView).subviews.map(\.frame).sorted { $0.minY < $1.minY }
        for (above, below) in zip(rows, rows.dropFirst()) { #expect(above.maxY <= below.minY) }
        // Closed again, it is back at the end and follows.
        rig.talk("a").steps["61-0"] = false
        await stage.settle()
        #expect(abs(try #require(list.top(of: step)) - before) < 1)
        #expect(rig.talk("a").place == .end)
    }

    @Test func aStepOpenedInTheMiddlePushesDownWhatFollows() async throws {
        let (rig, stage, list) = try await open(Self.mixed(60), place: .item(24, below: 150))
        let (own, next) = (try #require(list.top(of: 25)), try #require(list.top(of: 26)))
        rig.talk("a").steps["25-1"] = true
        await stage.settle()
        #expect(abs(try #require(list.top(of: 25)) - own) < 1)
        #expect(try #require(list.top(of: 26)) > next + 40)
    }

    @Test func aNarrowerWindowKeepsThePlace() async throws {
        let (_, stage, list) = try await open(Self.mixed(60), place: .item(20, below: 120))
        stage.window.setContentSize(CGSize(width: 760, height: 600))
        await stage.settle()
        #expect(abs(try #require(list.top(of: 20)) - 120) < 1)
    }

    /// Larger Text moved only what was said.
    @Test func largerTextIsLargerEverywhere() async throws {
        let (rig, stage, list) = try await open(Self.mixed(62), place: .item(55, below: 90))
        rig.talk("a").steps["61-0"] = true
        await stage.settle()
        func rows() throws -> [CGFloat] { try #require(list.documentView).subviews.sorted { $0.frame.minY < $1.frame.minY }.map(\.frame.height) }
        /// The letters of what a step shows.
        func output() throws -> CGFloat { try #require(stage.find(ProseView.self).first { $0.string == "a.swift\nb.swift" }?.font?.pointSize) }
        let (before, small) = (try rows(), try output())
        let steps = try #require(before.last)
        #expect(small == 13)
        for _ in 0..<5 { rig.model.perform(.larger) }
        await stage.settle()
        #expect(try output() == 15.5)
        #expect(try #require(try rows().last) > steps + 4)
        // Measured again, so nothing lies on anything else.
        let frames = try #require(list.documentView).subviews.map(\.frame).sorted { $0.minY < $1.minY }
        for (above, below) in zip(frames, frames.dropFirst()) { #expect(above.maxY <= below.minY) }
        for _ in 0..<5 { rig.model.perform(.smaller) }
        await stage.settle()
        #expect(try output() == 13 && rows() == before)
    }

    /// Side by side what was said is smaller, and what is small already is the same. Every press counts in both, and the
    /// small text always stays below what was said.
    @Test func everyPressCountsBesideAnotherToo() async throws {
        let rig = Rig([.plain("a"), .plain("b")])
        for id in ["a", "b"] { rig.model.hear(.items(id: SessionID(id), from: 0, items: Self.mixed(2))) }
        rig.talk("a").steps["1-0"] = true
        let stage = await Stage(rig.model)
        stage.rig = rig
        rig.model.place("b", .right, of: "a")
        func output() throws -> CGFloat { try #require(stage.find(ProseView.self).first { $0.string == "a.swift\nb.swift" }?.font?.pointSize) }
        await stage.settle()
        for step in 0...5 {
            #expect(try output() == 13 + CGFloat(step) / 2)
            rig.model.perform(.larger)
            await stage.settle()
        }
        for step in -2...5 { #expect(14 + CGFloat(step) / 2 <= CGFloat(15 + step)) }
    }

    @Test func aRequestAndTheChangesGrowToo() async throws {
        let lines = (0..<4).map { Line(mark: .added, number: $0 + 1, text: "    let a\($0) = 1") }
        let ask = Ask.permission(.init(id: "e", title: "Change Invoice.swift?", why: nil, detail: "/work/a/Invoice.swift", lines: lines, always: nil))
        for ask in [ask, .run("r")] {
            let rig = Rig([.plain("a", ask: ask)])
            let stage = await Stage(rig.model)
            stage.rig = rig
            func size() throws -> CGFloat {
                if case .permission(let p) = ask, !p.lines.isEmpty { return try #require((stage.find(DiffView.self).first?.documentView as? NSTextView)?.font?.pointSize) }
                return try #require(stage.find(ProseView.self).first { $0.string == "npm test" }?.font?.pointSize)
            }
            let before = try size()
            for _ in 0..<4 { rig.model.perform(.larger) }
            await stage.settle()
            #expect(try size() == before + 2)
        }
    }

    // MARK: Words on a button

    @Test func alwaysSaysWhatTheEngineSaysAndNothingElse() {
        func pieces(_ words: String) -> [String] {
            let text = Phrase.lay(words, size: 13)
            return text.runs.map { ($0.font == nil ? "" : "code: ") + String(text[$0.range].characters).replacing("\u{2060}", with: "") }
        }
        #expect(pieces("Always allow commands that start with `npm run migrate`") == ["Always allow commands that start with ", "code: npm run migrate"])
        #expect(pieces("Always allow pages on `docs.rs`") == ["Always allow pages on ", "code: docs.rs"])
        #expect(pieces("Allow file changes, moves and deletions until it sleeps") == ["Allow file changes, moves and deletions until it sleeps"])
        // A command with marks of its own keeps them.
        #expect(pieces("Always allow `echo `date``") == ["Always allow ", "code: echo `date`"])
        #expect(Phrase.plain("Always allow `echo `date``") == "Always allow echo `date`" && Phrase.plain("Always allow “a`b”") == "Always allow “a`b”")
        #expect(pieces("Always allow “a`b”") == ["Always allow “a`b”"])
    }

    @Test func eachSessionKeepsItsOwnPlace() async throws {
        let rig = Rig([.plain("a"), .plain("b")])
        for id in ["a", "b"] { rig.model.hear(.items(id: id, from: 0, items: Self.mixed(60))) }
        rig.talk("a").place = .item(10, below: 150)
        let stage = await Stage(rig.model)
        stage.rig = rig
        // The list is a new one each time, a moment after the change.
        let first = try #require(stage.find(ConversationView.self).first)
        rig.model.go(to: "b")
        #expect(await stage.until { stage.find(ConversationView.self).first.map { $0 !== first } == true })
        let second = try #require(stage.find(ConversationView.self).first)
        await stage.settle()
        rig.model.go(to: "a")
        #expect(await stage.until { stage.find(ConversationView.self).first.map { $0 !== second } == true })
        await stage.settle()
        let list = try #require(stage.find(ConversationView.self).first)
        #expect(abs(try #require(list.top(of: 10)) - 150) < 1)
    }

    /// Prints what each frame took of the main thread's own time, so that a busy Mac does not count.
    @Test func twoThousandItems() async throws {
        let rig = Rig([.plain("a")])
        let items = Self.mixed(2000)
        rig.model.hear(.items(id: "a", from: 0, items: items))
        var stage: Stage?
        let opening = Date()
        stage = await Stage(rig.model)
        stage?.rig = rig
        let opened = Date().timeIntervalSince(opening)
        let list = try #require(stage?.find(ConversationView.self).first), content = try #require(stage?.window.contentView)
        func frames(_ count: Int, _ step: () -> Void) -> [Double] {
            (0..<count).map { _ in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                step(); content.layoutSubtreeIfNeeded(); content.displayIfNeeded()
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
            }.sorted()
        }
        let first = frames(1) { list.needsLayout = true }
        let up = frames(200) { list.scroll(by: -40) }
        let down = frames(200) { list.scroll(by: 40) }
        var words = "It is"
        rig.model.hear(.items(id: "a", from: 2000, items: [.say(text: words, live: true)]))
        await stage?.settle()
        let writing = frames(100) {
            words += " longer by a word"
            rig.model.hear(.items(id: "a", from: 2000, items: [.say(text: words, live: true)]))
            list.needsLayout = true
        }
        // The worst there is to lay out again: tables, code and paths, on and on.
        var long = PictureTests.tables + "\n\n" + PictureTests.paths + "\n\n```\n" + String(repeating: MarkdownTests.command + "\n", count: 100) + "```\n\nAnd"
        let much = frames(60) {
            long += " longer by a word"
            rig.model.hear(.items(id: "a", from: 2000, items: [.say(text: long, live: true)]))
            list.needsLayout = true
        }
        let say = { (name: String, times: [Double]) in
            print("TIME \(name): middle \(String(format: "%.2f", times[times.count / 2])) ms, 95th \(String(format: "%.2f", times[times.count * 95 / 100])) ms, worst \(String(format: "%.2f", times[times.count - 1])) ms")
        }
        print("TIME opened in \(String(format: "%.0f", opened * 1000 - 400)) ms over the wait")
        say("layout again", first); say("scroll up, new rows", up); say("scroll down, known rows", down); say("a reply growing", writing); say("a long reply growing", much)
        #expect(list.shownRows < 40)
    }
}

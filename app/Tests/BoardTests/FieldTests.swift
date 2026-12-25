import AppKit
import Testing
@testable import Board

/// The keyboard, from the key to what it does.
@Suite(.serialized) @MainActor
struct FieldTests {
    private func key(_ letter: String, _ code: UInt16, _ held: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: 0, context: nil, characters: letter,
            charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
    }

    private func open(_ session: Session = .plain("a")) async throws -> (Rig, Stage, FieldView.Area) {
        let rig = Rig([session])
        rig.model.hear(.items(id: "a", from: 0, items: says(2)))
        let stage = await Stage(rig.model)
        stage.rig = rig
        rig.clear()
        return (rig, stage, try #require(stage.find(FieldView.Area.self).first))
    }

    /// Presses a key the way the window hears it: the board first, then whoever has the keyboard. True when the board took it.
    @discardableResult private func press(_ letter: String, _ code: UInt16 = 0, held: NSEvent.ModifierFlags = [], at time: TimeInterval = 100, in stage: Stage) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: held, timestamp: time, windowNumber: stage.window.windowNumber, context: nil, characters: letter,
            charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
        try #require(event.window === stage.window)
        if try #require(stage.find(Doorkeeper.Keeper.self).first).meet(event) { return true }
        (stage.window.firstResponder as? FieldView.Area)?.interpretKeyEvents([event])
        return false
    }

    private func write(_ words: String, _ box: FieldView.Area) { box.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0)) }

    /// The search field comes first in the window, and the system gives it the keyboard when the window opens.
    @Test func anOpenedWindowListensToTheSessionInFront() async throws {
        for asks in [false, true] {
            let (rig, stage, box) = try await open(.plain("a", ask: asks ? .pick("q", Question("Which?", ["One", "Two"])) : nil))
            let search = try #require(stage.find(NSTextField.self).first { $0.isEditable })
            func searching() -> Bool { (stage.window.firstResponder as? NSText)?.delegate === search && rig.model.finding }
            stage.window.makeFirstResponder(search)
            #expect(await stage.until(searching))
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: stage.window)
            #expect(await stage.until { stage.window.firstResponder === (asks ? stage.window : box) && !rig.model.finding })
            await stage.settle(0.5)
            #expect(stage.window.firstResponder === (asks ? stage.window : box) && !rig.model.finding)
            // Only once: later it stays where someone put it.
            stage.window.makeFirstResponder(search)
            #expect(await stage.until(searching))
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: stage.window)
            await stage.settle(0.5)
            #expect(searching())
        }
    }

    @Test func shiftAndTabInTheBoxChangeTheMode() async throws {
        let (rig, stage, box) = try await open()
        let modes = { rig.said.filter { if case .mode = $0 { true } else { false } } }
        stage.window.makeFirstResponder(box)
        #expect(try press("\u{19}", 48, held: .shift, in: stage))
        #expect(modes() == [.mode(id: "a", mode: .edits)])
        // Tab alone goes on to the next control, and outside the box both do.
        #expect(try !press("\t", 48, in: stage))
        stage.window.makeFirstResponder(nil)
        #expect(try !press("\u{19}", 48, held: .shift, in: stage))
        #expect(modes().count == 1)
    }

    @Test func lettersGoToTheQuestionInFront() async throws {
        let rig = Rig([.plain("a", ask: .pick("q1", Question("Which?", ["One", "Two"]))), .plain("b", ask: .pick("q2", Question("Which?", ["One", "Two"])))])
        rig.model.place("b", .right, of: "a")
        for front in ["b", "a"] {
            rig.model.go(to: front)
            let stage = await Stage(rig.model)
            stage.rig = rig
            #expect(try press("n", in: stage))
            await stage.settle(0.1)
            #expect(rig.model.front == front)
            #expect(rig.talk(front).draft == "n" && rig.talk(front == "a" ? "b" : "a").draft.isEmpty)
            rig.model.write("", in: rig.talk(front))
        }
    }

    @Test func aQuestionDoesNotTakeTheKeyboardMidSentence() async throws {
        let (rig, stage, box) = try await open(.plain("a", .working))
        stage.window.makeFirstResponder(box)
        write("add ", box)
        rig.change("a") { ($0.ask, $0.state) = (.pick("q", Question("Which?", ["One", "Two"])), .asking) }
        await stage.settle(0.2)
        #expect(stage.window.firstResponder === box)
        try press("2", 19, in: stage)
        #expect(rig.sent == [])
        #expect(rig.talk("a").draft == "add 2")
    }

    /// The box is empty, but only since a moment ago.
    @Test func handsThatJustTypedKeepTheKeyboard() async throws {
        let (rig, stage, box) = try await open(.plain("a", .working))
        stage.window.makeFirstResponder(box)
        write("a", box)
        box.deleteBackward(nil)
        rig.change("a") { ($0.ask, $0.state) = (.pick("q", Question("Which?", ["One", "Two"])), .asking) }
        await stage.settle(0.2)
        #expect(stage.window.firstResponder === box)
    }

    /// Whoever has the keyboard, a number in the middle of typing is not an answer.
    @Test func aNumberAnswersOnlyAfterAPause() async throws {
        let (rig, stage, _) = try await open(.plain("a", ask: .pick("q", Question("Which?", ["One", "Two"]), Question("When?", ["Now", "Later"]))))
        #expect(!(stage.window.firstResponder is FieldView.Area))
        try press("x", at: 100, in: stage)
        rig.model.write("", in: rig.talk("a"))
        stage.window.makeFirstResponder(nil)
        try press("2", 19, at: 100.5, in: stage)
        #expect(rig.talk("a").question == 0 && rig.sent.filter { if case .answer = $0 { true } else { false } }.isEmpty)
        rig.model.write("", in: rig.talk("a"))
        await stage.settle(0.1)
        // Two answers in a row are quick on purpose.
        #expect(try press("2", 19, at: 110, in: stage))
        #expect(try press("1", 18, at: 110.2, in: stage))
        #expect(rig.said == [.answer(id: "a", ask: "q", reply: .choose(answers: [["Two"], ["Now"]]))])
    }

    private func grid(_ count: Int, _ front: Session = .plain("x")) async -> (Rig, Stage) {
        let rig = Rig([front] + (1..<count).map { .plain("s\($0)") })
        rig.model.perform(.grid)
        let stage = await Stage(rig.model)
        stage.rig = rig
        rig.clear()
        return (rig, stage)
    }

    /// The box is only there once the pane has grown, and hands do not wait for it.
    @Test func typingInASmallPaneEnlargesItAndLosesNothing() async throws {
        let (rig, stage) = await grid(20)
        #expect(stage.find(FieldView.Area.self).isEmpty)
        for letter in "not yet" { #expect(try press(String(letter), in: stage)) }
        #expect(await stage.until { rig.talk("x").draft == "not yet" })
        #expect(rig.model.visible == ["x"])
        #expect(stage.window.firstResponder === stage.find(FieldView.Area.self).first)
        // An arrow is not writing.
        rig.model.perform(.enlargePane)
        await stage.settle(0.2)
        #expect(try !press("\u{F702}", 123, in: stage) && rig.model.showsAll)
        #expect(rig.talk("x").draft == "not yet")
    }

    @Test func aSmallPaneWithRoomIsWrittenInWhereItStands() async throws {
        let (rig, stage) = await grid(9)
        rig.model.go(to: "s4")
        #expect(await stage.until { stage.find(FieldView.Area.self).map(\.owner) == ["s4"] })
        #expect(await stage.until { stage.window.firstResponder === stage.find(FieldView.Area.self).first })
        for letter in ["o", "k"] { try press(letter, in: stage) }
        #expect(rig.talk("s4").draft == "ok" && rig.model.showsAll)
        let one = try #require(stage.find(FieldView.self).first).frame.height
        try #require(stage.find(FieldView.Area.self).first).insertText(String(repeating: "\nmore", count: 40), replacementRange: NSRange(location: NSNotFound, length: 0))
        await stage.settle(0.2)
        #expect(try #require(stage.find(FieldView.self).first).frame.height == one + 24, "two lines, and what is said above stays")
    }

    /// The first click brings a box up under the pointer, and the second may not land on its Stop or its microphone.
    @Test func theSecondClickEnlargesAndPressesNothing() async throws {
        let (rig, stage) = await grid(9)
        let keeper = try #require(stage.find(Doorkeeper.Keeper.self).first)
        let pane = try #require(rig.model.arrangement.measure(rig.model.stage.size).panes.first { $0.id == "s4" }).frame
        func click(_ count: Int, x: CGFloat, y: CGFloat) throws -> Bool {
            let at = CGPoint(x: rig.model.stage.minX + x, y: stage.window.frame.height - y)
            return keeper.meet(try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: stage.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: count, pressure: 1)))
        }
        #expect(try !click(1, x: pane.maxX - 90, y: pane.maxY - 30))
        #expect(rig.model.front == "s4" && rig.model.showsAll)
        #expect(try click(2, x: pane.maxX - 90, y: pane.maxY - 30))
        #expect(rig.model.visible == ["s4"])
        // In the one that was in front already nothing moves, so its buttons and words get both.
        rig.model.perform(.enlargePane)
        #expect(try !click(1, x: pane.midX, y: pane.maxY - 30) && !click(2, x: pane.midX, y: pane.maxY - 30))
        #expect(rig.model.showsAll)
        // The line between two panes is evened out with two clicks.
        #expect(try !click(1, x: pane.maxX + 2, y: pane.midY) && !click(2, x: pane.maxX + 2, y: pane.midY))
        #expect(rig.model.showsAll)
    }

    /// Under the pointer, Allow once must not move away because of what was written there before.
    @Test func aDraftKeepsItsBoxAlsoInTheBackground() async throws {
        let (rig, stage) = await grid(9)
        rig.model.write("Use the other", in: rig.talk("s4"))
        rig.change("s4") { ($0.ask, $0.state) = (.run("r"), .asking) }
        rig.model.write("Not in front", in: rig.talk("s5"))
        #expect(await stage.until { Set(stage.find(FieldView.Area.self).compactMap(\.owner)) == ["x", "s4"] })
        rig.model.touch("s4")
        await stage.settle(0.2)
        #expect(stage.find(FieldView.Area.self).map(\.owner) == ["s4"])
    }

    @Test func pastingAtAPaneWithNoBoxEnlargesIt() async throws {
        func paste(_ stage: Stage) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 100, windowNumber: stage.window.windowNumber, context: nil, characters: "v",
                charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
            return try #require(stage.find(Doorkeeper.Keeper.self).first).meet(event)
        }
        let (rig, stage) = await grid(20)
        var pasted = 0
        try #require(stage.find(Doorkeeper.Keeper.self).first).paste = { box in pasted += 1; box.insertText("pasted", replacementRange: box.selectedRange()) }
        #expect(try paste(stage))
        #expect(try press("!", in: stage))
        #expect(await stage.until { rig.talk("x").draft == "pasted!" }, "\(rig.talk("x").draft)")
        #expect(pasted == 1 && rig.model.visible == ["x"])
        // With the keyboard in a field, pasting is the field's.
        #expect(try !paste(stage))
        // A question leaves the keyboard alone, but the box is there.
        let (other, one, box) = try await open(.plain("a", ask: .pick("q", Question("Which?", ["One", "Two"]))))
        #expect(one.window.firstResponder !== box)
        #expect(try !paste(one))
        #expect(one.window.firstResponder === box && other.said.isEmpty)
    }

    /// The whole question takes the box's room, but never from under a sentence.
    @Test func aQuestionInASmallPaneLeavesWhatIsWrittenAlone() async throws {
        let pick = Ask.pick("r", Question("Which?", ["One", "Two", "Three", "Four"]))
        let (rig, stage) = await grid(9)
        #expect(await stage.until { stage.window.firstResponder === stage.find(FieldView.Area.self).first })
        try press("o", in: stage)
        rig.change("x") { ($0.ask, $0.state) = (pick, .asking) }
        await stage.settle(0.2)
        try press("k", in: stage)
        #expect(rig.talk("x").draft == "ok" && rig.model.showsAll)
        rig.model.write("", in: rig.talk("x"))
        #expect(await stage.until { stage.find(FieldView.Area.self).isEmpty && rig.talk("x").whole == "r" })
        #expect(try press("n", in: stage))
        #expect(await stage.until { rig.talk("x").draft == "n" } && rig.model.visible == ["x"])
    }

    @Test func typingReachesClaudesOwnScreenOnceItIsLarge() async throws {
        var own = Session.plain("x")
        own.terminal = true
        let (rig, stage) = await grid(9, own)
        for letter in ["l", "s"] { #expect(try press(letter, in: stage)) }
        let typed = { rig.sent.compactMap { if case .type("x", let text, false) = $0 { text } else { nil } }.joined() }
        #expect(await stage.until { typed() == "ls" }, "\(rig.said)")
        #expect(rig.model.visible == ["x"])
    }

    /// What Allow would allow is all there, or there is no Allow.
    @Test func aSmallPaneKnowsWhetherItsQuestionIsWhole() async throws {
        func run(_ detail: String) -> Ask { .permission(.init(id: "r", title: "Run this command?", why: nil, detail: detail, lines: [], always: nil)) }
        let line = Line(mark: .added, number: 1, text: "let total = 0")
        let asks: [(String, Int, Ask, Bool)] = [
            ("short", 9, run("npm test"), true), ("short in a tiny one", 20, run("npm test"), true),
            ("long", 9, run(String(repeating: "npm run migrate -- --env staging && ", count: 20)), false),
            ("longer than a tiny one", 20, run(String(repeating: "npm run migrate -- --env staging && ", count: 3)), false),
            ("a change", 9, .permission(.init(id: "r", title: "Change Invoice.swift?", why: nil, detail: "/w/Invoice.swift", lines: [line], always: nil)), false),
            ("a plan", 9, .plan(id: "r", text: "1. Look"), false), ("a folder", 9, .trust(id: "r", folder: "/work/x"), true),
            ("a choice", 9, .pick("r", Question("Which?", ["One", "Two"])), true),
            ("several", 9, .pick("r", Question("Which?", ["One", "Two"], several: true)), false),
            ("many", 9, .pick("r", Question("Which?", (1...9).map { "Number \($0)" })), false),
        ]
        for (name, count, ask, whole) in asks {
            let (rig, stage) = await grid(count, .plain("x", ask: ask))
            #expect((rig.talk("x").whole == "r") == whole, "\(name)")
            if name == "short" {
                rig.change("x") { $0.ask = run(String(repeating: "npm run migrate -- --env staging && ", count: 20)) }
                await stage.settle(0.2)
                #expect(rig.talk("x").whole == nil, "the same request, now longer")
            }
        }
    }

    @Test func aMessageMayBeginWithASign() async throws {
        let (rig, stage, _) = try await open(.plain("a", ask: .pick("q", Question("Which?", ["One", "Two"]))))
        #expect(try press("/", 44, in: stage))
        #expect(rig.talk("a").draft == "/")
        stage.window.makeFirstResponder(nil)
        #expect(try !press("\u{F702}", 123, in: stage), "an arrow is not a letter")
    }

    @Test func undoStaysInItsOwnBox() async throws {
        let rig = Rig([.plain("a"), .plain("b")])
        rig.model.place("b", .right, of: "a")
        let stage = await Stage(rig.model)
        stage.rig = rig
        func box(_ id: SessionID) throws -> FieldView.Area { try #require(stage.find(FieldView.Area.self).first { $0.prompt == "Message \(id)" }) }
        stage.window.makeFirstResponder(try box("a"))
        write("half a message", try box("a"))
        stage.window.makeFirstResponder(try box("b"))
        // As the menu does it: whoever has the keyboard, then everything around them.
        stage.window.firstResponder?.tryToPerform(#selector(FieldView.Area.undo(_:)), with: nil)
        #expect(rig.talk("a").draft == "half a message")
        write("more", try box("b"))
        stage.window.firstResponder?.tryToPerform(#selector(FieldView.Area.undo(_:)), with: nil)
        #expect(rig.talk("b").draft.isEmpty)
        stage.window.firstResponder?.tryToPerform(#selector(FieldView.Area.undo(_:)), with: nil)
        #expect(rig.talk("a").draft == "half a message")
        stage.window.firstResponder?.tryToPerform(#selector(FieldView.Area.redo(_:)), with: nil)
        #expect(rig.talk("b").draft == "more")
    }

    @Test func bracketsTurnTheFilesWhileTheBoxIsEmpty() async throws {
        let (rig, stage, box) = try await open()
        let file = { Change(path: "/w/\($0)", name: $0, added: 1, removed: 0, why: "", lines: []) } as (String) -> Change
        rig.model.read(nil, of: "a")
        rig.model.hear(.changes(id: "a", files: [file("a"), file("b"), file("c")]))
        await stage.settle(0.2)
        stage.window.makeFirstResponder(box)
        #expect(try press("]", 30, at: 100, in: stage))
        #expect(try press("]", 30, at: 100.2, in: stage))
        #expect(rig.model.review?.at == 2 && rig.talk("a").draft.isEmpty)
        write("see x", box)
        try press("[", 33, at: 110, in: stage)
        #expect(rig.model.review?.at == 2 && rig.talk("a").draft == "see x[")
    }

    @Test func searchingGivesTheKeyboardBackToClaudesOwnScreen() async throws {
        let rig = Rig([.plain("a")])
        rig.change("a") { $0.terminal = true }
        let stage = await Stage(rig.model)
        stage.rig = rig
        let own = try #require(stage.window.firstResponder)
        #expect(own !== stage.window && own is NSView)
        for back in [{ _ = $0.press(.escape, typing: true) }, { $0.go(to: "a") }] as [(BoardModel) -> Void] {
            rig.model.perform(.find)
            await stage.settle(0.2)
            #expect(stage.window.firstResponder !== own)
            back(rig.model)
            await stage.settle(0.2)
            #expect(stage.window.firstResponder === own)
        }
    }

    /// The outline shows who is written to, so the keyboard may never be anywhere else.
    @Test func theKeyboardIsAlwaysInTheFrontPane() async throws {
        let rig = Rig([.plain("a"), .plain("b"), .plain("c"), .plain("d", ask: .pick("q", Question("Which?", ["One", "Two"])))])
        let stage = await Stage(rig.model)
        stage.rig = rig
        func written() -> String? { (stage.window.firstResponder as? FieldView.Area)?.prompt }
        func ways() -> [(String, () -> Void, String?)] {
            [("sidebar", { rig.model.go(to: "a") }, "Message a"),
             ("dropped beside", { rig.model.place("b", .right, of: "a") }, "Message b"),
             ("clicked", { rig.model.touch("a") }, "Message a"),
             ("dropped below", { rig.model.place("c", .below, of: "b") }, "Message c"),
             ("closed", { rig.model.closePane("c") }, "Message \(rig.model.front ?? "")"),
             ("traded", { rig.model.swap("a", for: "c") }, "Message c"),
             ("all", { rig.model.perform(.layOutAll) }, "Message c"),
             // One key answers a question, and it must not end up in someone else's box.
             ("question", { rig.model.touch("d") }, nil)]
        }
        for index in ways().indices {
            let way = ways()[index]
            way.1()
            await stage.settle(0.15)
            let expected = way.0 == "closed" ? rig.model.front.map { "Message \($0)" } : way.2
            #expect(written() == expected, "\(way.0)")
        }
        // And the other way round: whoever gets the keyboard comes to the front.
        let box = try #require(stage.find(FieldView.Area.self).first { $0.prompt == "Message b" })
        stage.window.makeFirstResponder(box)
        #expect(rig.model.front == "b")
    }

    @Test func returnSendsAndTheBoxIsEmptyAgain() async throws {
        let (rig, stage, box) = try await open(.plain("a", .asleep))
        box.insertText("Fix the list", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(rig.talk("a").draft == "Fix the list")
        #expect(rig.sent.contains(.warm(id: "a")))
        box.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await stage.settle(0.2)
        #expect(rig.sent.last == .say(id: "a", text: "Fix the list", files: []))
        #expect(box.string.isEmpty)
    }

    @Test func theBoxGrowsWithItsWordsUpToAPoint() async throws {
        let (_, stage, box) = try await open()
        let field = try #require(box.enclosingScrollView), one = field.frame.height
        box.insertText("one\ntwo\nthree", replacementRange: NSRange(location: NSNotFound, length: 0))
        await stage.settle(0.2)
        #expect(field.frame.height == one + 48)
        box.insertText(String(repeating: "\nmore", count: 40), replacementRange: NSRange(location: NSNotFound, length: 0))
        await stage.settle(0.2)
        #expect(field.frame.height == Field.most + 20)
        #expect(box.frame.height > field.frame.height)
    }

    @Test func whatYouSaidHugsItsWordsAtEveryWidth() async throws {
        let rig = Rig([.plain("a")])
        rig.model.hear(.items(id: "a", from: 0, items: [.you(text: "Run: sleep 60", files: [])]))
        let stage = await Stage(rig.model)
        stage.rig = rig
        let usual = try #require(stage.find(ProseView.self).first).frame.width
        #expect(usual < 130)
        for width in stride(from: 1240.0, through: 700, by: -60).flatMap({ [$0, 1280 - ($0 - 700) / 2] }) {
            stage.window.setContentSize(NSSize(width: width, height: 820))
            await stage.settle(0.06)
            #expect(try #require(stage.find(ProseView.self).first).frame.width == usual, "\(width)")
        }
    }

    /// A growing box must not cover the last words.
    @Test func theConversationMakesRoomForTheBox() async throws {
        let (rig, stage, box) = try await open()
        rig.model.hear(.items(id: "a", from: 0, items: says(60)))
        await stage.settle(0.2)
        let list = try #require(stage.find(ConversationView.self).first), before = try #require(list.top(of: 59))
        box.insertText("one\ntwo\nthree", replacementRange: NSRange(location: NSNotFound, length: 0))
        await stage.settle()
        #expect(abs(try #require(list.top(of: 59)) - (before - 48)) < 1)
    }

    @Test func aDraftStaysWithItsSession() async throws {
        let rig = Rig([.plain("a"), .plain("b")])
        let stage = await Stage(rig.model)
        stage.rig = rig
        try #require(stage.find(FieldView.Area.self).first).insertText("for a", replacementRange: NSRange(location: NSNotFound, length: 0))
        rig.model.go(to: "b")
        await stage.settle(0.2)
        #expect(try #require(stage.find(FieldView.Area.self).first).string.isEmpty)
        rig.model.go(to: "a")
        await stage.settle(0.2)
        #expect(try #require(stage.find(FieldView.Area.self).first).string == "for a")
    }

    @Test func pastedFilesAreHandedOver() async throws {
        let (rig, _, box) = try await open()
        let board = NSPasteboard(name: NSPasteboard.Name("bellboard.tests"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([URL(filePath: "/tmp/a b.png") as NSURL])
        #expect(box.take(board))
        #expect(rig.talk("a").files == ["/tmp/a b.png"] && box.string.isEmpty)
        board.clearContents()
        board.setString("just words", forType: .string)
        #expect(!box.take(board))
    }

    @Test func keysMeanWhatTheyShould() throws {
        let press = Doorkeeper.Keeper.press
        #expect(press(try key("\u{1B}", 53)) == .escape)
        #expect(press(try key("\r", 36)) == .enter)
        #expect(press(try key("\r", 36, .command)) == .commandEnter)
        #expect(press(try key("\r", 36, .shift)) == nil)
        #expect(press(try key("3", 20)) == .digit(3))
        #expect(press(try key("3", 20, .command)) == nil)
        #expect(press(try key("0", 29)) == nil)
        #expect(press(try key("[", 33)) == .bracketLeft)
        #expect(press(try key("a", 0)) == nil)
        #expect(press(try key("\u{F700}", 126)) == .up)
        #expect(press(try key("\u{F701}", 125)) == .down)
        #expect(press(try key("\u{F701}", 125, .command)) == .commandDown)
        #expect(press(try key("\u{F700}", 126, .shift)) == nil)
    }

    @Test func theWindowsButtonsStandInTheSidebar() async throws {
        let stage = await Stage(Sample.model(.main))
        let close = try #require(stage.window.standardWindowButton(.closeButton)), zoom = try #require(stage.window.standardWindowButton(.zoomButton))
        let content = try #require(stage.window.contentView)
        let first = close.convert(close.bounds, to: content), last = zoom.convert(zoom.bounds, to: content)
        #expect(first.minX == 25 && last.minX == 65)
        #expect(abs((content.isFlipped ? first.midY : content.bounds.height - first.midY) - 32) < 0.6)
    }
}

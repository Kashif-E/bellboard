import AppKit
import SwiftUI
import Testing
@testable import Screen

struct BoxTests {
    @Test func eighthBlocksGrowTheRightWay() {
        #expect(Box("▁") == .blocks([CGRect(x: 0, y: 0.875, width: 1, height: 0.125)], solid: 1))
        #expect(Box("█") == .blocks([CGRect(x: 0, y: 0, width: 1, height: 1)], solid: 1))
        #expect(Box("▌") == .blocks([CGRect(x: 0, y: 0, width: 0.5, height: 1)], solid: 1))
        #expect(Box("▏") == .blocks([CGRect(x: 0, y: 0, width: 0.125, height: 1)], solid: 1))
    }

    @Test func everyBlockElementIsDrawnAndLettersAreNot() throws {
        for value in UInt32(0x2580)...0x259F {
            let scalar = try #require(Unicode.Scalar(value))
            #expect(Box(Character(scalar)) != nil, "\(scalar)")
        }
        #expect(Box("╭") != nil && Box("─") != nil)
        #expect(Box("a") == nil && Box("╳") == nil)
    }
}

struct WordTests {
    private func link(_ text: String, _ at: Int) -> String? {
        Written([.init(at: 0, cells: text.count, text: text)], columns: text.count).link(at: at)?.url.absoluteString
    }

    @Test func findsTheLinkUnderThePointer() {
        let text = "see (https://claude.com/code). and more"
        #expect(link(text, 12) == "https://claude.com/code")
        #expect(link(text, 5) == "https://claude.com/code")
        #expect(link(text, 1) == nil)
        #expect(link(text, 4) == nil)
        #expect(link(text, 33) == nil)
        #expect(link(text, 400) == nil)
    }

    @Test func onlyWebLinksOpen() {
        #expect(Written.openable("file:///etc/passwd") == nil)
        #expect(Written.openable("https://") == nil)
        #expect(Written.openable("https://a.b")?.absoluteString == "https://a.b")
        #expect(link("httpx-thing", 2) == nil)
        #expect(link("javascript:http", 2) == nil)
    }

    @Test func aLinkAfterWideLettersIsWhereItIsSeen() {
        let row: [Frame.Run] = [.init(at: 0, cells: 4, text: "日本"), .init(at: 5, cells: 12, text: "https://a.bc", style: .underline)]
        let written = Written(row, columns: 20)
        #expect(written.text == "日本 https://a.bc   ")
        #expect(written.link(at: 9)?.columns == 5..<17)
        #expect(written.link(at: 1) == nil)
    }

    @Test func droppedPathsAreSafeToPaste() {
        #expect(Pasted.quoted("/a/b-c.png") == "/a/b-c.png")
        #expect(Pasted.quoted("/a/né1.png") == "/a/né1.png")
        #expect(Pasted.quoted("/a/my file's.png") == #"'/a/my file'\''s.png'"#)
        #expect(Pasted.quoted("/a/$(rm).png") == "'/a/$(rm).png'")
    }

    @Test func lettersStandWhereTheTerminalPutThem() {
        let columns = { (text: String, cells: Int) in Frame.Run(at: 3, cells: cells, text: text).letters.map(\.column) }
        #expect(columns("abc", 3) == [3, 4, 5])
        #expect(columns("日本語", 6) == [3, 5, 7])
        #expect(columns("a日b", 4) == [3, 4, 6])
        #expect(columns("👍a", 3) == [3, 5])
        #expect(columns("🇵🇰a", 3) == [3, 5])
        #expect(columns("e\u{301}a", 2) == [3, 4])
        #expect(columns("⏺ x", 3) == [3, 4, 5])
    }
}

@MainActor struct KeyTests {
    private func press(_ characters: String, _ plain: String? = nil, code: UInt16, _ held: NSEvent.ModifierFlags = []) throws -> Press {
        Press(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: plain ?? characters, isARepeat: false, keyCode: code)))
    }

    @Test func plainTypingIsLeftToTextInput() throws {
        #expect(try press("a", code: 0) == .text)
        #expect(try press("A", code: 0, .shift) == .text)
        // A dead key, and an Option symbol.
        #expect(try press("", "e", code: 14, .option) == .text)
        #expect(try press("å", "a", code: 0, .option) == .text)
    }

    @Test func theAppsOwnShortcutsPassThrough() throws {
        #expect(try press("j", code: 38, .command) == .pass)
        #expect(try press("\r", code: 36, .command) == .pass)
        #expect(try press("t", code: 17, [.command, .option]) == .pass)
        #expect(try press("c", code: 8, [.command, .shift]) == .pass)
        #expect(try press("c", code: 8, .command) == .copy)
        #expect(try press("v", code: 9, .command) == .paste)
    }

    @Test func keysThatAreNotTextGoByName() throws {
        #expect(try press("\r", code: 36) == .key("enter"))
        #expect(try press("\u{3}", code: 76) == .key("enter"))
        #expect(try press("\u{19}", code: 48, .shift) == .key("tab"))
        #expect(try press("\u{1b}", code: 53) == .key("escape"))
        #expect(try press("\u{7f}", code: 51) == .key("backspace"))
        #expect(try press("\u{f728}", code: 117, .function) == .key("delete"))
        #expect(try press("\u{f700}", code: 126, [.function, .numericPad]) == .key("up"))
        #expect(try press("\u{f72c}", code: 116, .function) == .key("pageup"))
        #expect(try press("\u{f702}", code: 123, [.command, .function]) == .key("left"))
        #expect(try press("\u{7f}", code: 51, .command) == .key("backspace"))
        // F5 has no name in the protocol, and must not arrive as an unreadable letter.
        #expect(try press("\u{f708}", code: 96, .function) == .pass)
    }

    @Test func controlAndClaudesOwnOptionKeys() throws {
        #expect(try press("\u{3}", "c", code: 8, .control) == .key("c"))
        // Control-M and Control-[ are not return and escape.
        #expect(try press("\r", "m", code: 46, .control) == .key("m"))
        #expect(try press("\u{1b}", "[", code: 33, .control) == .key("["))
        #expect(try press("π", "p", code: 35, .option) == .key("p"))
    }
}

/// What the terminal said, and a window that is never shown.
@MainActor private final class Stage {
    var acts: [ScreenAct] = []
    let view = Terminal(cell: 8)
    let window: NSWindow

    init(_ frame: Frame? = nil, size: CGSize = CGSize(width: 320, height: 180)) {
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.act = { [unowned self] in acts.append($0) }
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        view.show(frame)
    }

    /// The view tells things a moment later, in line on the main actor. This stands in that line behind it, twice, for
    /// what the first moment put there.
    func settle() async {
        for _ in 0..<2 { await Task { @MainActor in }.value }
    }

    /// `x` and `y` from the top left.
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, _ held: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: held, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }
}

@MainActor struct TerminalTests {
    private func row(_ text: String) -> Frame {
        Frame(columns: 40, lines: 10, rows: [[.init(at: 0, cells: text.count, text: text)]], cursor: .init(column: 2, line: 0, shape: .block), back: 0)
    }

    @Test func saysHowManyCellsFitOnceForEachSize() async throws {
        let stage = Stage()
        await stage.settle()
        #expect(stage.acts == [.resize(columns: 40, lines: 10)])
        stage.view.setFrameSize(CGSize(width: 323, height: 183))
        stage.view.setFrameSize(CGSize(width: 400, height: 180))
        stage.view.setFrameSize(CGSize(width: 480, height: 180))
        await stage.settle()
        #expect(stage.acts == [.resize(columns: 40, lines: 10), .resize(columns: 60, lines: 10)])
        stage.view.cellWidth = 10
        await stage.settle()
        #expect(stage.acts.last == .resize(columns: 48, lines: 7))
        // Never so small that Claude cannot draw.
        stage.view.setFrameSize(CGSize(width: 30, height: 20))
        await stage.settle()
        #expect(stage.acts.last == .resize(columns: 20, lines: 5))
    }

    @Test func typingAndComposing() {
        let stage = Stage(row("> "))
        let none = NSRange(location: NSNotFound, length: 0)
        stage.view.insertText("a", replacementRange: none)
        stage.view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        #expect(stage.view.hasMarkedText() && stage.view.markedRange() == NSRange(location: 0, length: 2))
        stage.view.insertText("你", replacementRange: none)
        #expect(!stage.view.hasMarkedText())
        #expect(stage.acts == [.type("a", paste: false), .type("你", paste: false)])
        // Given up: nothing is typed.
        stage.view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        stage.view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        stage.view.unmarkText()
        #expect(stage.acts.count == 2)
    }

    @Test func holdingAKeyAndChoosingAnAccentReplacesTheLetter() {
        let stage = Stage(row("> "))
        stage.view.insertText("e", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(stage.view.selectedRange() == NSRange(location: 1, length: 0))
        #expect(stage.view.attributedSubstring(forProposedRange: NSRange(location: 0, length: 1), actualRange: nil)?.string == "e")
        stage.view.insertText("é", replacementRange: NSRange(location: 0, length: 1))
        let back = ScreenAct.key("backspace", shift: false, control: false, option: false, command: false)
        #expect(stage.acts == [.type("e", paste: false), back, .type("é", paste: false)])
    }

    @Test func choosingCharactersHappensAtTheCursor() {
        let stage = Stage(row("> "))
        let spot = stage.view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let expected = stage.window.convertToScreen(stage.view.convert(CGRect(x: 16, y: 0, width: 8, height: 18), to: nil))
        #expect(spot == expected)
    }

    @Test func aHiddenCursorIsFoundByTheOneClaudeDraws() {
        var frame = row("> hi")
        frame.cursor = nil
        frame.rows.append([.init(at: 0, cells: 2, text: "> "), .init(at: 2, cells: 1, text: " ", ink: 0xffffff, paper: 0x222222)])
        frame.rows.append([.init(at: 0, cells: 4, text: "help")])
        #expect(frame.spot == (2, 1))
    }

    @Test func theMouseGoesInCells() throws {
        let stage = Stage(row("words"))
        try stage.view.mouseDown(with: stage.mouse(.leftMouseDown, 17, 20, clicks: 2, .option))
        try stage.view.mouseDragged(with: stage.mouse(.leftMouseDragged, 18, 21))
        try stage.view.mouseDragged(with: stage.mouse(.leftMouseDragged, 30, 21))
        // Past the edge is the last cell, not beyond it.
        try stage.view.mouseDragged(with: stage.mouse(.leftMouseDragged, 9000, -40))
        try stage.view.mouseUp(with: stage.mouse(.leftMouseUp, 30, 21))
        #expect(stage.acts == [
            .mouse(.press, column: 2, line: 1, clicks: 2, shift: false, option: true, control: false),
            .mouse(.drag, column: 3, line: 1, clicks: 1, shift: false, option: false, control: false),
            .mouse(.drag, column: 39, line: 0, clicks: 1, shift: false, option: false, control: false),
            .mouse(.release, column: 3, line: 1, clicks: 1, shift: false, option: false, control: false),
        ])
    }

    @Test func commandClickOpensOnlyWebAddresses() throws {
        let stage = Stage(row("https://a.bc file:///etc/passwd"))
        for x in [20.0, 150] {
            try stage.view.mouseDown(with: stage.mouse(.leftMouseDown, x, 5, .command))
            try stage.view.mouseUp(with: stage.mouse(.leftMouseUp, x, 5, .command))
        }
        #expect(stage.acts == [.open(try #require(URL(string: "https://a.bc")))])
    }

    @Test func aTrackpadScrollsExactly() throws {
        let stage = Stage(row("words"))
        for _ in 0..<27 {
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0))
            stage.view.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        }
        // 108 points are 6 lines of 18, one at a time.
        let lines = stage.acts.map { act -> Int in if case .scroll(let lines, _, _) = act { lines } else { 0 } }
        #expect(lines == [1, 1, 1, 1, 1, 1])
        let back = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0))
        stage.view.scrollWheel(with: try #require(NSEvent(cgEvent: back)))
        guard case .scroll(-2, _, _)? = stage.acts.last else { Issue.record("went \(String(describing: stage.acts.last))"); return }
    }

    @Test func whatAPasteboardHolds() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        #expect(Pasted(board) == nil)
        board.writeObjects([URL(filePath: "/tmp/a b.png") as NSURL, URL(filePath: "/tmp/c.txt") as NSURL])
        #expect(Pasted(board) == .text("'/tmp/a b.png' /tmp/c.txt "))
        board.clearContents()
        board.setString("two\nlines", forType: .string)
        #expect(Pasted(board) == .text("two\nlines"))
        board.clearContents()
        let picture = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        board.setData(picture.representation(using: .png, properties: [:]), forType: .png)
        #expect(Pasted(board) == .picture)
    }

    @Test func copyIsOfferedWhenSomethingIsSelected() {
        let stage = Stage(row("words"))
        let item = NSMenuItem(title: "Copy", action: #selector(Terminal.copy(_:)), keyEquivalent: "")
        #expect(!stage.view.validateMenuItem(item))
        stage.view.show(Frame(columns: 40, lines: 1, rows: [[.init(at: 0, cells: 1, text: "w", style: .selected)]], cursor: nil, back: 0))
        #expect(stage.view.validateMenuItem(item))
        stage.view.copy(nil)
        #expect(stage.acts == [.copy])
    }

    @Test func voiceOverReadsTheLines() {
        let stage = Stage(row("words   "))
        #expect(stage.view.accessibilityValue() as? String == "words")
    }

    @Test func takesTheKeyboardWhenAskedAndGivesItBack() async throws {
        let stage = Stage(row("words"))
        stage.view.wantsKeys = true
        await stage.settle()
        #expect(stage.window.firstResponder === stage.view)
        // Someone searched for a while, and is back.
        stage.window.makeFirstResponder(nil)
        stage.view.asked += 1
        await stage.settle()
        #expect(stage.window.firstResponder === stage.view)
        stage.view.wantsKeys = false
        await stage.settle()
        #expect(stage.window.firstResponder !== stage.view)
        stage.view.asked += 1
        await stage.settle()
        #expect(stage.window.firstResponder !== stage.view)
    }
}

import AppKit
import Testing
@testable import Board

@MainActor
struct MarkdownTests {
    private func lay(_ text: String, live: Bool = false) -> NSAttributedString { Markdown.lay(text, size: 17, live: live) }
    private func style(_ text: NSAttributedString, at words: String) -> NSParagraphStyle? {
        look(text, .paragraphStyle, at: words) as? NSParagraphStyle
    }
    private func look(_ text: NSAttributedString, _ key: NSAttributedString.Key, at words: String) -> Any? {
        let range = (text.string as NSString).range(of: words)
        return range.location == NSNotFound ? nil : text.attribute(key, at: range.location, effectiveRange: nil)
    }

    @Test func theMarksGoAndTheWordsStay() {
        let text = lay("# Head\n\nIt is **bold** and *slanted*, with `code`.\n\n1. One\n2. Two\n\n- [x] Done\n- [ ] Not yet")
        #expect(text.string == "Head\nIt is bold and slanted, with code.\n1.\tOne\n2.\tTwo\n✓\tDone\n○\tNot yet")
        #expect((look(text, .font, at: "slanted") as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect(look(text, .inlineCode, at: "code") != nil)
    }

    @Test func boldInAHeadingIsNotLighterThanTheHeading() {
        let text = lay("# One **two**")
        #expect(look(text, .font, at: "One") as? NSFont == look(text, .font, at: "two") as? NSFont)
    }

    /// The shade behind code would otherwise run on to the edge of the page.
    @Test func whatEndsAParagraphEndsWithIt() {
        let text = lay("Fix `total()`\n\nSee [this](https://example.com)\n\nNext")
        for (at, letter) in text.string.enumerated() where letter == "\n" {
            let looks = text.attributes(at: at, effectiveRange: nil)
            #expect(looks[.backgroundColor] == nil && looks[.inlineCode] == nil && looks[.link] == nil)
        }
    }

    @Test func aSingleLineBreakStays() {
        #expect(lay("one\ntwo").string == "one\u{2028}two")
    }

    @Test func codeIsCopiedExactly() {
        let code = "if a {\n    b(\"**c**\")\n\n}"
        let text = lay("Here:\n\n```swift\n\(code)\n```\n\nDone.")
        #expect(look(text, .code, at: "if a") as? String == code)
        #expect(text.string == "Here:\n\(code)\nDone.")
        #expect(look(text, .code, at: "Done") == nil)
        #expect(style(text, at: "b(")?.textBlocks.first is Slab)
    }

    @Test func aTableIsATable() throws {
        let text = lay("Before\n\n| A | B |\n|---|---|\n| one | |\n| three | four |\n\nAfter")
        let first = try #require(style(text, at: "one")?.textBlocks.first as? NSTextTableBlock)
        let last = try #require(style(text, at: "four")?.textBlocks.first as? NSTextTableBlock)
        #expect(first.table === last.table && first.table.numberOfColumns == 2)
        #expect((first.startingRow, first.startingColumn) == (1, 0))
        #expect((last.startingRow, last.startingColumn) == (2, 1))
        #expect(style(text, at: "After")?.textBlocks.isEmpty == true)
    }

    /// Room above a quote belongs outside its line, not beside it.
    @Test func aQuoteKeepsItsDistance() throws {
        let bar = try #require(style(lay("Before\n\n> Someone else’s\n>\n> words"), at: "Someone")?.textBlocks.first as? Bar)
        #expect(bar.width(for: .margin, edge: .minY) == 20)
        #expect(style(lay("Before\n\n> Someone else’s\n>\n> words"), at: "Someone")?.paragraphSpacingBefore == 0)
        #expect(style(lay("Before\n\n> Someone else’s\n>\n> words"), at: "words")?.paragraphSpacingBefore == 20)
    }

    // MARK: Half written

    @Test(arguments: [
        ("It is **ha", "It is ha"), ("It is **half**", "It is half"), ("It is **", "It is "), ("Run `npm t", "Run npm t"),
        ("See [the no", "See the no"), ("See [the notes](https://exa", "See the notes"), ("See [the notes](https://example.com)", "See the notes"),
        ("Words\n-", "Words"), ("Words\n\n##", "Words"), ("Words\n--", "Words"), ("```swift\nlet a", "let a"),
    ])
    func halfOfItShowsNoMarks(_ text: String, _ shown: String) {
        #expect(lay(text, live: true).string.trimmingCharacters(in: .whitespacesAndNewlines) == shown.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func aTableIsNeverShownAsBars() {
        let whole = "Words\n\n| A | B |\n|---|---|\n| one | two |\n"
        for end in 1...whole.count {
            let text = lay(String(whole.prefix(end)), live: true).string
            #expect(!text.contains("|") && !text.contains("--"), "after \(end) letters: \(text)")
        }
    }

    /// Whatever arrives, letter by letter, something is shown and nothing breaks.
    @Test func anyBeginningCanBeShown() {
        let whole = PictureTests.long
        for end in stride(from: 1, to: whole.count, by: 3) {
            let text = lay(String(whole.prefix(end)), live: true)
            #expect(end < 4 || text.length > 0)
            #expect(!text.string.contains("**"), "after \(end) letters")
        }
    }

    // MARK: Drawn

    @Test func aLongLineOfCodeWraps() {
        let view = ProseView()
        view.show(lay("```\n\(String(repeating: "word ", count: 80))\n```"))
        #expect(view.size(400).width <= 400)
        #expect(view.size(400).height > view.size(800).height)
    }

    @Test func pointingAtCodeOffersToCopyIt() throws {
        let view = ProseView()
        view.show(lay("Words\n\n```\nlet a = 1\n```"))
        view.setFrameSize(NSSize(width: 500, height: view.size(500).height))
        view.offerCopy(at: NSPoint(x: 40, y: 4))
        #expect(!view.subviews.contains { !$0.isHidden })
        view.offerCopy(at: NSPoint(x: 40, y: view.bounds.maxY - 20))
        let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
        #expect(!button.isHidden && view.bounds.contains(button.frame) && button.toolTip == "Copy")
    }

    /// The shade behind code ran on to the edges of the page where the code went on to the next line.
    @Test(arguments: [
        "- Run `npm run migrate now for staging and invoices` first", "Some words and then `npm run migrate now for staging and invoices` first",
        "# Head with `npm run migrate now for staging and invoices` in it", "> Quoted `npm run migrate now for staging and invoices` words",
        "| File | What |\n|---|---|\n| `npm run migrate now for staging and invoices and all the others` | Words that need some room of their own here |",
    ], [false, true])
    func theShadeStandsBehindTheCodeAndNowhereElse(_ text: String, dark: Bool) throws {
        let view = ProseView()
        view.show(lay(text))
        let picture = try Stage.picture(view, width: 300, dark: dark)
        let pieces = try codeLines(view)
        #expect(pieces.count > 1)
        let page = try #require(picture.colorAt(x: 4, y: 4))
        let shaded = { (x: CGFloat, y: CGFloat) -> Bool in
            // The picture has a margin of 16 around what is 300 wide.
            guard let color = picture.colorAt(x: Int((x + 16) * 2), y: Int((y + 16) * 2)) else { return false }
            return abs(color.brightnessComponent - page.brightnessComponent) > 0.02
        }
        for piece in pieces {
            // Just outside its letters, above and below their middle, where no letter reaches.
            for y in [piece.midY - 3, piece.midY, piece.midY + 3] {
                #expect(shaded(piece.minX - 1.5, y) && shaded(piece.maxX + 1.5, y), "not behind its letters: \(piece)")
                #expect(!shaded(piece.minX - 4.5, y) && (piece.maxX + 4.5 > 296 || !shaded(piece.maxX + 4.5, y)), "beside its letters: \(piece)")
            }
        }
    }

    /// Where the letters of code stand, line by line.
    private func codeLines(_ view: ProseView) throws -> [NSRect] {
        let layout = try #require(view.layoutManager), storage = try #require(view.textStorage)
        var pieces: [NSRect] = []
        storage.enumerateAttribute(.inlineCode, in: NSRange(location: 0, length: storage.length)) { found, range, _ in
            guard found != nil else { return }
            let all = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: all) { line, _, _, glyphs, _ in
                var own = NSIntersectionRange(glyphs, all)
                while storage.mutableString.character(at: NSMaxRange(own) - 1) == 32 { own.length -= 1 }
                let letter = (storage.attribute(.font, at: own.location, effectiveRange: nil) as? NSFont)?.maximumAdvancement.width ?? 0
                let from = layout.location(forGlyphAt: own.location).x, to = layout.location(forGlyphAt: NSMaxRange(own) - 1).x + letter
                pieces.append(NSRect(x: line.minX + from, y: line.minY, width: to - from, height: line.height))
            }
        }
        return pieces
    }

    @Test func codeStandsOnTheSameLineAsTheWordsAroundIt() throws {
        for text in ["Words `code`", "# Words `code`", "| Words `code` |\n|---|"] {
            let view = ProseView()
            view.show(lay(text))
            _ = view.size(500)
            let layout = try #require(view.layoutManager), letters = view.string as NSString
            let foot = { (word: String) in layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: letters.range(of: word).location)).y }
            #expect(abs(foot("Words") - foot("code")) < 0.01, "\(text)")
        }
    }

    // MARK: Tables

    /// The lines a view breaks its words into.
    private func lines(_ view: ProseView, _ width: CGFloat) throws -> [String] {
        _ = view.size(width)
        let layout = try #require(view.layoutManager)
        var lines: [String] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, glyphs, _ in
            lines.append((view.string as NSString).substring(with: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
        }
        return lines
    }

    @Test(arguments: [(592.0, 17.0), (440, 15)])
    func aTableBreaksNoWordWhereThereIsRoom(_ room: (width: Double, size: Double)) throws {
        let view = ProseView()
        let files = "| File | What changed | Why | Risk |\n|---|---|---|---|\n| InvoiceRepository.swift | Asks for all lines at once | One question for every row made the list slow | Low |"
        view.show(Markdown.lay(files, size: room.size))
        let broken = try lines(view, room.width).filter { ![" ", "\n"].contains($0.suffix(1)) && !$0.hasSuffix("Low") }
        #expect(broken.isEmpty, "\(broken)")
    }

    @Test func columnsShareTheRoomByWhatIsInThem() {
        let share = { (room: CGFloat, asks: [Grid.Ask]) in Grid.share(room, asks).map { ($0 * 10).rounded() / 10 } }
        // Everything fits: even columns, as far as it can.
        #expect(share(300, [(40, 20), (60, 20), (50, 20)]) == [100, 100, 100])
        #expect(share(300, [(200, 20), (30, 20), (40, 20)]) == [200, 50, 50])
        // Short cells stay on one line, long ones share what is left by how much they hold.
        #expect(share(300, [(120, 120), (30, 20), (1000, 50), (500, 50)]) == [120, 30, 83.9, 66.1])
        // Not even the words fit: only the longest give way.
        #expect(share(200, [(300, 180), (30, 30), (400, 120)]) == [85, 30, 85])
        #expect(share(100, []) == [])
        for room in stride(from: 50.0, to: 900, by: 37) {
            #expect(abs(Grid.share(room, [(300, 180), (31, 30), (400, 120), (90, 10)]).reduce(0, +) - room) < 0.01)
        }
    }

    /// The lines under its rows went on in pieces, or stopped short of the edge.
    @Test func aTableIsAsWideAsThePage() throws {
        for columns in 1...6 {
            let view = ProseView()
            let row = { (word: String) in "|" + String(repeating: " \(word) |", count: columns) + "\n" }
            view.show(lay(row("Name") + row("---") + row("one two three four five")))
            _ = view.size(446)
            let layout = try #require(view.layoutManager), storage = try #require(view.textStorage)
            var frames: [NSRect] = []
            storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { style, range, _ in
                guard let block = (style as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock, block.startingRow == 1 else { return }
                frames.append(layout.boundsRect(for: block, glyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)))
            }
            #expect(frames.count == columns && frames.first?.minX == 0 && frames.last?.maxX == 440)
            for (one, next) in zip(frames, frames.dropFirst()) { #expect(one.maxX == next.minX) }
        }
    }

    // MARK: Where code breaks

    static let command = "aws ssm put-parameter --name /shop/staging/total --value 10 --type String --overwrite --region us-east-1"

    /// "--" at the end of a line, and "overwrite" on the next, is another command.
    @Test func aCommandBreaksOnlyAtItsSpaces() throws {
        for text in [Prose.plain(Self.command, .mono(14), line: 21), lay("```\n\(Self.command)\n```"), lay("Run `\(Self.command)`")] {
            let view = ProseView()
            view.show(text)
            for width in stride(from: 296.0, to: 700, by: 11) {
                let lines = try lines(view, width)
                #expect(lines.dropLast().allSatisfy { $0.hasSuffix(" ") || $0.hasSuffix("\n") || text.string.hasPrefix("Run") && !$0.hasSuffix("-") }, "at \(width): \(lines)")
            }
        }
    }

    /// A path AppKit will not part from the word before it still breaks at a slash and not inside a name.
    @Test func aPathTooLongForALineBreaksAtItsSlashes() throws {
        let view = ProseView()
        view.show(Prose.plain(Self.command, .mono(14), line: 21))
        #expect(try lines(view, 218)[1...2] == ["--name /shop/staging/", "total --value 10 "])
        view.show(Prose.plain("short", .mono(14), line: 21))
        _ = view.size(218)
        view.show(Prose.plain("open https://example.com/first/second/third", .mono(14), line: 21))
        #expect(try lines(view, 218) == ["open ", "https://example.com/", "first/second/third"])
    }

    @Test func whatIsTooLongForALineStillShows() throws {
        let long = ["--" + String(repeating: "very-", count: 60) + "long", String(repeating: "-", count: 300), "a " + String(repeating: "x", count: 300), "https://example.com/" + String(repeating: "some-folder/", count: 30)]
        for word in long {
            for text in [Prose.plain(word, .mono(14), line: 21), lay("- `\(word)`"), lay("| A | B |\n|---|---|\n| `\(word)` | b |")] {
                let view = ProseView()
                view.show(text)
                let lines = try lines(view, 300)
                #expect(lines.joined() == text.string)
                #expect(view.size(300).width <= 300 && !lines.contains("--"))
            }
        }
    }

    /// Continued lines begin further in than their first, and nothing of that is in the words.
    @Test func whatIsCopiedIsWhatWasWritten() throws {
        let code = "\(Self.command)\n    \(Self.command)\n\tif a {}"
        for text in [Prose.plain(code, .mono(14), line: 21), lay("```\n\(code)\n```")] {
            let view = ProseView()
            view.show(text)
            #expect(try lines(view, 404).count > 5)
            let layout = try #require(view.layoutManager)
            let start = { (word: String, from: Int) -> CGFloat in
                let at = (view.string as NSString).range(of: word, range: NSRange(location: from, length: view.string.utf16.count - from)).location
                return layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: at), effectiveRange: nil).minX
            }
            #expect(start("us-east-1", 0) > start("aws", 0))
            #expect(start("us-east-1", Self.command.count + 1) > start("us-east-1", 0))
            view.selectAll(nil)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
            #expect(board.string(forType: .string) == code)
        }
        let view = ProseView()
        view.show(lay("Run `npm test -- --all` now"))
        #expect(view.string == "Run npm test -- --all now")
    }
}

/// Changed lines, as they are drawn.
@MainActor
struct DiffTests {
    private func show(_ lines: [String]) throws -> (DiffView, NSTextView) {
        let view = DiffView(foot: 0)
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 200)
        view.show(lines.enumerated().map { Line(mark: .added, number: $0 + 1, text: $1) })
        view.layoutSubtreeIfNeeded()
        let sheet = try #require(view.documentView as? NSTextView), layout = try #require(sheet.layoutManager), room = try #require(sheet.textContainer)
        layout.ensureLayout(for: room)
        return (view, sheet)
    }

    /// The end of a line with tabs in it could not be scrolled to.
    @Test(arguments: [
        String(repeating: "\t", count: 5) + "return fmt.Errorf(\"reading the invoice: %w\", errors.Join(first, second, third))",
        String(repeating: "a\t", count: 20) + "end", String(repeating: "漢字とかな", count: 20), String(repeating: "x", count: 120),
    ])
    func theEndOfALongLineCanBeReached(_ line: String) throws {
        let (_, sheet) = try show(["short", line])
        let layout = try #require(sheet.layoutManager), room = try #require(sheet.textContainer)
        var end: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: room)) { _, used, _, _, _ in end = max(end, used.maxX) }
        let past = sheet.frame.width - sheet.textContainerOrigin.x - end
        #expect(past >= 16 && past < 32, "\(past)")
    }

    @Test func aTabIsAsWideAsFourSpaces() throws {
        let (_, sheet) = try show(["\ta", "    b", "ab\tc", "abcdefgh\td", "            z"])
        let layout = try #require(sheet.layoutManager), letters = sheet.string as NSString
        let x = { (word: String) in layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: letters.range(of: word).location)).x }
        #expect(abs(x("a\n") - x("b\n")) < 0.1 && abs(x("c\n") - x("b\n")) < 0.1 && abs(x("d\n") - x("z")) < 0.1)
    }
}

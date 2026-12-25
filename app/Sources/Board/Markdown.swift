import AppKit

extension NSAttributedString.Key {
    /// On a block of code: exactly what Copy should copy.
    static let code = NSAttributedString.Key("bellboard.code")
    /// On a few letters of code inside a sentence: the font of the words around them.
    static let inlineCode = NSAttributedString.Key("bellboard.inlineCode")
}

/// Turns what Claude wrote into laid out text. One piece of text for the whole reply, so any of it can be selected
/// together: code, tables and quotes are blocks inside it.
struct Markdown {
    let size: CGFloat
    private var out = NSMutableAttributedString()
    private var last: Leaf?
    private var tables: [Int: Grid] = [:]
    private var items: Set<Int> = []
    private var quotes: [Int: Bar] = [:]

    private enum Leaf: Equatable { case text(item: Int?), heading, code, cell(table: Int), rule }
    private typealias Intent = PresentationIntent.IntentType

    /// - live: it is still being written, so its end may be half a word of markdown.
    static func lay(_ text: String, size: CGFloat, live: Bool = false) -> NSAttributedString {
        var maker = Markdown(size: size)
        let ready = prepare(text, live: live)
        do {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
            maker.take(try AttributedString(markdown: ready, options: options))
        } catch {
            log.error("reading markdown failed: \(String(describing: error), privacy: .private)")
            maker.paragraph(NSAttributedString(string: text, attributes: maker.words), leaf: .text(item: nil), style: maker.style())
        }
        return maker.out
    }

    private init(size: CGFloat) { self.size = size }

    // MARK: Before reading

    /// Keeps single line breaks, as Claude Code does, and closes what is still open at the end of a live reply.
    static func prepare(_ text: String, live: Bool) -> String {
        var fence: Substring?
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let bare = line.drop { $0 == " " }
            if let mark = ["```", "~~~"].first(where: bare.hasPrefix) {
                if fence == nil { fence = Substring(mark) } else if bare.hasPrefix(fence ?? "") { fence = nil }
                return String(line)
            }
            return fence != nil || line.isEmpty || bare.hasPrefix("|") || bare.hasPrefix("#") ? String(line) : line + "  "
        }
        guard live, fence == nil, var end = lines.popLast() else { return lines.joined(separator: "\n") }
        end = close(end.trimmingCharacters(in: .whitespaces).isEmpty ? "" : String(end.reversed().drop { $0 == " " }.reversed()))
        let bare = end.trimmed
        // Half of something that is not words yet: a lone marker, or the line under a heading or a table's names.
        if ["-", "*", "#", "##", "###", "####", "+", "`", "``", ">"].contains(bare) || (!bare.isEmpty && bare.allSatisfy { "-=".contains($0) }) { end = "" }
        if bare.hasPrefix("|") {
            let above = lines.last?.trimmed ?? "", isMarks = { (line: String) in line.allSatisfy { "|-: ".contains($0) } }
            if !above.hasPrefix("|") || isMarks(above) && isMarks(bare) { end = "" } else if isMarks(bare) { end = marks(under: above) }
        }
        // The names of a table alone are not a table yet.
        if end.trimmed.isEmpty, let above = lines.last?.trimmed, above.hasPrefix("|"), lines.dropLast().last?.trimmed.hasPrefix("|") != true {
            end = marks(under: above)
        }
        lines.append(end)
        return lines.joined(separator: "\n")
    }

    /// The line that makes a table of the names above it.
    private static func marks(under names: String) -> String { "|" + String(repeating: "---|", count: max(names.split(separator: "|").count, 1)) }

    /// "It is **half" becomes "It is **half**".
    private static func close(_ line: String) -> String {
        var line = line
        if line.count(where: { $0 == "`" }) % 2 == 1 { return line + "`" }
        // A link shows its words until its address is whole.
        if let open = line.range(of: #"\[[^\[\]]*(\]\([^)]*)?$"#, options: .regularExpression), !line.hasSuffix("]") {
            let words = line[open].dropFirst().prefix { $0 != "]" }
            line = String(line[..<open.lowerBound]) + String(words)
        }
        for mark in ["**", "~~"] where line.components(separatedBy: mark).count % 2 == 0 {
            line = line.hasSuffix(mark) ? String(line.dropLast(2)) : line + mark
        }
        return line
    }

    // MARK: Styles

    private var codeSize: CGFloat { (size * 0.84).rounded() }
    private var words: [NSAttributedString.Key: Any] { [.font: NSFont.systemFont(ofSize: size), .foregroundColor: Ink.ink] }

    private func style(_ height: CGFloat? = nil) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let height = height ?? (size * 1.6).rounded()
        (style.minimumLineHeight, style.maximumLineHeight) = (height, height)
        style.lineBreakStrategy = [.pushOut]
        return style
    }

    /// The room above a piece, given what came before it.
    private func gap(_ leaf: Leaf) -> CGFloat {
        guard let last else { return 0 }
        return switch (last, leaf) {
        case (.cell(let a), .cell(let b)) where a == b: 0
        case (_, .heading): 32
        case (.heading, _): 12
        case (.text(_?), .text(_?)): 9
        default: 20
        }
    }

    // MARK: Piece by piece

    private mutating func take(_ text: AttributedString) {
        // Runs that share their innermost block belong to one paragraph.
        var runs = text.runs[...]
        while let first = runs.first {
            let blocks = first.presentationIntent?.components ?? []
            let own = runs.prefix { ($0.presentationIntent?.components.first?.identity) == blocks.first?.identity }
            runs = runs.dropFirst(own.count)
            add(own.map { (String(text[$0.range].characters), $0.inlinePresentationIntent ?? [], $0.link) }, blocks)
        }
    }

    private mutating func add(_ runs: [(String, InlinePresentationIntent, URL?)], _ blocks: [Intent]) {
        var around: [NSTextBlock] = [], indent: CGFloat = 0, item: (id: Int, number: Int, ordered: Bool)?
        var opened = false
        var table: (id: Int, columns: Int)?, row = 0, column = 0, head = false, isCode = false, level = 0, isRule = false
        for (at, block) in blocks.enumerated().reversed() {
            switch block.kind {
            case .blockQuote:
                opened = opened || quotes[block.identity] == nil
                let bar = quotes[block.identity] ?? Bar(top: around.isEmpty ? gap(.text(item: nil)) : 0, left: indent)
                quotes[block.identity] = bar
                around.append(bar)
                indent = 0
            case .orderedList, .unorderedList: indent += size >= 16 ? 24 : 22
            case .listItem(let number):
                let ordered = blocks.dropFirst(at + 1).first.map { if case .orderedList = $0.kind { true } else { false } } ?? false
                item = (block.identity, number, ordered)
            case .codeBlock: isCode = true
            case .table(let columns): table = (block.identity, columns.count)
            case .tableHeaderRow: head = true
            case .tableRow(let index): row = index
            case .tableCell(let index): column = index
            case .header(let deep): level = deep
            case .thematicBreak: isRule = true
            case .paragraph: break
            @unknown default: break
            }
        }

        // The room above a quote is outside it.
        if opened { last = nil }
        if isRule { return rule(around) }
        if isCode { return code(runs.map(\.0).joined(), around, indent) }
        if let table { return cell(inline(runs, head ? .semibold : .regular, size - 2), table, row, column, head, around) }

        let leaf: Leaf = level > 0 ? .heading : .text(item: item?.id)
        let style = style(level > 0 ? (headSize(level) * 1.35).rounded() : nil)
        style.textBlocks = around
        var body = level > 0 ? inline(runs, NSFont.heading(headSize(level)), heading: true) : inline(runs, .regular, size)
        if let item, items.insert(item.id).inserted {
            style.paragraphSpacingBefore = gap(leaf)
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            (style.firstLineHeadIndent, style.headIndent) = (indent - 20, indent)
            var mark = item.ordered ? "\(item.number)." : "•"
            for (box, sign) in [("[ ] ", "○"), ("[x] ", "✓"), ("[X] ", "✓")] where body.string.hasPrefix(box) {
                body = body.attributedSubstring(from: NSRange(location: 4, length: body.length - 4))
                mark = sign
            }
            if item.ordered { style.firstLineHeadIndent = max(0, indent - 24) }
            let whole = NSMutableAttributedString(string: mark + "\t", attributes: words)
            if item.ordered { whole.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), range: NSRange(location: 0, length: whole.length)) }
            if mark == "•" { whole.addAttribute(.font, value: NSFont.systemFont(ofSize: size * 1.4), range: NSRange(location: 0, length: 1)) }
            whole.append(body)
            return paragraph(whole, leaf: leaf, style: style)
        }
        style.paragraphSpacingBefore = gap(leaf)
        (style.firstLineHeadIndent, style.headIndent) = (indent, indent)
        paragraph(body, leaf: leaf, style: style)
    }

    private func headSize(_ level: Int) -> CGFloat { size + (level == 1 ? 3 : level == 2 ? 1 : 0) }

    private mutating func paragraph(_ text: NSAttributedString, leaf: Leaf, style: NSParagraphStyle) {
        if out.length > 0 {
            // The end of a line looks like its last letter, less what would be drawn on to the edge of the page.
            let looks = out.attributes(at: out.length - 1, effectiveRange: nil).filter { ![.inlineCode, .kern, .link, .strikethroughStyle].contains($0.key) }
            out.append(NSAttributedString(string: "\n", attributes: looks))
        }
        let own = NSMutableAttributedString(attributedString: text)
        // An empty paragraph still has to hold its style, or a table would lose the cell.
        if own.length == 0 { own.append(NSAttributedString(string: "\u{200B}", attributes: words)) }
        let all = NSRange(location: 0, length: own.length)
        if leaf == .code { own.hang(style, .mono(codeSize)) } else { own.addAttribute(.paragraphStyle, value: style, range: all) }
        let height = style.minimumLineHeight
        own.enumerateAttributes(in: all) { looks, range, _ in
            // Letters stand in the middle of their line, as they do on the web, not at its foot. Code stands on the same
            // line as the words around it.
            guard let font = (looks[.inlineCode] ?? looks[.font]) as? NSFont else { return }
            let natural = font.ascender - font.descender
            own.addAttribute(.baselineOffset, value: max(0, (height - natural) / 2), range: range)
        }
        out.append(own)
        last = leaf
    }

    private func inline(_ runs: [(String, InlinePresentationIntent, URL?)], _ weight: NSFont.Weight, _ size: CGFloat) -> NSAttributedString {
        inline(runs, .systemFont(ofSize: size, weight: weight))
    }

    private func inline(_ runs: [(String, InlinePresentationIntent, URL?)], _ font: NSFont, heading: Bool = false) -> NSAttributedString {
        let whole = NSMutableAttributedString()
        for (text, intent, link) in runs {
            var own: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Ink.ink]
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized), !heading { own[.font] = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if intent.contains(.code) {
                own[.font] = NSFont.mono((font.pointSize * 0.88).rounded())
                own[.inlineCode] = font
            }
            if intent.contains(.strikethrough) { own[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link { own[.link] = link }
            if heading { own[.kern] = -0.2 }
            if !traits.isEmpty, let plain = own[.font] as? NSFont {
                own[.font] = NSFont(descriptor: plain.fontDescriptor.withSymbolicTraits(traits.union(plain.fontDescriptor.symbolicTraits)), size: plain.pointSize) ?? plain
            }
            // A line break inside a paragraph is not a new paragraph.
            let line = text.replacingOccurrences(of: "\n", with: "\u{2028}")
            // The shade is wider than the code in it, and is not to touch the words beside it.
            if whole.length > 0, intent.contains(.code) || whole.attribute(.inlineCode, at: whole.length - 1, effectiveRange: nil) != nil {
                whole.addAttribute(.kern, value: 2.0 as CGFloat, range: whole.mutableString.rangeOfComposedCharacterSequence(at: whole.length - 1))
            }
            whole.append(NSAttributedString(string: line, attributes: own))
        }
        return whole
    }

    private mutating func code(_ text: String, _ around: [NSTextBlock], _ indent: CGFloat) {
        let text = text.hasSuffix("\n") ? String(text.dropLast()) : text
        let block = Slab(top: gap(.code), left: indent)
        let style = style((codeSize * 1.65).rounded())
        style.textBlocks = around + [block]
        style.lineBreakStrategy = []
        let own: [NSAttributedString.Key: Any] = [.font: NSFont.mono(codeSize), .foregroundColor: Ink.ink, .code: text]
        paragraph(NSAttributedString(string: text.isEmpty ? " " : text, attributes: own), leaf: .code, style: style)
    }

    private mutating func cell(
        _ text: NSAttributedString, _ table: (id: Int, columns: Int), _ row: Int, _ column: Int, _ head: Bool, _ around: [NSTextBlock]
    ) {
        let grid = tables[table.id] ?? {
            let new = Grid(columns: table.columns)
            tables[table.id] = new
            return new
        }()
        let block = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxY)
        block.setWidth(column + 1 < table.columns ? Grid.gap : 0, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
        block.setBorderColor(Ink.line)
        block.verticalAlignment = .topAlignment
        let style = style(((size - 2) * 1.5).rounded())
        style.textBlocks = around + [block]
        grid.ask(text, in: column)
        // Cells share their borders, so AppKit gives a table no margin of its own.
        if head { style.paragraphSpacingBefore = 12 }
        paragraph(text, leaf: .cell(table: table.id), style: style)
    }

    private mutating func rule(_ around: [NSTextBlock]) {
        let style = style(1)
        style.textBlocks = around + [Hair(top: gap(.rule))]
        paragraph(NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: 1)]), leaf: .rule, style: style)
    }
}

/// A table whose columns are as wide as what stands in them asks for.
final class Grid: NSTextTable {
    static let gap: CGFloat = 18
    private static let least: CGFloat = 10
    /// How wide each column would be with nothing wrapped, and with only its words whole.
    private var asks: [Ask] = []
    /// Where each column starts on a page of some width, and between them how far apart they stand.
    private var known: (page: CGFloat, starts: [CGFloat], gap: CGFloat) = (0, [], gap)

    typealias Ask = (whole: CGFloat, word: CGFloat)

    init(columns: Int) {
        super.init()
        asks = Array(repeating: (0, 0), count: columns)
        (numberOfColumns, layoutAlgorithm, hidesEmptyCells, collapsesBorders) = (columns, .automaticLayoutAlgorithm, false, true)
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    func ask(_ text: NSAttributedString, in column: Int) {
        guard asks.indices.contains(column) else { return }
        let line = CTLineCreateWithAttributedString(text), letters = text.string as NSString
        var (start, word): (CGFloat, CGFloat) = (0, 0)
        for at in 0...letters.length {
            let letter = at < letters.length ? letters.character(at: at) : 0x2028
            guard letter == 32 || letter == 0x2028 else { continue }
            // One more, so that rounding never breaks a line that fits.
            let end = CTLineGetOffsetForStringIndex(line, at, nil)
            asks[column] = (max(asks[column].whole, ceil(abs(end - start)) + 1), max(asks[column].word, ceil(abs(end - word)) + 1))
            word = CTLineGetOffsetForStringIndex(line, at + 1, nil)
            if letter == 0x2028 { start = word }
        }
        known.page = 0
    }

    /// Room for columns side by side. Words stay whole while there is room for them, then short cells stay on one line,
    /// and long ones share the rest by how much they hold.
    static func share(_ room: CGFloat, _ asks: [Ask]) -> [CGFloat] {
        guard !asks.isEmpty else { return [] }
        let words = asks.map(\.word)
        /// The height water would stand at in the columns, poured over or cut off there.
        func level(_ sizes: [CGFloat], keeping keeps: (CGFloat, CGFloat) -> Bool) -> CGFloat {
            var rest = room, left = CGFloat(sizes.count)
            for size in sizes.sorted(by: keeps) where left > 1 && keeps(size, rest / left) { (rest, left) = (rest - size, left - 1) }
            return rest / left
        }
        if asks.reduce(0, { $0 + $1.whole }) <= room {
            let all = level(asks.map(\.whole), keeping: >)
            return asks.map { max($0.whole, all) }
        }
        if words.reduce(0, +) >= room {
            let most = level(words, keeping: <)
            return words.map { min($0, most) }
        }
        var widths = words, rest = room - words.reduce(0, +)
        var open = asks.indices.filter { asks[$0].whole > asks[$0].word }
        while let at = open.first(where: { asks[$0].whole - asks[$0].word <= rest / CGFloat(open.count) }) {
            widths[at] = asks[at].whole
            rest -= asks[at].whole - asks[at].word
            open.removeAll { $0 == at }
        }
        let more = open.reduce(0) { $0 + asks[$1].whole - asks[$1].word }
        for at in open { widths[at] += rest * (asks[at].whole - asks[at].word) / more }
        return widths
    }

    private func arrange(_ page: CGFloat) {
        guard known.page != page else { return }
        let gaps = CGFloat(max(asks.count - 1, 1)), spare = (page - asks.reduce(0) { $0 + $1.word }) / gaps
        let gap = min(max(spare.rounded(.down), Self.least), Self.gap)
        var x: CGFloat = 0
        let starts = Self.share(page - CGFloat(asks.count - 1) * gap, asks).map { width in defer { x += width + gap }; return x.rounded() }
        known = (page, starts + [page + gap], gap)
    }

    override func rect(for block: NSTextTableBlock, layoutAt point: NSPoint, in page: NSRect, textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var own = super.rect(for: block, layoutAt: point, in: page, textContainer: textContainer, characterRange: characterRange)
        arrange(page.width)
        guard asks.indices.contains(block.startingColumn) else { return own }
        let start = known.starts[block.startingColumn]
        (own.origin.x, own.size.width) = (page.minX + start, max(known.starts[block.startingColumn + 1] - known.gap - start, 1))
        return own
    }

    override func boundsRect(for block: NSTextTableBlock, contentRect: NSRect, in page: NSRect, textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        var whole = super.boundsRect(for: block, contentRect: contentRect, in: page, textContainer: textContainer, characterRange: characterRange)
        if block.startingColumn + 1 < asks.count { whole.size.width = contentRect.width + known.gap }
        return whole
    }
}

/// Something drawn behind whole paragraphs, as wide as the page.
class Block: NSTextBlock {
    init(padding: [NSRectEdge: CGFloat] = [:], top: CGFloat = 0, left: CGFloat = 0) {
        super.init()
        // Without a width of its own, only its first line would belong to it.
        setContentWidth(100, type: .percentageValueType)
        for (edge, width) in padding { setWidth(width, type: .absoluteValueType, for: .padding, edge: edge) }
        setWidth(top, type: .absoluteValueType, for: .margin, edge: .minY)
        setWidth(left, type: .absoluteValueType, for: .margin, edge: .minX)
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// AppKit counts the margin in; it is meant to stay empty.
    func inside(_ frame: NSRect) -> NSRect {
        let (top, left) = (width(for: .margin, edge: .minY), width(for: .margin, edge: .minX))
        return NSRect(x: frame.minX + left, y: frame.minY + top, width: frame.width - left, height: frame.height - top)
    }
}

/// The slab under a block of code.
final class Slab: Block {
    init(top: CGFloat, left: CGFloat) { super.init(padding: [.minX: 18, .maxX: 18, .minY: 14, .maxY: 14], top: top, left: left) }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        Ink.fill.setFill()
        let frame = inside(frame)
        NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
    }
}

/// The line beside words that are someone else's.
final class Bar: Block {
    init(top: CGFloat, left: CGFloat) { super.init(padding: [.minX: 16], top: top, left: left) }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        Ink.on.setFill()
        let frame = inside(frame)
        NSBezierPath(roundedRect: NSRect(x: frame.minX, y: frame.minY, width: 3, height: frame.height), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// A line across the page.
final class Hair: Block {
    init(top: CGFloat) { super.init(top: top) }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
        Ink.line.setFill()
        let frame = inside(frame)
        NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1).fill()
    }
}

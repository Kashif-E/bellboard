import AppKit
import CoreText

struct Palette: Equatable {
    let ink: CGColor, page: CGColor, selection: CGColor

    /// The conversation's own page and ink, so going over to Claude's screen changes nothing around it.
    static let light = Palette(ink: .hex(0x2B2C31), page: .hex(0xFAFAF8), selection: .hex(0x8AB4F8, 0.4))
    static let dark = Palette(ink: .hex(0xD8D9DD), page: .hex(0x1F2023), selection: .hex(0x5E8BD6, 0.42))
}

extension CGColor {
    static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255,
            alpha: alpha)
    }
}

/// Draws lines of a frame into a context whose origin is at the top left.
@MainActor final class Painter {
    let cell: CGSize
    private let baseline: CGFloat
    /// Plain, bold, italic and both.
    private let faces: [Face]
    private var shapes: [Shape.Key: Shape] = [:]

    /// The commonest letters, whose glyphs are looked up once.
    private struct Face {
        static let common: ClosedRange<UInt16> = 0x20...0x24F
        let font: CTFont
        let glyphs: [CGGlyph]

        init(_ font: CTFont) {
            self.font = font
            let letters = Array(Self.common)
            var glyphs = [CGGlyph](repeating: 0, count: letters.count)
            // False only says that some are missing: those stay 0.
            _ = CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count)
            self.glyphs = glyphs
        }

        func glyph(_ letter: Character) -> CGGlyph? {
            let units = letter.utf16
            guard units.count == 1, let unit = units.first, Self.common.contains(unit) else { return nil }
            let glyph = glyphs[Int(unit - Self.common.lowerBound)]
            return glyph == 0 ? nil : glyph
        }
    }

    /// Any other letter, which may come from another font.
    private struct Shape {
        struct Key: Hashable { let letter: Character, face: Int }
        let line: CTLine
        let width: CGFloat
    }

    /// The type size is chosen from the width of a letter, so every column falls on a whole point and text stays sharp.
    init(cell width: CGFloat) {
        let width = max(width.rounded(), 4)
        cell = CGSize(width: width, height: (width * 2.25).rounded())
        let font = { (size: CGFloat, bold: Bool, italic: Bool) -> CTFont in
            let plain = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
            guard italic else { return plain }
            return NSFont(descriptor: plain.fontDescriptor.withSymbolicTraits(bold ? [.bold, .italic] : .italic), size: size) ?? plain
        }
        let probe = Face(font(100, false, false))
        var advance = CGSize.zero
        if var glyph = probe.glyph("0") { CTFontGetAdvancesForGlyphs(probe.font, .horizontal, &glyph, &advance, 1) }
        let size = width / (advance.width > 0 ? advance.width / 100 : 0.6)
        faces = [(false, false), (true, false), (false, true), (true, true)].map { Face(font(size, $0, $1)) }
        let (up, down) = (CTFontGetAscent(faces[0].font), CTFontGetDescent(faces[0].font))
        baseline = ((cell.height - up - down) / 2 + up).rounded()
    }

    func area(line: Int, column: Int, cells: Int = 1) -> CGRect {
        CGRect(x: CGFloat(column) * cell.width, y: CGFloat(line) * cell.height, width: CGFloat(cells) * cell.width, height: cell.height)
    }

    /// - over: every letter in this colour and no paper, for the letter under a block cursor.
    func draw(_ row: [Frame.Run], line: Int, in context: CGContext, _ palette: Palette, over: CGColor? = nil) {
        if over == nil {
            for run in row {
                if let paper = run.paper { context.fill(area(line: line, column: run.at, cells: run.cells), .hex(paper)) }
                if run.style.contains(.selected) {
                    context.fill(area(line: line, column: run.at, cells: run.cells), palette.selection)
                }
            }
        }
        for (index, run) in row.enumerated() {
            let ink = over ?? run.ink.map { .hex($0) } ?? palette.ink
            // Room for a wide symbol to lean into: an empty cell, or none at all.
            let next = row.indices.contains(index + 1) ? row[index + 1] : nil
            let free = next.map { $0.at > run.at + run.cells || $0.text.first == " " } ?? true
            draw(run, line: line, ink: run.style.contains(.dim) ? ink.faded(0.62) : ink, free: free, in: context)
        }
    }

    private func draw(_ run: Frame.Run, line: Int, ink: CGColor, free: Bool, in context: CGContext) {
        let which = (run.style.contains(.bold) ? 1 : 0) + (run.style.contains(.italic) ? 2 : 0)
        let face = faces[which], y = CGFloat(line) * cell.height + baseline
        var glyphs: [CGGlyph] = [], places: [CGPoint] = []
        // By how solid they are.
        var boxes: [CGFloat: CGMutablePath] = [:]
        context.setFillColor(ink)
        context.saveGState()
        // Letters are drawn the right way up from a baseline of 0.
        context.translateBy(x: 0, y: y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        let letters = run.letters
        for (index, letter) in letters.enumerated() where letter.text != " " {
            let x = CGFloat(letter.column) * cell.width
            if let glyph = face.glyph(letter.text) {
                glyphs.append(glyph)
                places.append(CGPoint(x: x, y: 0))
            } else if let box = Box(letter.text) {
                let path = boxes[box.solid] ?? CGMutablePath()
                boxes[box.solid] = path
                box.add(to: path, in: area(line: line, column: letter.column))
            } else {
                let last = index + 1 == letters.count
                draw(letter, face: which, free: last ? free : letters[index + 1].text == " ", in: context)
            }
        }
        // Drawing a line of text leaves its end behind as the place to go on from.
        context.textPosition = .zero
        if !glyphs.isEmpty { CTFontDrawGlyphs(face.font, glyphs, places, glyphs.count, context) }
        context.restoreGState()
        for (solid, path) in boxes {
            context.setFillColor(ink.faded(solid))
            context.addPath(path)
            context.fillPath()
        }
        context.setFillColor(ink)
        if run.style.contains(.underline) {
            context.fill(CGRect(x: CGFloat(run.at) * cell.width, y: y + 2, width: CGFloat(run.cells) * cell.width, height: 1))
        }
        if run.style.contains(.strike) {
            let middle = (CTFontGetXHeight(face.font) / 2).rounded()
            context.fill(CGRect(x: CGFloat(run.at) * cell.width, y: y - middle, width: CGFloat(run.cells) * cell.width, height: 1))
        }
    }

    private func draw(_ letter: Frame.Run.Letter, face: Int, free: Bool, in context: CGContext) {
        let shape = shape(letter.text, face: face)
        guard shape.width > 0 else { return }
        let own = CGFloat(letter.cells) * cell.width
        // Symbols from other fonts are often wider than a cell: they lean into an empty one, or else shrink.
        let room = free ? own + cell.width : own
        let scale = min(room / shape.width, 1)
        let x = CGFloat(letter.column) * cell.width + max((own - shape.width * scale) / 2, 0)
        context.saveGState()
        context.translateBy(x: x, y: 0)
        context.scaleBy(x: scale, y: scale)
        context.textPosition = .zero
        CTLineDraw(shape.line, context)
        context.restoreGState()
    }

    private func shape(_ letter: Character, face: Int) -> Shape {
        let key = Shape.Key(letter: letter, face: face)
        if let shape = shapes[key] { return shape }
        let line = CTLineCreateWithAttributedString(Self.line(String(letter), faces[face].font))
        let shape = Shape(line: line, width: CTLineGetTypographicBounds(line, nil, nil, nil))
        if shapes.count > 4000 { shapes.removeAll() }
        shapes[key] = shape
        return shape
    }

    private static func line(_ text: String, _ font: CTFont) -> CFAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
    }

    /// Text still being composed, such as pinyin before its characters are chosen. Stays inside `width`.
    func draw(composing text: String, chosen: NSRange, line: Int, column: Int, width: CGFloat, in context: CGContext, _ palette: Palette) {
        let shaped = CTLineCreateWithAttributedString(Self.line(text, faces[0].font))
        let long = CTLineGetTypographicBounds(shaped, nil, nil, nil)
        var area = area(line: line, column: column)
        area.size.width = long
        area.origin.x = max(min(area.minX, width - long), 0)
        context.fill(area, palette.page)
        context.setFillColor(palette.ink)
        context.saveGState()
        context.translateBy(x: area.minX, y: area.minY + baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(shaped, context)
        context.restoreGState()
        context.fill(CGRect(x: area.minX, y: area.minY + baseline + 2, width: long, height: 1))
        if chosen.location != NSNotFound, chosen.length > 0 {
            let from = CTLineGetOffsetForStringIndex(shaped, chosen.location, nil)
            let to = CTLineGetOffsetForStringIndex(shaped, chosen.location + chosen.length, nil)
            context.fill(CGRect(x: area.minX + from, y: area.minY + baseline + 2, width: to - from, height: 2))
        }
    }
}

extension CGColor {
    func faded(_ by: CGFloat) -> CGColor { copy(alpha: alpha * by) ?? self }
}

extension CGContext {
    func fill(_ area: CGRect, _ color: CGColor) {
        setFillColor(color)
        fill(area)
    }
}

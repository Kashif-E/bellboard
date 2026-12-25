import AppKit
import SwiftUI

/// Changed lines, with their numbers. Any of it can be selected; numbers and signs are not copied with it.
struct DiffText: NSViewRepresentable {
    let lines: [Line]
    /// Room to scroll past the last line.
    var foot: CGFloat = 16
    static let line = line(0)

    /// How tall a line is, with this much added to its letters.
    static func line(_ larger: CGFloat) -> CGFloat { (43 * (13 + larger) / 13).rounded() / 2 }

    func makeNSView(context: Context) -> DiffView { DiffView(foot: foot) }
    func updateNSView(_ view: DiffView, context: Context) { view.show(lines, larger: context.environment.larger) }
}

final class DiffView: NSScrollView {
    private let sheet = Sheet()
    private let foot: CGFloat

    init(foot: CGFloat) {
        self.foot = foot
        super.init(frame: .zero)
        documentView = sheet
        (drawsBackground, hasVerticalScroller, hasHorizontalScroller, autohidesScrollers, scrollerStyle) = (false, true, true, true, .overlay)
        (horizontalScrollElasticity, automaticallyAdjustsContentInsets) = (.none, false)
        setAccessibilityLabel("Changed lines")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ lines: [Line], larger: CGFloat = 0) {
        guard lines != sheet.lines || larger != sheet.larger else { return }
        // In another size, the same line stays at the top.
        let top = lines == sheet.lines ? contentView.bounds.minY / sheet.tall : 0
        sheet.show(lines, larger)
        fit()
        contentView.scroll(to: NSPoint(x: 0, y: top * sheet.tall))
        reflectScrolledClipView(contentView)
    }

    override func layout() {
        super.layout()
        fit()
    }

    private func fit() {
        sheet.setFrameSize(NSSize(width: max(sheet.natural, contentSize.width), height: max(CGFloat(sheet.lines.count) * sheet.tall + foot, contentSize.height)))
    }

    private final class Sheet: NSTextView {
        private(set) var lines: [Line] = []
        private(set) var natural: CGFloat = 0, larger: CGFloat = 0
        private var code: NSFont { .mono(13 + larger) }
        /// Where the lines begin, past their numbers and signs.
        private var lead: CGFloat { (66 * (13 + larger) / 13).rounded() }
        var tall: CGFloat { DiffText.line(larger) }

        convenience init() {
            let storage = NSTextStorage(), layout = NSLayoutManager()
            let room = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            storage.addLayoutManager(layout)
            layout.addTextContainer(room)
            // Thousands of lines: only what is looked at is laid out.
            layout.allowsNonContiguousLayout = true
            room.lineFragmentPadding = 0
            self.init(frame: .zero, textContainer: room)
            (isEditable, isSelectable, isHorizontallyResizable, isVerticallyResizable) = (false, true, false, false)
            // It fills its own rows, behind the words.
            (drawsBackground, backgroundColor) = (true, .clear)
        }

        override var textContainerOrigin: NSPoint { NSPoint(x: lead, y: 0) }

        func show(_ lines: [Line], _ larger: CGFloat) {
            (self.lines, self.larger) = (lines, larger)
            let font = code, letter = font.maximumAdvancement.width, style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight, style.lineBreakMode) = (tall, tall, .byClipping)
            (style.tabStops, style.defaultTabInterval) = ([], letter * 4)
            let looks: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: Ink.ink, .paragraphStyle: style, .baselineOffset: (tall - font.ascender + font.descender) / 2,
            ]
            // Letters from beyond the alphabet can be wider than one letter of code, so those lines are measured.
            let widest = lines.reduce(0) { widest, line in
                max(widest, line.text.utf8.allSatisfy { $0 < 128 } ? CGFloat(line.text.columns) * letter : NSAttributedString(string: line.text, attributes: looks).size().width)
            }
            natural = lead + ceil(widest) + 20
            let text = lines.map { $0.mark == .gap ? "⋯" : $0.text.replacingOccurrences(of: "\n", with: "") }.joined(separator: "\n")
            textContainerInset = NSSize(width: lead, height: 0)
            textStorage?.setAttributedString(NSAttributedString(string: text, attributes: looks))
            needsDisplay = true
        }

        override func drawBackground(in rect: NSRect) {
            let tall = tall, scale = (13 + larger) / 13, first = max(0, Int(rect.minY / tall)), last = min(lines.count, Int(ceil(rect.maxY / tall)))
            guard first < last else { return }
            let font = code, lift = (tall - font.ascender + font.descender) / 2 - 1
            let right = NSMutableParagraphStyle()
            right.alignment = .right
            for at in first..<last {
                let line = lines[at], y = CGFloat(at) * tall
                let (fill, tone, sign): (NSColor?, NSColor, String) = switch line.mark {
                case .added: (Ink.goodFill, Ink.good, "+")
                case .removed: (Ink.badFill, Ink.bad, "−")
                case .same, .gap: (nil, Ink.soft, "")
                }
                if let fill {
                    fill.setFill()
                    NSRect(x: rect.minX, y: y, width: rect.width, height: tall).fill()
                }
                if line.mark == .same || line.mark == .added, line.number > 0 {
                    String(line.number).draw(in: NSRect(x: 0, y: y + lift, width: 36 * scale, height: tall), withAttributes: [.font: font, .foregroundColor: Ink.soft, .paragraphStyle: right])
                }
                sign.draw(at: NSPoint(x: 48 * scale, y: y + lift), withAttributes: [.font: font, .foregroundColor: tone])
            }
        }
    }
}

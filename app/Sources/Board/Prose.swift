import AppKit
import SwiftUI

/// Laid out words that can be selected and copied, whatever is in them.
struct Prose: View {
    let text: NSAttributedString
    /// No wider than its words.
    var hugs = false
    /// Where a link to a file starts from.
    var folder = ""

    var body: some View { Page(text: text, hugs: hugs, folder: folder).padding(.horizontal, -ProseView.edge) }

    private struct Page: NSViewRepresentable {
        let text: NSAttributedString, hugs: Bool, folder: String

        func makeNSView(context: Context) -> ProseView { ProseView() }

        func updateNSView(_ view: ProseView, context: Context) {
            (view.folder, view.hugs) = (folder, hugs)
            view.show(text)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ProseView, context: Context) -> CGSize? {
            let width = proposal.width.map { min(max($0, 1), 100_000) } ?? 100_000
            let size = nsView.size(width)
            return CGSize(width: hugs || width >= 100_000 ? size.width : width, height: size.height)
        }
    }

    /// Words with no markdown in them.
    static func plain(_ text: String, _ font: NSFont, line: CGFloat, color: NSColor = Ink.ink) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        (style.minimumLineHeight, style.maximumLineHeight, style.lineBreakStrategy) = (line, line, .pushOut)
        let whole = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style, .baselineOffset: max(0, (line - font.ascender + font.descender) / 2),
        ])
        if font.isFixedPitch { whole.hang(style, font) }
        return whole
    }
}

extension NSMutableAttributedString {
    /// Lines of code, each going on a little further in than it began, so that it reads as one line.
    func hang(_ style: NSParagraphStyle, _ font: NSFont) {
        let letter = font.maximumAdvancement.width, letters = string as NSString
        var known: [Int: NSParagraphStyle] = [:], at = 0
        while at < letters.length {
            let line = letters.paragraphRange(for: NSRange(location: at, length: 0))
            var end = at
            while end < NSMaxRange(line), [9, 32].contains(letters.character(at: end)) { end += 1 }
            // Far to the right there would be no room left to go on in.
            let deep = min(letters.substring(with: NSRange(location: at, length: end - at)).columns, 16) + 2
            let own = known[deep] ?? {
                let new = NSMutableParagraphStyle()
                new.setParagraphStyle(style)
                (new.headIndent, new.tabStops, new.defaultTabInterval) = (CGFloat(deep) * letter, [], letter * 4)
                known[deep] = new
                return new
            }()
            addAttribute(.paragraphStyle, value: own, range: line)
            at = NSMaxRange(line)
        }
    }
}

extension StringProtocol {
    /// How many letters of code it is wide. A tab goes on to the next fourth.
    var columns: Int { reduce(0) { $1 == "\t" ? ($0 / 4 + 1) * 4 : $0 + 1 } }
}

final class ProseView: NSTextView, NSTextViewDelegate {
    /// Kept free on both sides, for the shade behind code that starts or ends a line.
    static let edge: CGFloat = 3
    var folder = "", hugs = false
    private var sizes: [CGFloat: CGSize] = [:]
    private var measuring = false
    private var copyButton: NSButton?
    private var copied = ""

    convenience init() {
        let storage = NSTextStorage(), layout = Layouter(), room = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(room)
        layout.delegate = layout
        room.lineFragmentPadding = 0
        self.init(frame: .zero, textContainer: room)
        // Clear, but drawn: the slabs under code are part of the background.
        (isEditable, isSelectable, drawsBackground, backgroundColor, textContainerInset) = (false, true, true, .clear, .zero)
        (isVerticallyResizable, isHorizontallyResizable) = (false, false)
        linkTextAttributes = [.foregroundColor: Ink.link, .cursor: NSCursor.pointingHand]
        setAccessibilityRole(.staticText)
        delegate = self
    }

    func show(_ text: NSAttributedString) {
        guard let storage = textStorage, !storage.isEqual(to: text) else { return }
        // While a reply is being written only its end changes, so a selection further up stays.
        let old = storage.string as NSString, kept = old.commonPrefix(with: text.string, options: .literal).utf16.count
        let chosen = selectedRange()
        storage.setAttributedString(text)
        setSelectedRange(chosen.length > 0 && NSMaxRange(chosen) <= kept ? chosen : NSRange(location: 0, length: 0))
        sizes = [:]
        hideCopy()
        invalidateIntrinsicContentSize()
    }

    func size(_ width: CGFloat) -> CGSize {
        if let known = sizes[width] { return known }
        guard let layoutManager, let textContainer else { return .zero }
        measuring = true
        defer {
            measuring = false
            fit()
        }
        textContainer.size = NSSize(width: max(width - 2 * Self.edge, 1), height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        var used = layoutManager.usedRect(for: textContainer)
        // The padding under a block at the very end is not counted as used.
        if let storage = textStorage, storage.length > 0,
           let style = storage.attribute(.paragraphStyle, at: storage.length - 1, effectiveRange: nil) as? NSParagraphStyle, let block = style.textBlocks.first {
            let range = storage.range(of: block, at: storage.length - 1)
            used = used.union(layoutManager.boundsRect(for: block, glyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)))
        }
        var widest = used.maxX
        if hugs {
            // After the room shrinks without breaking a line anew, the used rectangle is as wide as the room.
            widest = 0
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { _, line, _, _, _ in widest = max(widest, line.maxX) }
        }
        let size = CGSize(width: ceil(widest) + 2 * Self.edge, height: ceil(used.maxY))
        sizes[width] = size
        return size
    }

    override var textContainerOrigin: NSPoint { NSPoint(x: Self.edge, y: 0) }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    /// Lines break where the view ends, whatever was measured last.
    private func fit() {
        let width = max(bounds.width - 2 * Self.edge, 1)
        guard !measuring, let textContainer, bounds.width > 0, textContainer.size.width != width else { return }
        textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude)
    }

    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: 0, length: 0))
        return super.resignFirstResponder()
    }

    /// Web pages open. A file is shown in the Finder and never run.
    func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return true }
        if let scheme = url.scheme?.lowercased(), scheme != "file" {
            if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
            return true
        }
        let path = url.path(percentEncoded: false)
        let file = path.hasPrefix("/") ? URL(filePath: path) : URL(filePath: folder).appending(path: path)
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        return true
    }

    // MARK: The shade behind letters of code

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let storage = textStorage else { return }
        Ink.fill.setFill()
        let seen = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: textContainer)
        storage.enumerateAttribute(.inlineCode, in: layoutManager.characterRange(forGlyphRange: seen, actualGlyphRange: nil)) { font, range, _ in
            if font != nil { shades(of: range).forEach { NSBezierPath(roundedRect: $0, xRadius: 4, yRadius: 4).fill() } }
        }
    }

    /// One for every line the code stands on, as wide as its letters there. A background colour would be as wide as the line.
    func shades(of range: NSRange) -> [NSRect] {
        guard let layoutManager, let storage = textStorage else { return [] }
        let whole = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), origin = textContainerOrigin
        var shades: [NSRect] = []
        layoutManager.enumerateLineFragments(forGlyphRange: whole) { line, used, _, glyphs, _ in
            var own = layoutManager.characterRange(forGlyphRange: NSIntersectionRange(glyphs, whole), actualGlyphRange: nil)
            while own.length > 0, storage.mutableString.character(at: NSMaxRange(own) - 1) == 32 { own.length -= 1 }
            guard own.length > 0, let font = storage.attribute(.font, at: own.location, effectiveRange: nil) as? NSFont else { return }
            let letters = layoutManager.glyphRange(forCharacterRange: own, actualCharacterRange: nil), next = NSMaxRange(letters)
            let start = layoutManager.location(forGlyphAt: letters.location), kern = storage.attribute(.kern, at: NSMaxRange(own) - 1, effectiveRange: nil) as? CGFloat ?? 0
            let from = line.minX + start.x, to = (next < NSMaxRange(glyphs) ? line.minX + layoutManager.location(forGlyphAt: next).x : used.maxX) - kern
            let tall = font.pointSize * 1.42, middle = line.minY + start.y - (font.ascender + font.descender) / 2
            shades.append(NSRect(x: from - Self.edge + origin.x, y: middle - tall / 2 + origin.y, width: to - from + 2 * Self.edge, height: tall))
        }
        return shades
    }

    // MARK: Copying a block of code

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["copy"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["copy": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        offerCopy(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hideCopy()
    }

    func offerCopy(at point: NSPoint) {
        guard let slab = slab(at: point) else { return hideCopy() }
        let button = copyButton ?? makeCopy()
        if copied != slab.code { sign(button, "square.on.square", "Copy") }
        copied = slab.code
        button.frame = NSRect(x: slab.frame.maxX - 36, y: slab.frame.minY + 6, width: 30, height: 30)
        button.isHidden = false
    }

    private func slab(at point: NSPoint) -> (code: String, frame: NSRect)? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: textContainer)
        let at = layoutManager.characterIndexForGlyph(at: glyph)
        guard at < storage.length, let code = storage.attribute(.code, at: at, effectiveRange: nil) as? String,
              let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle, let block = style.textBlocks.last as? Slab
        else { return nil }
        let range = layoutManager.glyphRange(forCharacterRange: storage.range(of: block, at: at), actualCharacterRange: nil)
        let frame = block.inside(layoutManager.boundsRect(for: block, glyphRange: range)).offsetBy(dx: origin.x, dy: origin.y)
        return frame.contains(point) ? (code, frame) : nil
    }

    private func makeCopy() -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(copyCode))
        (button.isBordered, button.imagePosition, button.contentTintColor) = (false, .imageOnly, Ink.soft)
        addSubview(button)
        copyButton = button
        return button
    }

    private func sign(_ button: NSButton, _ symbol: String, _ name: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        button.toolTip = name
        button.setAccessibilityLabel(name)
    }

    @objc private func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copied, forType: .string)
        copyButton.map { sign($0, "checkmark", "Copied") }
    }

    private func hideCopy() {
        copyButton?.isHidden = true
        copied = ""
    }
}

/// Breaks lines of code where no one can misread them.
private final class Layouter: NSLayoutManager, NSLayoutManagerDelegate {
    /// The first glyph past the last line laid out.
    private var next = 0

    override func processEditing(for storage: NSTextStorage, edited mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int, invalidatedRange: NSRange) {
        next = 0
        super.processEditing(for: storage, edited: mask, range: range, changeInLength: delta, invalidatedRange: invalidatedRange)
    }

    override func textContainerChangedGeometry(_ container: NSTextContainer) {
        next = 0
        super.textContainerChangedGeometry(container)
    }

    override func setLineFragmentRect(_ rect: NSRect, forGlyphRange glyphs: NSRange, usedRect: NSRect) {
        next = NSMaxRange(glyphs)
        super.setLineFragmentRect(rect, forGlyphRange: glyphs, usedRect: usedRect)
    }

    /// Code breaks at its spaces: "--" at the end of a line, or half a path, would read as something else. Only what is too
    /// long for a line of its own breaks inside. In a sentence a path may break at a slash too.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt index: Int) -> Bool {
        guard let storage = textStorage, index > 0, index < storage.length,
              (storage.attribute(.font, at: index - 1, effectiveRange: nil) as? NSFont)?.isFixedPitch == true else { return true }
        let letters = storage.mutableString, letter = { (at: Int) in letters.character(at: at) }
        if Self.spaces.contains(letter(index - 1)) { return true }
        if letter(index - 1) != Self.dash, storage.attribute(.inlineCode, at: index - 1, effectiveRange: nil) != nil { return true }
        let start = max(letters.paragraphRange(for: NSRange(location: index, length: 0)).location, next > 0 ? characterIndexForGlyph(at: next) : 0)
        var word = index
        while word > start, !Self.spaces.contains(letter(word - 1)) { word -= 1 }
        if (word..<index).allSatisfy({ letter($0) == Self.dash }) { return false }
        // Is there a space before it on this line to break at? AppKit never puts these signs first on a line.
        var first = start
        while first < word, Self.spaces.contains(letter(first)) { first += 1 }
        return !(first..<word).contains { letter($0) == 32 && !Self.never.contains(letter($0 + 1)) }
    }

    private static let spaces: Set<unichar> = [9, 10, 32, 0x2028], dash: unichar = 45, never = Set("!),./:;?]|}".utf16)
}

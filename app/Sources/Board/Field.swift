import AppKit
import SwiftUI

/// Where messages are written. It grows with its words, up to a point. Return sends, shift-return starts a new line,
/// and pasted files are handed over instead of being written out.
struct Field: NSViewRepresentable {
    let text: String
    let prompt: String
    /// Whose message box it is.
    var owner: SessionID?
    /// Goes up when the field should take the keyboard.
    var wantsKeys = 0
    /// Who should have the keyboard when it is in some message box.
    var keys: Keys = .alone
    /// The keyboard came here by itself, with a click or the tab key.
    var came: () -> Void = {}
    let write: (String) -> Void
    let enter: () -> Void
    var files: (([String]) -> Void)?

    /// This box, no box, another box, or there is only this one.
    enum Keys { case here, nowhere, elsewhere, alone }

    /// How tall it grows. Past that it scrolls.
    var most = Self.most

    static let line: CGFloat = 24, most: CGFloat = 190

    func makeNSView(context: Context) -> FieldView {
        // Someone asked just before this field came to be: then it still counts, but not behind another pane.
        FieldView(asked: keys == .elsewhere ? wantsKeys : max(wantsKeys - 1, 0))
    }

    func updateNSView(_ view: FieldView, context: Context) {
        view.area.write = write
        view.area.enter = enter
        view.area.files = files
        view.area.prompt = prompt
        view.area.owner = owner
        view.area.came = came
        if view.area.string != text, !view.area.hasMarkedText() { view.area.replace(with: text) }
        view.ask(wantsKeys)
        view.keys = keys
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FieldView, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? 200, 1), 10_000)
        return CGSize(width: width, height: min(max(nsView.area.tall(width), Self.line), most) + 20)
    }
}

final class FieldView: NSScrollView {
    let area = Area()
    private var asked: Int

    init(asked: Int) {
        self.asked = asked
        super.init(frame: .zero)
        documentView = area
        (drawsBackground, hasVerticalScroller, autohidesScrollers, scrollerStyle, borderType) = (false, true, true, .overlay, .noBorder)
        verticalScrollElasticity = .none
        // Its button hangs over the plus button beside the box.
        area.writingToolsBehavior = .none
    }

    required init?(coder: NSCoder) { nil }

    func ask(_ count: Int) {
        guard count != asked else { return }
        asked = count
        DispatchQueue.main.async { [weak self] in self?.takeKeys() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        area.needsDisplay = true
    }

    private func takeKeys() { window?.makeFirstResponder(area) }

    /// Follows the front pane, but leaves the search field and words being selected alone.
    var keys = Field.Keys.alone {
        didSet {
            guard keys != oldValue, keys == .here || keys == .nowhere else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.firstResponder === window || window.firstResponder is Area else { return }
                switch keys {
                case .here: takeKeys()
                // A question came while someone was writing here: then they go on writing.
                case .nowhere where window.firstResponder === area && area.isBusy: break
                case .nowhere: window.makeFirstResponder(nil)
                case .elsewhere, .alone: break
                }
            }
        }
    }

    override func layout() {
        super.layout()
        area.minSize = contentSize
        area.setFrameSize(NSSize(width: contentSize.width, height: max(contentSize.height, area.tall(contentSize.width) + 20)))
    }

    final class Area: NSTextView {
        var write: (String) -> Void = { _ in }
        var enter: () -> Void = {}
        var files: (([String]) -> Void)?
        var came: () -> Void = {}
        var owner: SessionID?
        /// Every text view of a window shares one otherwise, and undoing here would take back what was written elsewhere.
        private let own = UndoManager()
        private var typed: TimeInterval = 0
        var prompt = "" {
            didSet {
                guard prompt != oldValue else { return }
                needsDisplay = true
                setAccessibilityLabel(prompt)
                setAccessibilityPlaceholderValue(prompt)
            }
        }

        convenience init() {
            let storage = NSTextStorage(), layout = NSLayoutManager()
            let room = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(layout)
            layout.addTextContainer(room)
            room.lineFragmentPadding = 0
            self.init(frame: .zero, textContainer: room)
            (isRichText, allowsUndo, drawsBackground, isVerticallyResizable, textContainerInset) = (false, true, false, true, NSSize(width: 0, height: 10))
            (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticTextReplacementEnabled) = (false, false, true)
            (isContinuousSpellCheckingEnabled, usesFindBar) = (true, false)
            insertionPointColor = Ink.ink
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight) = (Field.line, Field.line)
            let font = NSFont.systemFont(ofSize: 15)
            self.font = font
            defaultParagraphStyle = style
            typingAttributes = [
                .font: font, .foregroundColor: Ink.ink, .paragraphStyle: style, .baselineOffset: (Field.line - font.ascender + font.descender) / 2,
            ]
        }

        override var undoManager: UndoManager? { own }

        // Found here by the menu, before the window looks for an undo manager of its own.
        @objc func undo(_ sender: Any?) { own.undo() }
        @objc func redo(_ sender: Any?) { own.redo() }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
            case #selector(undo(_:)): own.canUndo
            case #selector(redo(_:)): own.canRedo
            default: super.validateUserInterfaceItem(item)
            }
        }

        /// Words in it, or hands that typed a moment ago.
        var isBusy: Bool { !string.isEmpty || hasMarkedText() || ProcessInfo.processInfo.systemUptime - typed < 1 }

        func tall(_ width: CGFloat) -> CGFloat {
            guard let layoutManager, let textContainer else { return Field.line }
            if textContainer.size.width != width { textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
            layoutManager.ensureLayout(for: textContainer)
            return ceil(max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY))
        }

        func replace(with text: String) {
            // Someone else changed the words, so there is nothing here to undo.
            textStorage?.setAttributedString(NSAttributedString(string: text, attributes: typingAttributes))
            setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            own.removeAllActions()
            needsDisplay = true
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            came()
            return true
        }

        override func didChangeText() {
            super.didChangeText()
            typed = ProcessInfo.processInfo.systemUptime
            write(string)
            enclosingScrollView?.invalidateIntrinsicContentSize()
            needsDisplay = true
        }

        override func doCommand(by selector: Selector) {
            guard selector == #selector(insertNewline(_:)) else { return super.doCommand(by: selector) }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { insertNewlineIgnoringFieldEditor(nil) } else { enter() }
        }

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { files == nil ? [.string] : [.fileURL, .png, .tiff, .string] }

        override func paste(_ sender: Any?) {
            if take(.general) { return }
            pasteAsPlainText(sender)
        }

        override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
            take(info.draggingPasteboard) || super.performDragOperation(info)
        }

        func take(_ board: NSPasteboard) -> Bool {
            guard let files else { return false }
            if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                files(urls.map { $0.path(percentEncoded: false) })
                return true
            }
            // A picture that is not a file yet, such as a screenshot on the clipboard, becomes one.
            guard board.string(forType: .string) == nil, let picture = NSImage(pasteboard: board)?.tiffRepresentation,
                  let png = NSBitmapImageRep(data: picture)?.representation(using: .png, properties: [:])
            else { return false }
            let place = FileManager.default.temporaryDirectory.appending(path: "Pasted \(UUID().uuidString.prefix(8)).png")
            do {
                try png.write(to: place)
                files([place.path(percentEncoded: false)])
                return true
            } catch {
                log.error("keeping a pasted picture failed: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }

        override func draw(_ dirty: NSRect) {
            super.draw(dirty)
            guard string.isEmpty else { return }
            var look = typingAttributes
            look[.foregroundColor] = Ink.soft
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight, style.lineBreakMode) = (Field.line, Field.line, .byTruncatingTail)
            look[.paragraphStyle] = style
            (prompt as NSString).draw(with: NSRect(x: 0, y: 10, width: bounds.width, height: Field.line), options: [.usesLineFragmentOrigin], attributes: look)
        }
    }
}

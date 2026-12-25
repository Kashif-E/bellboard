import AppKit
import CoreText

/// The view that draws the screen and takes its keys and mouse.
final class Terminal: NSView {
    var act: (ScreenAct) -> Void = { _ in }

    private var painter: Painter
    private(set) var shown: Frame?
    private var size: (columns: Int, lines: Int)?
    /// Scrolled, but not by a whole line yet.
    private var scrolled: CGFloat = 0
    private var pressed = false
    private var under: (column: Int, line: Int)?
    private var link: (line: Int, columns: Range<Int>)?

    /// Text an input method is still putting together.
    private var composing = ""
    private var chosen = NSRange(location: 0, length: 0)
    /// What was typed last, which holding a key can still change into an accented letter.
    private var typed = ""

    init(cell: CGFloat) {
        cellWidth = cell
        painter = Painter(cell: cell)
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .topLeft
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Claude’s own screen")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: What it shows

    var cellWidth: CGFloat {
        didSet {
            guard cellWidth != oldValue else { return }
            painter = Painter(cell: cellWidth)
            needsDisplay = true
            fit()
        }
    }

    func show(_ frame: Frame?) {
        guard frame != shown else { return }
        let old = shown
        shown = frame
        guard let old, let frame, old.columns == frame.columns, old.rows.count == frame.rows.count else {
            needsDisplay = true
            return
        }
        // Only the lines that changed, and the ones the cursor left and came to.
        for line in frame.rows.indices where old.rows[line] != frame.rows[line] { redraw(line) }
        if old.cursor != frame.cursor || !composing.isEmpty {
            redraw(old.spot.line)
            redraw(frame.spot.line)
        }
        if link != nil { track() }
    }

    private func redraw(_ line: Int) {
        setNeedsDisplay(CGRect(x: 0, y: CGFloat(line) * painter.cell.height, width: bounds.width, height: painter.cell.height))
    }

    private func redrawSpot() { if let shown { redraw(shown.spot.line) } }

    private var palette: Palette {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirty: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        paint(dirty, in: context, solid: solid)
    }

    /// - solid: keys come here now, so the cursor is filled.
    func paint(_ dirty: CGRect, in context: CGContext, solid: Bool) {
        guard let shown, !shown.rows.isEmpty else { return }
        let height = painter.cell.height, palette = palette
        let first = max(Int(dirty.minY / height), 0), last = min(Int((dirty.maxY / height).rounded(.up)), shown.rows.count)
        guard first < last else { return }
        for line in first..<last { painter.draw(shown.rows[line], line: line, in: context, palette) }
        if let link {
            let area = painter.area(line: link.line, column: link.columns.lowerBound, cells: link.columns.count)
            context.fill(CGRect(x: area.minX, y: area.maxY - 2, width: area.width, height: 1), palette.ink)
        }
        if !composing.isEmpty {
            let spot = shown.spot
            painter.draw(
                composing: composing, chosen: chosen, line: spot.line, column: spot.column, width: bounds.width, in: context, palette)
        } else if let cursor = shown.cursor {
            draw(cursor, of: shown, solid: solid, in: context, palette)
        }
    }

    private func draw(_ cursor: Frame.Cursor, of frame: Frame, solid: Bool, in context: CGContext, _ palette: Palette) {
        guard frame.rows.indices.contains(cursor.line) else { return }
        let row = frame.rows[cursor.line], column = min(cursor.column, max(frame.columns - 1, 0))
        let letter = row.lazy.flatMap(\.letters).first { ($0.column..<$0.column + $0.cells).contains(column) }
        let area = painter.area(line: cursor.line, column: letter?.column ?? column, cells: letter?.cells ?? 1)
        guard solid else {
            context.setStrokeColor(palette.ink.faded(0.45))
            context.stroke(area.insetBy(dx: 0.5, dy: 0.5), width: 1)
            return
        }
        switch cursor.shape {
        case .beam: context.fill(CGRect(x: area.minX, y: area.minY, width: 2, height: area.height), palette.ink)
        case .underline: context.fill(CGRect(x: area.minX, y: area.maxY - 2, width: area.width, height: 2), palette.ink)
        case .block:
            context.fill(area, palette.ink)
            context.saveGState()
            context.clip(to: area)
            painter.draw(row, line: cursor.line, in: context, palette, over: palette.page)
            context.restoreGState()
        }
    }

    // MARK: Size

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    private func fit() {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        let now = (columns: max(Int(bounds.width / painter.cell.width), 20), lines: max(Int(bounds.height / painter.cell.height), 5))
        if let size, size == now { return }
        size = now
        // Told a moment later: this can run while the window is being laid out.
        Task { [weak self] in
            guard let self, let size = self.size, size == now else { return }
            act(.resize(columns: size.columns, lines: size.lines))
        }
    }

    // MARK: Keyboard focus

    /// Whether the window wants the keyboard here.
    var wantsKeys = false {
        didSet {
            guard wantsKeys != oldValue else { return }
            // Also a moment later, because the window may be in the middle of moving it.
            Task { [weak self] in self?.settleFocus() }
        }
    }

    /// Goes up when the keyboard should come back here.
    var asked = 0 {
        didSet { if asked != oldValue, wantsKeys { Task { [weak self] in self?.settleFocus() } } }
    }

    private func settleFocus() {
        guard let window else { return }
        if wantsKeys, window.firstResponder !== self { window.makeFirstResponder(self) }
        if !wantsKeys, window.firstResponder === self { window.makeFirstResponder(nil) }
    }

    private var solid: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    override func becomeFirstResponder() -> Bool {
        redrawSpot()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        inputContext?.discardMarkedText()
        compose("", NSRange(location: 0, length: 0))
        redrawSpot()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let names = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        for name in names { center.removeObserver(self, name: name, object: nil) }
        guard let window else { return }
        for name in names { center.addObserver(self, selector: #selector(keyChanged), name: name, object: window) }
        fit()
        if wantsKeys { Task { [weak self] in self?.settleFocus() } }
    }

    @objc private func keyChanged() { redrawSpot() }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        // Keys pressed while choosing an accent or a character belong to the input method.
        guard composing.isEmpty else { return interpretKeyEvents([event]) }
        let held = event.modifierFlags
        switch Press(event) {
        case .key(let name):
            typed = ""
            act(.key(
                name, shift: held.contains(.shift), control: held.contains(.control), option: held.contains(.option),
                command: held.contains(.command)))
        case .copy: copy(nil)
        case .paste: paste(nil)
        case .text: interpretKeyEvents([event])
        case .pass: super.keyDown(with: event)
        }
    }

    /// Without this the Mac beeps at keys the input method hands back.
    override func doCommand(by selector: Selector) {}

    @objc func copy(_ sender: Any?) { act(.copy) }

    @objc func paste(_ sender: Any?) { put(.general) }

    private func put(_ board: NSPasteboard) {
        typed = ""
        switch Pasted(board) {
        case .text(let text): act(.type(text, paste: true))
        case .picture: act(.key("v", shift: false, control: true, option: false, command: false))
        case nil: break
        }
    }

    // MARK: Mouse

    private func place(_ event: NSEvent) -> (column: Int, line: Int) {
        let point = convert(event.locationInWindow, from: nil)
        let across = Int(max(point.x, 0) / painter.cell.width), down = Int(max(point.y, 0) / painter.cell.height)
        return (min(across, (size?.columns ?? 1) - 1), min(down, (size?.lines ?? 1) - 1))
    }

    private func report(_ mouse: ScreenAct.Mouse, _ event: NSEvent) {
        let (column, line) = place(event), held = event.modifierFlags
        // Moves have no clicks, and AppKit will not be asked for them.
        let clicks = mouse == .move ? 0 : min(max(event.clickCount, 1), 3)
        act(.mouse(
            mouse, column: column, line: line, clicks: clicks, shift: held.contains(.shift), option: held.contains(.option),
            control: held.contains(.control)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.command) {
            if let link = link(at: place(event)) { act(.open(link.url)) }
            return
        }
        pressed = true
        under = place(event)
        report(.press, event)
    }

    override func mouseDragged(with event: NSEvent) {
        let place = place(event)
        guard pressed, under.map({ $0 != place }) ?? true else { return }
        under = place
        report(.drag, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        report(.release, event)
    }

    override func mouseMoved(with event: NSEvent) {
        let place = place(event)
        guard under.map({ $0 != place }) ?? true else { return }
        under = place
        track()
        report(.move, event)
    }

    override func mouseExited(with event: NSEvent) {
        under = nil
        track()
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        track(event.modifierFlags)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began { scrolled = 0 }
        scrolled += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / painter.cell.height : event.scrollingDeltaY
        let lines = scrolled.rounded(.towardZero)
        guard lines != 0 else { return }
        scrolled -= lines
        let (column, line) = place(event)
        act(.scroll(lines: Int(lines), column: column, line: line))
    }

    // MARK: Web addresses

    private func link(at place: (column: Int, line: Int)) -> (url: URL, columns: Range<Int>)? {
        guard let shown, shown.rows.indices.contains(place.line) else { return nil }
        return Written(shown.rows[place.line], columns: shown.columns).link(at: place.column)
    }

    /// With command held, the address under the pointer is underlined.
    private func track(_ held: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        var now: (line: Int, columns: Range<Int>)?
        if held.contains(.command), let under, let found = link(at: under) { now = (under.line, found.columns) }
        guard now?.line != link?.line || now?.columns != link?.columns else { return }
        for line in [link?.line, now?.line].compactMap(\.self) { redraw(line) }
        link = now
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
        if let link { addCursorRect(painter.area(line: link.line, column: link.columns.lowerBound, cells: link.columns.count), cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: Files dropped

    override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
        Pasted.paths(on: drag.draggingPasteboard) == nil ? [] : .copy
    }

    override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
        guard Pasted.paths(on: drag.draggingPasteboard) != nil else { return false }
        put(drag.draggingPasteboard)
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: VoiceOver

    override func accessibilityValue() -> Any? {
        shown.map { frame in
            frame.rows.map { row in
                let text = Written(row, columns: frame.columns).text
                return String(text.reversed().drop(while: \.isWhitespace).reversed())
            }.joined(separator: "\n")
        }
    }
}

extension Terminal: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(copy(_:)), let shown else { return true }
        // What is selected may be out of sight when scrolled back.
        return shown.back > 0 || shown.rows.contains { $0.contains { $0.style.contains(.selected) } }
    }
}

// MARK: Accents, dictation and input methods

extension Terminal: @MainActor NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String ?? (string as? NSAttributedString)?.string ?? "")
        let composed = !composing.isEmpty
        compose("", NSRange(location: 0, length: 0))
        guard !text.isEmpty else { return }
        // Holding a key and choosing an accent changes the letter already typed.
        if !composed, replacementRange.location != NSNotFound, replacementRange.length > 0,
           let range = Range(replacementRange, in: typed) {
            for _ in typed[range] { act(.key("backspace", shift: false, control: false, option: false, command: false)) }
        }
        typed = text
        act(.type(text, paste: false))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        compose(string as? String ?? (string as? NSAttributedString)?.string ?? "", selectedRange)
    }

    private func compose(_ text: String, _ range: NSRange) {
        guard composing != text || chosen != range else { return }
        (composing, chosen) = (text, range)
        redrawSpot()
    }

    func unmarkText() { compose("", NSRange(location: 0, length: 0)) }
    func hasMarkedText() -> Bool { !composing.isEmpty }

    func markedRange() -> NSRange {
        composing.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: composing.utf16.count)
    }

    func selectedRange() -> NSRange {
        composing.isEmpty ? NSRange(location: typed.utf16.count, length: 0) : chosen
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let text = composing.isEmpty ? typed : composing
        guard let found = Range(range, in: text), !found.isEmpty else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: String(text[found]))
    }

    /// Where the list of characters to choose from opens.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let spot = shown?.spot ?? (column: 0, line: 0)
        return window?.convertToScreen(convert(painter.area(line: spot.line, column: spot.column), to: nil)) ?? .zero
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}

extension Frame {
    /// Where typing appears. Claude often hides the real cursor and draws its own: one cell with its colours swapped.
    var spot: (column: Int, line: Int) {
        if let cursor { return (cursor.column, cursor.line) }
        for (line, row) in rows.enumerated().reversed() {
            if let run = row.last(where: { $0.cells == 1 && $0.paper != nil }) { return (run.at, line) }
        }
        let line = rows.lastIndex { !$0.isEmpty } ?? 0
        return (0, line)
    }
}

import AppKit
import SwiftUI

/// Listens at the window for the keys the views own and for clicks in panes, and puts the window's three buttons where
/// the sidebar has room for them.
struct Doorkeeper: NSViewRepresentable {
    let model: BoardModel

    func makeNSView(context: Context) -> Keeper { Keeper(model: model) }
    func updateNSView(_ view: Keeper, context: Context) { if model.ready { view.settle() } }
    static func dismantleNSView(_ view: Keeper, coordinator: ()) { view.stop() }

    final class Keeper: NSView {
        private let model: BoardModel
        private var monitor: Any?
        private var watching: [any NSObjectProtocol] = []
        /// When something was last typed. Keys that did something for the board are not typing.
        private var lastKey: TimeInterval = 0
        /// Typed at a small pane, until it has grown and there is somewhere to write.
        private var early: [NSEvent] = []
        /// The small pane that the last click brought to the front.
        private var brought: SessionID?
        /// Tests have no clipboard of their own.
        var paste: (FieldView.Area) -> Void = { $0.paste(nil) }
        /// The window has had the keyboard, and gave it to the session in front.
        private var opened = false, settled = false

        init(model: BoardModel) {
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.meet(event) == true } ? nil : event
            }
            let changes = [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification]
            watching = changes.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.placeButtons()
                        if name == NSWindow.didBecomeKeyNotification { self?.opened = true; self?.settle() }
                    }
                }
            }
            placeButtons()
        }

        override func layout() {
            super.layout()
            placeButtons()
        }

        func stop() {
            monitor.map(NSEvent.removeMonitor)
            watching.forEach(NotificationCenter.default.removeObserver)
            (monitor, watching) = (nil, [])
        }

        /// A window that opens gives the keyboard to its first field, which is the search. It belongs to the session in front.
        func settle() {
            guard opened, !settled, model.ready else { return }
            settled = true
            DispatchQueue.main.async { [weak self] in
                self?.window?.makeFirstResponder(nil)
                self?.model.takeKeys()
            }
        }

        // MARK: Keys and clicks

        /// True when the event was meant for the board and is used up.
        func meet(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            if event.type == .leftMouseDown {
                let at = convert(event.locationInWindow, from: nil)
                let point = CGPoint(x: at.x - model.stage.minX, y: bounds.height - at.y - model.stage.minY)
                if model.page == .sessions, !model.single, let pane = model.arrangement.measure(model.stage.size).panes.first(where: { $0.frame.contains(point) }) {
                    // The first click may have brought a message box up under the pointer, and the second is not for its buttons.
                    let again = event.clickCount == 2 && brought == pane.id && pane.frame.insetBy(dx: 5, dy: 5).contains(point)
                    brought = model.isGlance(pane.id) && model.front != pane.id && pane.frame.insetBy(dx: 5, dy: 5).contains(point) ? pane.id : nil
                    if again { model.enlarge(pane.id) } else { model.touch(pane.id) }
                    return again
                }
                return false
            }
            if !early.isEmpty, event.modifierFlags.isDisjoint(with: .command) || Self.isPaste(event) {
                early.append(event)
                return true
            }
            let area = window.firstResponder as? NSTextView
            if area?.hasMarkedText() == true { return false }
            let writes = area?.isEditable == true
            if let press = Self.press(event) {
                // Nothing written yet and a question or changes on show: these keys are for them, unless the hands were already typing.
                let resting = event.timestamp - lastKey > 1, empty = (area as? FieldView.Area)?.string.isEmpty ?? !writes
                let typing = switch press {
                case .digit, .bracketLeft, .bracketRight: !(resting && empty)
                case .backTab: area is FieldView.Area
                default: writes
                }
                if model.press(press, typing: typing) { return true }
            }
            if event.modifierFlags.isDisjoint(with: [.command, .control]) { lastKey = event.timestamp }
            return begin(event, writes, window)
        }

        /// Something typed or pasted while nothing has the keyboard goes to the message box, with no click first.
        private func begin(_ event: NSEvent, _ writes: Bool, _ window: NSWindow) -> Bool {
            let quiet = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            let pastes = Self.isPaste(event)
            guard quiet || pastes, !writes, !model.listening, let talk = model.frontTalk, !pastes || !talk.session.terminal,
                  let letter = event.characters?.unicodeScalars.first, Self.isWritten(letter),
                  !(window.firstResponder is NSText) || (window.firstResponder as? NSTextView)?.isEditable == false
            else { return false }
            if !talk.session.terminal, let box = Self.box(in: window.contentView, of: talk.id) {
                window.makeFirstResponder(box)
                // The menu does the pasting, now that there is somewhere to paste.
                if pastes { return false }
                box.interpretKeyEvents([event])
                return true
            }
            // While it asks, Claude's own screen does not take the keyboard.
            guard model.isGlance(talk.id), !talk.session.terminal || talk.ask == nil else { return false }
            early = [event]
            model.enlarge(talk.id)
            handOver(talk)
            return true
        }

        /// Gives what was typed at a small pane to its box, or to Claude's own screen, as soon as there is one.
        private func handOver(_ talk: Talk, tries: Int = 100) {
            let own = window?.firstResponder
            if !talk.session.terminal, let box = Self.box(in: window?.contentView, of: talk.id) {
                window?.makeFirstResponder(box)
                for event in early { if Self.isPaste(event) { paste(box) } else { box.interpretKeyEvents([event]) } }
            } else if talk.session.terminal, let own, own !== window, own is NSView, !(own is NSText) {
                early.forEach(own.keyDown)
            } else if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.handOver(talk, tries: tries - 1) }
                return
            } else {
                log.error("a small pane grew no message box to type in")
                if !talk.session.terminal { model.write(talk.draft + early.filter { !Self.isPaste($0) }.compactMap(\.characters).joined(), in: talk) }
            }
            early = []
        }

        private static func isPaste(_ event: NSEvent) -> Bool {
            event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command && event.charactersIgnoringModifiers == "v"
        }

        /// A letter, a number or a sign. Arrows and the like come as private characters.
        private static func isWritten(_ letter: Unicode.Scalar) -> Bool {
            switch letter.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .spaceSeparator, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }

        private static func box(in view: NSView?, of id: SessionID) -> FieldView.Area? {
            if let box = view as? FieldView.Area, box.owner == id { return box }
            for child in view?.subviews ?? [] { if let box = box(in: child, of: id) { return box } }
            return nil
        }

        static func press(_ event: NSEvent) -> Press? {
            let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch (event.keyCode, held) {
            case (53, []): return .escape
            case (36, []), (76, []): return .enter
            case (36, .command), (76, .command): return .commandEnter
            case (125, .command): return .commandDown
            case (126, []): return .up
            case (125, []): return .down
            case (116, []): return .pageUp
            case (121, []): return .pageDown
            case (48, .shift): return .backTab
            default: break
            }
            guard held.isEmpty, let key = event.charactersIgnoringModifiers else { return nil }
            if key == "[" { return .bracketLeft }
            if key == "]" { return .bracketRight }
            return Int(key).flatMap { (1...9).contains($0) ? .digit($0) : nil }
        }

        // MARK: The three buttons

        /// Their middle stands level with the header, 20 points in from the sidebar's edge.
        private func placeButtons() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
            guard let bar = buttons.first?.superview, let holder = bar.superview, let frame = holder.superview else { return }
            // The bar cuts off what lies below it, so it has to be tall enough.
            let tall: CGFloat = 64
            if holder.frame.height != tall { holder.frame = NSRect(x: 0, y: frame.bounds.height - tall, width: frame.bounds.width, height: tall) }
            for (at, button) in buttons.enumerated() {
                let origin = NSPoint(x: 25 + CGFloat(at) * 20, y: (bar.isFlipped ? 32 : bar.bounds.height - 32) - button.frame.height / 2)
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
            }
        }
    }
}

import AppKit
import SwiftUI
@testable import Board

/// Looks like the window in front, while it stays behind everything and never takes the keyboard.
final class FilmWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    /// Where the film's pointer is. The Mac's own rests somewhere, and nothing here may answer to it.
    var spot = NSPoint(x: 276, y: 6)
    override var mouseLocationOutsideOfEventStream: NSPoint { spot }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    @objc(_hasActiveAppearance) var filmActive: Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) var filmActiveToo: Bool { true }
    @objc(_hasKeyAppearance) var filmKey: Bool { true }
    @objc(_hasActiveControls) var filmControls: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@MainActor func filmWindow(_ model: BoardModel, _ size: CGSize) -> FilmWindow {
    // A Retina screen, so there are enough pixels to go close.
    let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor } ?? NSScreen.main!
    let spot = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: size.width, height: size.height)
    let window = FilmWindow(contentRect: spot, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    (window.titlebarAppearsTransparent, window.titleVisibility, window.isReleasedWhenClosed) = (true, .hidden, false)
    window.appearance = NSAppearance(named: .aqua)
    window.ignoresMouseEvents = true
    window.collectionBehavior = [.ignoresCycle, .transient]
    let host = NSHostingView(rootView: BoardView(model: model).environment(\.appearsActive, true))
    host.sizingOptions = []
    window.contentView = host
    // While a window is recorded, macOS puts a badge over its three buttons. They stand aside, and Cut draws them.
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
    window.setFrame(spot, display: true)
    window.orderBack(nil)
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    return window
}

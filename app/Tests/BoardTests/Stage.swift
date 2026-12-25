import AppKit
import SwiftUI
import Testing
@testable import Board

/// A window nobody sees: never ordered front, never key. Glass does not draw off-screen, so a plain stand-in does.
@MainActor
final class Stage {
    let window: NSWindow
    let model: BoardModel
    /// Whoever answers for the engine has to live as long.
    var rig: Rig?

    init(_ model: BoardModel, _ size: CGSize = CGSize(width: 1280, height: 820), dark: Bool = false) async {
        self.model = model
        NSApplication.shared.setActivationPolicy(.prohibited)
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        (window.titlebarAppearsTransparent, window.titleVisibility, window.isReleasedWhenClosed) = (true, .hidden, false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: BoardView(model: model).environment(\.plainGlass, true))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        await settle()
    }

    isolated deinit { window.contentView = nil; window.close() }

    func settle(_ seconds: Double = 0.4) async {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20)) // tautology-ok: AppKit lays out and draws a real window in its own time, and what is drawn is checked after
        }
    }

    /// Waits for something a busy Mac may take a while over. False when it never came.
    func until(_ holds: () -> Bool) async -> Bool {
        for _ in 0..<50 where !holds() { await settle(0.1) }
        return holds()
    }

    func find<V: NSView>(_ type: V.Type) -> [V] {
        func look(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(look) }
        return window.contentView.map(look) ?? []
    }

    /// Twice the size, as on a Retina screen.
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView?.superview)
        let size = view.bounds.size
        let picture = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// Kept only when BELLBOARD_PICTURES names a folder.
    func keep(_ name: String) throws {
        let picture = try picture()
        #expect(picture.colorCount() > 12, "\(name) came out blank")
        guard let folder = ProcessInfo.processInfo.environment["BELLBOARD_PICTURES"] else { return }
        let data = try #require(picture.representation(using: .png, properties: [:]))
        try data.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
}

extension NSBitmapImageRep {
    /// How many different colours a coarse look finds.
    func colorCount() -> Int {
        var seen: Set<String> = []
        for y in stride(from: 0, to: pixelsHigh, by: 16) { for x in stride(from: 0, to: pixelsWide, by: 16) { colorAt(x: x, y: y).map { _ = seen.insert($0.description) } } }
        return seen.count
    }
}

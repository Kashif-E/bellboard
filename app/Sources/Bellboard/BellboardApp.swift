import AppKit
import Board
import SwiftUI

@main
struct BellboardApp: App {
    @NSApplicationDelegateAdaptor private var host: Host

    var body: some Scene {
        Window("Bellboard", id: "board") {
            BoardView(model: host.model)
                .frame(minWidth: 720, minHeight: 480)
                .preferredColorScheme(host.scene?.isDark == true ? .dark : nil)
                .modifier(Doorway(host: host))
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 820)
        .commands { BoardMenus(model: host.model) }
    }
}

/// Lets the host open the window again after it was closed.
private struct Doorway: ViewModifier {
    let host: Host
    @Environment(\.openWindow) private var open

    func body(content: Content) -> some View {
        content.onAppear { host.openWindow = { [open] in open(id: "board") } }
    }
}

@MainActor
final class Host: NSObject, NSApplicationDelegate {
    let model: BoardModel
    /// Set when the window shows made-up sessions, with no engine.
    let scene: Sample.Scene?
    private let bridge: Bridge?
    private let bellhop = Bellhop()
    fileprivate var openWindow: () -> Void = {}

    override init() {
        let words = CommandLine.arguments
        if let at = words.firstIndex(of: "--sample") {
            let scene = words.dropFirst(at + 1).first.flatMap(Sample.Scene.init) ?? .main
            (self.scene, bridge, model) = (scene, nil, Sample.model(scene))
        } else {
            let bridge = Bridge()
            (scene, self.bridge, model) = (nil, bridge, BoardModel(send: bridge.send))
        }
        super.init()
        model.onNews = { [bellhop] in bellhop.ring($0) }
        bellhop.visit = { [model] in model.go(to: $0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let bridge else { return }
        guard bridge.start() else {
            log.error("starting the engine failed")
            model.hear(.trouble(id: nil, words: "Bellboard could not start its engine. Quit and open it again."))
            return
        }
        Task { [weak self] in
            for await event in bridge.events {
                self?.take(event)
            }
        }
    }

    private func take(_ event: Event) {
        if event == .busy { return makeWay() }
        model.hear(event)
        let badge = model.waiting > 0 ? String(model.waiting) : nil
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
    }

    /// Another copy has this board: it comes to the front, and this one ends.
    private func makeWay() {
        let mine = NSRunningApplication.current
        let other = NSWorkspace.shared.runningApplications.first {
            $0.processIdentifier != mine.processIdentifier && $0.bundleIdentifier != nil && $0.bundleIdentifier == mine.bundleIdentifier
        }
        if let other {
            NSApp.yieldActivation(to: other)
            if !other.activate(from: mine) { log.error("bringing the other copy to the front failed") }
        } else {
            log.error("the other copy of the app was not found")
            let alert = NSAlert()
            alert.messageText = "Bellboard is already open"
            alert.informativeText = "Another copy of it has your sessions. Go to that one, or quit it first."
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) { bellhop.clear() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let (title, words) = model.leaving else { return .terminateNow }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, words)
        // Return and Escape both keep everyone working.
        alert.addButton(withTitle: "Keep working")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
            return nil
        }
        defer { escape.map(NSEvent.removeMonitor) }
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateNow }
        // It may have been asked because the window was closed.
        openWindow()
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Answers still waiting for their Undo go out before the engine does.
        model.settle()
        bridge?.stop()
    }
}

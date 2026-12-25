import AppKit
import Observation

/// How an act moves, if it does.
enum Motion: Equatable {
    /// Plays for two seconds when it begins, then holds.
    case once
    /// A glance every few seconds, for as long as it lasts.
    case now
    case never

    init(_ act: Act, still: Bool) {
        self = switch act {
        case .wave, .cheer, .listen: .once
        case .work: still ? .never : .now
        case .rest, .sad, .sleep: .never
        }
    }

    static let beats = 6
    static let beat = Duration.milliseconds(340)
    static let glance = Duration.seconds(4)
}

/// Whether anyone can see this app now. A covered, minimised or hidden window has no one looking.
@MainActor @Observable
final class Sight {
    static let shared = Sight()
    var clear = false

    private init() {
        look()
        let changes = [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification]
        for change in changes {
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: change).map({ _ in }) { self?.look() }
            }
        }
    }

    private func look() {
        // The menu bar's own small window is always in sight, and has no title bar.
        let seen = NSApplication.shared.windows.contains { $0.styleMask.contains(.titled) && $0.occlusionState.contains(.visible) }
        if seen != clear { clear = seen }
    }
}

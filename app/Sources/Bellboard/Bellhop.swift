import AppKit
import Board
import UserNotifications

/// Tells the person when a session needs them and they are looking elsewhere.
@MainActor
final class Bellhop: NSObject, UNUserNotificationCenterDelegate {
    /// Someone clicked an alert.
    var visit: ((SessionID) -> Void)?
    /// Alerts need a real app bundle; a bare program from the command line has none and would crash asking.
    private let center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()

    override init() {
        super.init()
        center?.delegate = self
    }

    func ring(_ news: News) {
        guard let center, !NSApp.isActive else {
            if news.needsYou { chime() }
            return
        }
        let note = UNMutableNotificationContent()
        note.title = news.name
        note.body = news.words
        note.sound = news.needsYou ? .default : nil
        note.userInfo = ["session": news.id]
        note.interruptionLevel = news.needsYou ? .active : .passive
        // One for each session: the newest replaces the last.
        let request = UNNotificationRequest(identifier: news.id, content: note, trigger: nil)
        Task {
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
                try await center.add(request)
            } catch {
                log.error("showing an alert failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Alerts about sessions that no longer need anything only get in the way.
    func clear() {
        center?.removeAllDeliveredNotifications()
    }

    private func chime() {
        guard let sound = NSSound(named: "Glass") else { return }
        sound.volume = 0.35
        sound.play()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let id = response.notification.request.content.userInfo["session"] as? SessionID else { return }
        await MainActor.run {
            NSApp.activate()
            visit?(id)
        }
    }
}

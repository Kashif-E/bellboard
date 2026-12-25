import Foundation
import os

let log = Logger(subsystem: "app.bellboard.Bellboard", category: "board")

/// What time it is and how to wait, so tests can turn the clock by hand.
@MainActor
struct Clockwork {
    var now: () -> Date = { Date() }
    /// Does something later. The returned closure calls it off.
    var after: (Double, @escaping @MainActor () -> Void) -> () -> Void = { seconds, act in
        let task = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            act()
        }
        return { task.cancel() }
    }
}

extension Date {
    init(engine milliseconds: Double) { self.init(timeIntervalSince1970: milliseconds / 1000) }

    /// "9:58", "Yesterday", "Tuesday", "Last week", "3 Nov"
    func words(at now: Date, calendar: Calendar = .current, today clock: Bool = true) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: now)).day ?? 0
        return switch days {
        case ...0: clock ? formatted(date: .omitted, time: .shortened) : "Today"
        case 1: "Yesterday"
        case 2...6: formatted(.dateTime.weekday(.wide))
        case 7...13 where !clock: "Last week"
        default: formatted(.dateTime.day().month(.abbreviated))
        }
    }

    /// "2 min so far". Nothing for the first minute, which needs no counting.
    func soFar(at now: Date) -> String? {
        let minutes = Int(now.timeIntervalSince(self) / 60)
        guard timeIntervalSince1970 > 0, minutes > 0 else { return nil }
        return minutes < 60 ? "\(minutes) min so far" : "\(minutes / 60) h \(minutes % 60) min so far"
    }
}

/// "+8 −8", "+3", or nothing.
func tally(_ added: Int, _ removed: Int) -> String {
    [added > 0 ? "+\(added)" : "", removed > 0 ? "−\(removed)" : ""].filter { !$0.isEmpty }.joined(separator: " ")
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var fileName: String { (self as NSString).lastPathComponent }
    /// "~/Projects/tide-tables"
    var tilde: String { (self as NSString).abbreviatingWithTildeInPath }
}

extension Session {
    var folderName: String { folder.fileName }

    /// The few words under its name.
    var short: String {
        if state == .failed, !line.isEmpty { return line }
        if let ask { return line.isEmpty || state == .starting ? ask.short : line }
        if !line.isEmpty { return line }
        return switch state {
        case .asleep: "Asleep"
        case .starting: "Starting"
        case .working: "Working"
        case .asking: "Needs you"
        case .ready: "Ready"
        case .stopped: "Stopped"
        case .failed: "Something went wrong"
        }
    }
}

extension Ask {
    var short: String {
        switch self {
        case .permission, .trust: "Needs your OK"
        case .questions: "Has a question"
        case .plan: "Has a plan"
        }
    }

    /// What words in the message box do while it waits.
    var sending: String {
        switch self {
        case .permission, .trust: "Sending this says no"
        case .questions: "Sending this is your answer"
        case .plan: "Sending this asks for a change"
        }
    }

    /// What it wants, in one line.
    var title: String {
        switch self {
        case .permission(let p): p.title
        case .plan: "Go ahead with this plan?"
        case .questions(_, let questions): questions.first?.title ?? "Has a question"
        case .trust(_, let folder): "Let Claude work in \(folder.fileName)?"
        }
    }

    /// Under its title.
    var why: String? {
        switch self {
        case .permission(let p): p.why.flatMap { $0.isEmpty ? nil : $0 }
        case .trust: "It can read, change and run what is in this folder. Nothing starts before you say so."
        case .plan, .questions: nil
        }
    }

    /// Beside the buddy after a no.
    var refused: String {
        switch self {
        case .permission(let p) where !p.lines.isEmpty: "Not changed. What should it do instead?"
        case .permission: "Not run. What should it do instead?"
        case .plan: "Not started. What should be different?"
        case .questions: "Not answered"
        case .trust: "Claude does nothing in this folder"
        }
    }

    /// For an alert: enough to know whether to come over.
    var news: String {
        if case .permission(let p) = self { return [p.why ?? p.title, p.detail].filter { !$0.isEmpty }.joined(separator: "\n") }
        return title
    }
}

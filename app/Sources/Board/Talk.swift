import Buddies
import Foundation
import Observation
import Screen

/// Where someone is in a conversation.
enum Place: Equatable {
    /// At the latest, and staying there as more arrives.
    case end
    /// This item's top edge is `below` the top of the page.
    case item(Int, below: CGFloat)
}

/// Written, but not sent.
struct Unsent: Equatable {
    var words = ""
    var files: [String] = []

    var isEmpty: Bool { words.isEmpty && files.isEmpty }
}

/// One session and everything the window keeps about it. Watched field by field, so only what shows a change redraws.
@MainActor @Observable
final class Talk: Identifiable {
    let id: SessionID
    var session: Session
    private(set) var items: [Item] = []
    /// One for each item, new whenever the item is: heights and laid out text are kept by it.
    @ObservationIgnored private(set) var stamps: [Int] = []
    @ObservationIgnored private var stamp = 0
    /// The engine has said more than hello. Before that there is nothing on show, so nothing has been seen.
    @ObservationIgnored var arrived = false

    // Written but not sent. It stays here when another session is looked at.
    var draft = ""
    var files: [String] = []
    var unsent: Unsent {
        get { Unsent(words: draft, files: files) }
        set { (draft, files) = (newValue.words, newValue.files) }
    }
    /// Agents and other work that was told to stop and has not stopped yet.
    var stopping: Set<String> = []
    /// Goes up when the message box should take the keyboard.
    var wantsKeys = 0

    // Reading.
    /// The room above the first item.
    static let top: CGFloat = 104
    @ObservationIgnored var place = Place.end
    /// Goes up when the place was chosen for the reader, not by them.
    private(set) var placed = 0
    /// The first item that was new when the session was last opened.
    var mark: Int?
    /// Steps opened or closed by hand. The rest are closed, unless they failed.
    var steps: [String: Bool] = [:]
    /// Not at the latest.
    var away = false
    /// What was asked for the part being read, once its question is off the page.
    var above: String?
    /// Goes up to ask for the latest, or a page up or down.
    var latest = 0
    @ObservationIgnored var pages = 0
    var turnPage = 0

    // Answering.
    /// The question already answered here, until the engine says so too.
    var answered: String?
    /// Which of several questions, and what was picked for each.
    var question = 0
    var picked: [[String]] = []
    /// When a request came while something was being said to it, which was not meant as the answer.
    var caught: Date?
    /// The question that stands in a small pane with nothing of it cut off. Only then can it be answered there.
    var whole: String?
    /// Said no, and it has not been told what to do instead.
    var refused: String?

    /// It finished while nobody looked. It stays pleased until you leave again.
    var pleased = false
    /// Something the engine could not do for it.
    var trouble: String?
    /// Claude's own screen.
    var frame: Frame?

    init(_ session: Session) {
        (id, self.session) = (session.id, session)
        pleased = session.unread && session.state == .ready
    }

    /// What it waits for, unless that was answered a moment ago.
    var ask: Ask? { session.ask.flatMap { $0.id == answered ? nil : $0 } }
    var working: Bool { ask == nil && (session.state == .working || session.state == .starting) }

    func update(_ new: Session) {
        guard new != session else { return }
        arrived = true
        if new.ask?.id != session.ask?.id { (question, picked, answered) = (0, [], nil) }
        if new.state != session.state {
            trouble = nil
            if new.state != .stopped { refused = nil }
        }
        if new.unread, new.state == .ready { pleased = true }
        if new.state != .ready { pleased = false }
        if !new.terminal { frame = nil }
        session = new
    }

    func replace(from: Int, with new: [Item]) {
        arrived = true
        if from > items.count { log.error("items came with a gap before them") }
        let start = min(from, items.count)
        stamp += 1
        items.replaceSubrange(start..., with: new)
        stamps.replaceSubrange(start..., with: repeatElement(stamp, count: new.count))
        if let mark, mark >= items.count { self.mark = nil }
        if case .item(let at, _) = place, at >= items.count { place = .end }
    }

    /// Opens at the first thing not read yet, or where it was left.
    func open() {
        guard session.seen < items.count, session.seen > 0 || session.unread else { return mark = nil }
        mark = session.seen > 0 ? session.seen : nil
        place = .item(session.seen, below: session.seen == 0 ? Self.top : 96)
        placed += 1
    }

    /// Someone came back to the window. Nothing moves; only the line shows what is new.
    func markNew() {
        if session.seen > 0, session.seen < items.count { mark = session.seen }
    }

    func leave() { (mark, pleased) = (nil, false) }

    /// The words of a reply, laid out once and kept until they change.
    @ObservationIgnored private var laidOut: [Int: (stamp: Int, size: CGFloat, text: NSAttributedString)] = [:]

    func laid(_ index: Int, size: CGFloat) -> NSAttributedString {
        guard items.indices.contains(index), case .say(let text, let live) = items[index] else { return NSAttributedString() }
        if let known = laidOut[index], known.stamp == stamps[index], known.size == size { return known.text }
        let new = Markdown.lay(text, size: size, live: live)
        laidOut[index] = (stamps[index], size, new)
        return new
    }

    /// Which steps of an item are open.
    func open(_ index: Int) -> Set<String> {
        guard case .steps(let steps) = items[index] else { return [] }
        return Set(steps.filter(isOpen).map(\.id))
    }

    func isOpen(_ step: Step) -> Bool { !step.lines.isEmpty && (steps[step.id] ?? step.failed) }

    // MARK: Several questions in one request

    var questions: [Question] {
        if case .questions(_, let all) = ask { all } else { [] }
    }

    var current: Question? { questions.indices.contains(question) ? questions[question] : nil }
    func isPicked(_ label: String) -> Bool { picked.indices.contains(question) && picked[question].contains(label) }

    /// Picks an answer, or takes it back where several may be picked. The whole reply, once the last question has one.
    func pick(_ label: String) -> Reply? {
        guard let current else { return nil }
        room()
        guard current.several else {
            picked[question] = [label]
            return next()
        }
        if let at = picked[question].firstIndex(of: label) { picked[question].remove(at: at) } else { picked[question].append(label) }
        return nil
    }

    /// Taken back, the one answer that sent it no longer stands. Where several may be picked, "Done" did, and they stay.
    func unpick() {
        if let current, !current.several, picked.indices.contains(question) { picked[question] = [] }
    }

    /// On to the next question. The whole reply after the last.
    func next() -> Reply? {
        guard current != nil else { return nil }
        room()
        guard question + 1 == questions.count else { question += 1; return nil }
        // In the order they were offered, whatever order they were picked in.
        return .choose(answers: zip(questions, picked).map { asked, labels in
            let offered = asked.options.map(\.label)
            return offered.filter(labels.contains) + labels.filter { !offered.contains($0) }
        })
    }

    private func room() {
        while picked.count <= question { picked.append([]) }
    }

    // MARK: How it looks

    /// What its buddy is doing.
    func act(listening: Bool = false) -> Act {
        if listening { return .listen }
        if session.state == .failed { return .sad }
        if ask != nil { return .wave }
        return switch session.state {
        case .working, .starting: .work
        case .asleep: .sleep
        // Not while its helpers are still at it.
        case .ready where pleased && session.going.isEmpty: .cheer
        default: .rest
        }
    }

    /// What the message box says while it is empty.
    var prompt: String {
        switch ask {
        case .questions: "Or say something else"
        case .plan: "Or say what to change"
        case .permission, .trust: "Or say no, and what to do instead"
        default: refused != nil ? "Tell it what to do instead" : "Message \(session.name)"
        }
    }

    /// The words beside its buddy.
    func status(at now: Date) -> String {
        if let trouble { return trouble }
        if let ask { return draft.trimmed.isEmpty && files.isEmpty ? session.state == .failed ? session.short : "Waiting for you" : ask.sending }
        if let refused { return refused }
        return switch session.state {
        case .asleep: "Asleep. Write to wake it"
        case .starting: "Starting"
        case .working: [session.short, Date(engine: session.since).soFar(at: now)].compactMap(\.self).joined(separator: ", ")
        case .ready: "Ready when you are"
        case .asking: "Carrying on with your answer"
        case .stopped, .failed: session.short
        }
    }

    /// The start of the last thing Claude said, without its markdown.
    var gist: String {
        if !session.gist.isEmpty { return session.gist }
        guard let last = items.lastIndex(where: { if case .say = $0 { true } else { false } }) else { return "" }
        return laid(last, size: 15).string.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    var isBad: Bool { trouble != nil || (session.state == .failed && refused == nil) }
}

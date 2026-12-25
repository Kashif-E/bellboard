import AppKit
import Observation
import SwiftUI

/// Something worth telling a person who is looking elsewhere.
public struct News: Equatable, Sendable {
    public var id: SessionID
    public var name: String
    public var words: String
    /// It waits for an answer. Otherwise it finished, or something went wrong.
    public var needsYou: Bool
}

/// What the window knows. Events come in through `hear`, commands go out through `send`, and the views do everything
/// through it.
@MainActor @Observable
public final class BoardModel {
    enum Page: Equatable { case sessions, catchUp, start, resume }

    /// An answer given on the catch-up page. It waits a moment before it goes, so it can be taken back.
    struct Held {
        let ask: Ask
        let reply: Reply
        /// "Allowed once"
        let words: String
        /// Nil once it has been sent.
        var callOff: (() -> Void)?
    }

    /// The changes being read, and which file.
    struct Review: Equatable {
        let id: SessionID
        var files: [Change]?
        var at = 0
        /// The file that was asked for, until the files are here.
        var wanted: String?
    }

    /// A few words at the foot of the page, and perhaps a way back.
    struct Slip {
        let words: String
        var undo: (() -> Void)?
    }

    /// What the engine keeps for the window until next time.
    struct Kept: Codable, Equatable {
        var panes = Panes()
        var front: SessionID?
        var step = 0
        var details = false
        /// Messages not sent yet, and their files. Missing from older notes.
        var drafts: [SessionID: String]?
        var files: [SessionID: [String]]?
        /// What the new session page says.
        var task: String?
    }

    /// Asked before something that would end work going on in the background.
    struct Doubt {
        let title: String
        let words: String
        /// What goes ahead, on its button.
        let yes: String
        let act: () -> Void
    }

    static let undoTime = 6.0
    /// The room the sidebar takes: with its words, and as a strip of buddies.
    static let sidebar: (wide: CGFloat, strip: CGFloat) = (280, 94)
    /// The plan and changes, and the least a conversation needs beside them.
    static let aside: CGFloat = 288, besideAside: CGFloat = 400

    // MARK: State

    private(set) var talks: [SessionID: Talk] = [:]
    /// Sidebar order.
    private(set) var order: [SessionID] = []
    /// The engine has said hello.
    private(set) var ready = false
    private(set) var page = Page.sessions
    private(set) var panes = Panes()
    private(set) var front: SessionID?
    private(set) var enlarged = false
    /// Who was laid out at once, and the arrangement from before the first time.
    private struct Laid {
        enum Who { case running, all }
        var who: Who
        var panes: Panes
        let front: SessionID?
        /// Everyone as they were laid out. Something else is on show once someone has moved it by hand.
        var made: Panes?
    }
    private var laid: Laid?
    /// On show in panes that can be read in. The others are only glanced at.
    private(set) var reading: Set<SessionID> = []
    private var keepSoon: (() -> Void)?
    var details = false { didSet { keep() } }
    private(set) var review: Review?
    private(set) var held: [SessionID: Held] = [:]
    private(set) var doubt: Doubt?
    private(set) var slip: Slip?
    private var callOffSlip: (() -> Void)?
    /// Added to the reading size.
    private(set) var step = 0
    var query = ""
    /// The search field has the keyboard, and a count that goes up when it should.
    var finding = false {
        // The strip has no search field to say why someone is missing.
        didSet { if !finding, !wide { query = "" } }
    }
    private(set) var wantsFind = 0

    /// The new session page.
    let start = Start()
    /// The page with every earlier conversation, and whether it was opened from the new session page.
    let resume = Resume()
    private var resumesFromStart = false
    /// The latest conversation was asked for, and goes on as soon as it is known which one that is.
    private var continuing: Continuing?
    private enum Continuing { case anywhere, folder(Start.Chosen) }
    /// Where the next new session goes, when it was asked for beside another.
    private var beside: (side: Panes.Side, of: SessionID)?
    /// Sessions this window opened that the engine has not shown yet, with the task they were given.
    private var coming: [SessionID: String] = [:]
    /// Those of them that have not been refused either.
    private var opening: Set<SessionID> = []
    /// Taken off the board, latest last.
    private(set) var closed: [Session] = []
    /// Written to sessions that have been closed since, for when they are opened again.
    private var leftover: [SessionID: Unsent] = [:]
    /// Off the board here, not closed yet: Undo is still on offer.
    private struct Closing { let callOff: () -> Void, undo: () -> Void }
    private var closing: [SessionID: Closing] = [:]

    private(set) var voice: Voice?
    /// Whoever is talked to once the last words of the one before are written down.
    private var nextVoice: SessionID?
    let listener: any Listener
    @ObservationIgnored private var hearing: Task<Void, Never>?

    /// A session on its way from one place to another.
    var drag: Drag?
    /// Escape called the drag off, but the button is still down.
    @ObservationIgnored var calledOff = false
    @ObservationIgnored var rowFrames: [SessionID: CGRect] = [:]

    // Set by the views.
    var width: CGFloat = 1280 { didSet { if oldValue != width { refit(); look() } } }
    var stage = CGRect.zero { didSet { if oldValue.size != stage.size { refit(); look() } } }
    @ObservationIgnored private var isDark = false
    @ObservationIgnored private var lastKept = Kept()
    @ObservationIgnored private var told: [SessionID: Int] = [:]

    @ObservationIgnored let send: (Command) -> Void
    @ObservationIgnored let clock: Clockwork
    /// A session began to wait, or finished or failed while nobody looked.
    @ObservationIgnored public var onNews: ((News) -> Void)?

    public convenience init(send: @escaping (Command) -> Void) {
        self.init(send: send, clock: Clockwork(), listener: Ear())
        // Answers and closings still waiting for their Undo go before the app does.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    init(send: @escaping (Command) -> Void, clock: Clockwork, listener: any Listener) {
        (self.send, self.clock, self.listener) = (send, clock, listener)
    }

    // MARK: Asked by the views and the app

    /// Sessions asking, for the Dock.
    public var waiting: Int { waiters.count }
    var waiters: [SessionID] { order.filter { talks[$0]?.ask != nil } }
    /// Waiting, and not in front of you.
    var elsewhere: [SessionID] { let shown = visible; return waiters.filter { !shown.contains($0) } }

    var frontTalk: Talk? { page == .sessions ? front.flatMap { talks[$0] } : nil }
    /// Below this there is room for one session and little else.
    var roomy: Bool { width >= 860 }
    /// The panes that can be seen now.
    var arrangement: Panes { !roomy || enlarged ? Panes(front.map(Panes.Node.pane)) : panes }
    var visible: [SessionID] { page == .sessions ? arrangement.ids : [] }
    var single: Bool { arrangement.ids.count < 2 }
    var isReviewing: Bool { page == .sessions && review != nil && review?.id == front && single }
    /// The sidebar is a strip of buddies when something else needs the room.
    var wide: Bool { (roomy && !isReviewing && !(wantsDetails && width - Self.sidebar.wide < Self.aside + Self.besideAside)) || finding }
    private var wantsDetails: Bool { details && single && !isReviewing && frontTalk != nil }
    var showsDetails: Bool { wantsDetails && stage.width >= Self.aside + Self.besideAside }
    /// The session in front is being talked to, so Return and Escape are about that.
    var listening: Bool { voice != nil && voice?.id == frontTalk?.id && frontTalk?.session.terminal == false && front.map(isGlance) == false }

    var searching: Bool { wide && !query.trimmed.isEmpty }
    var found: [Talk] {
        let words = searching ? query.trimmed.lowercased() : ""
        return order.compactMap { talks[$0] }.filter {
            words.isEmpty || [$0.session.name, $0.session.short, $0.session.title ?? ""].contains { $0.lowercased().contains(words) }
        }
    }

    public func shows(_ id: SessionID) -> Bool { visible.contains(id) }
    /// On show, but in a pane too small to read in.
    func isGlance(_ id: SessionID) -> Bool { !reading.contains(id) && shows(id) }
    /// Everyone is laid out at once now.
    var showsAll: Bool { isLaid(.all) }

    /// The window is in front of someone.
    var looking = true {
        didSet {
            guard looking != oldValue else { return }
            if looking { for id in reading { talks[id]?.markNew() } }
            look()
        }
    }

    // MARK: From the engine

    public func hear(_ event: Event) {
        switch event {
        case .hello(let sessions, let closed, let ui): greet(sessions, closed, ui)
        case .session(let session): take(session)
        case .closed(let id): forget(id)
        case .items(let id, let from, let items):
            guard let talk = talks[id] else { return log.error("items came for a session that is not here") }
            let first = talk.items.isEmpty
            talk.replace(from: from, with: items)
            if first, reading.contains(id) { talk.open() }
            look()
        case .folders(let folders, let fresh):
            // What is lit up under someone's eyes stays lit when the list grows above it.
            if page == .resume { resume.stay(in: resumable) }
            start.take(folders)
            resume.take(folders)
            if fresh { continueLatest() }
        case .changes(let id, let files): take(files, of: id)
        case .screen(let id, let frame): talks[id]?.frame = frame
        case .copied(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .back(let id, let text, let files): giveBack(text, files, to: id)
        // The app sees to it: the other copy comes to the front, and this one ends.
        case .busy: break
        case .trouble(let id, let words):
            if let id { opening.remove(id) } else { opening = [] }
            // It may have been why something could not be stopped, so that can be tried again.
            if let id { talks[id]?.stopping = [] }
            if let id, let talk = talks[id], shows(id) { talk.trouble = words } else {
                tell(id.flatMap { talks[$0]?.session.name }.map { "\($0): \(words)" } ?? words, for: nil)
            }
        }
    }

    private func greet(_ sessions: [Session], _ closed: [Session], _ ui: JSON) {
        for session in sessions { talks[session.id] = Talk(session) }
        order = sessions.map(\.id)
        var kept = Kept()
        if ui != .null {
            do { kept = try ui.read(Kept.self) } catch {
                log.error("reading the window's own notes failed: \(String(describing: error), privacy: .public)")
            }
        }
        lastKept = kept
        (step, panes) = (kept.step, kept.panes.keeping { talks[$0] != nil })
        details = kept.details
        self.closed = closed.reversed().filter { talks[$0.id] == nil }
        for id in Set((kept.drafts ?? [:]).keys).union((kept.files ?? [:]).keys) {
            let unsent = Unsent(words: kept.drafts?[id] ?? "", files: kept.files?[id] ?? [])
            if let talk = talks[id] { talk.unsent = unsent } else if closed.contains(where: { $0.id == id }) { leftover[id] = unsent }
        }
        start.task = kept.task ?? ""
        if panes.root == nil { panes = Panes(order.first.map(Panes.Node.pane)) }
        front = kept.front.flatMap { panes.contains($0) ? $0 : nil } ?? panes.ids.first
        ready = true
        if order.isEmpty { startNew() }
        look()
    }

    private func take(_ session: Session) {
        opening.remove(session.id)
        guard let talk = talks[session.id] else {
            let talk = Talk(session)
            if let unsent = leftover.removeValue(forKey: session.id) { talk.unsent = unsent }
            (talk.arrived, talks[session.id]) = (true, talk)
            order.insert(session.id, at: 0)
            closed.removeAll { $0.id == session.id }
            join(session.id)
            if let task = coming.removeValue(forKey: session.id) {
                if start.task.trimmed == task { start.task = "" }
                go(to: session.id)
            }
            look()
            if session.ask != nil { report(session) }
            return
        }
        let old = talk.session
        talk.update(session)
        if !talk.stopping.isEmpty { talk.stopping.formIntersection(session.going.map(\.id)) }
        if session.ask?.id != old.ask?.id {
            let speaking = !talk.draft.trimmed.isEmpty || !talk.files.isEmpty || voice?.id == session.id
            talk.caught = session.ask != nil && speaking ? clock.now() : nil
        }
        if session.unread, !old.unread { told[session.id] = nil }
        // It no longer waits for what was answered on the catch-up page, so there is nothing left to send.
        if let one = held[session.id], one.callOff != nil, session.ask?.id != one.ask.id {
            one.callOff?()
            held[session.id] = nil
        }
        // An answered card stays to say what became of it. A new question takes its place.
        if let one = held[session.id], let ask = session.ask, ask.id != one.ask.id { held[session.id] = nil }
        if closing[session.id] == nil {
            let asks = session.ask != nil && session.ask?.id != old.ask?.id
            let ended = session.unread && !old.unread && !(looking && reading.contains(session.id))
            if asks || ended { report(session) }
        }
        look()
    }

    private func report(_ session: Session) {
        let words = session.ask?.news ?? (session.state == .failed || session.gist.isEmpty ? session.short : session.gist)
        onNews?(News(id: session.id, name: session.name, words: words, needsYou: session.ask != nil))
    }

    private func forget(_ id: SessionID) {
        closing.removeValue(forKey: id)?.callOff()
        held.removeValue(forKey: id)?.callOff?()
        if order.contains(id) { takeAway(id) }
        if let unsent = talks[id]?.unsent, !unsent.isEmpty { leftover[id] = unsent }
        talks[id] = nil
        rowFrames[id] = nil
        told[id] = nil
        // It is one of the earlier ones now.
        if page == .resume { send(.folders) }
    }

    /// What never reached Claude is back where it was written, in front of what is there now.
    private func giveBack(_ words: String, _ files: [String], to id: SessionID) {
        let now = talks[id]?.unsent ?? leftover[id] ?? Unsent()
        let all = Unsent(
            words: [words, now.words].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n"), files: files + now.files.filter { !files.contains($0) })
        if let talk = talks[id] { talk.unsent = all } else { leftover[id] = all }
        keep()
    }

    private func take(_ files: [Change], of id: SessionID) {
        guard var review, review.id == id else { return }
        // Keep the place by name: a file may have come before it since.
        let wanted = review.wanted ?? review.files.flatMap { $0.indices.contains(review.at) ? $0[review.at].path : nil }
        review.at = files.firstIndex { $0.path == wanted } ?? min(review.at, max(files.count - 1, 0))
        (review.files, review.wanted) = (files, nil)
        self.review = review
    }

    /// Settles what is in front of someone: opens what came into view, and tells the engine what was seen.
    private func look() {
        let was = reading
        reading = readable
        hush()
        for id in was.subtracting(reading) { talks[id]?.leave() }
        for id in reading.subtracting(was) { talks[id]?.open() }
        guard looking else { return }
        for id in reading {
            guard let talk = talks[id] else { continue }
            let count = talk.items.count
            guard talk.arrived, talk.session.unread || (talk.session.seen < count && !talk.working), told[id] != count else { continue }
            told[id] = count
            send(.seen(id: id))
        }
    }

    private var readable: Set<SessionID> {
        guard page == .sessions, !single, stage.height > 0 else { return Set(visible) }
        return Set(arrangement.measure(room).panes.filter { !Panes.isSmall($0.frame.size) }.map(\.id))
    }

    // MARK: Going places

    public func go(to id: SessionID) {
        guard talks[id] != nil, order.contains(id) else { return }
        leavePage()
        if !panes.contains(id) { join(id) }
        if laid?.who != .all, let beside, panes.contains(beside.of), beside.of != id {
            panes.place(id, beside.side, of: beside.of)
            enlarged = false
        } else if !panes.contains(id) {
            let untouched = laid?.made == panes
            if let front, panes.contains(front) { panes.swap(front, for: id) } else { panes = Panes(.pane(id)) }
            if untouched { laid?.made = panes }
        }
        (beside, review) = (nil, nil)
        page = .sessions
        touch(id)
        takeKeys()
        look()
        keep()
    }

    /// The keyboard goes to whoever is in front. A question is answered with one key, so there the message box leaves it alone.
    func takeKeys() {
        if page == .start { start.wantsTask += 1 } else if page == .resume { resume.wantsKeys += 1 } else if frontTalk?.questions.isEmpty == true { frontTalk?.wantsKeys += 1 }
    }

    /// Someone clicked in this pane.
    func touch(_ id: SessionID) {
        guard front != id, panes.contains(id) else { return }
        front = id
        if review?.id != id { review = nil }
        hush()
        keep()
    }

    private func leavePage() {
        continuing = nil
        flushAnswers()
        held = [:]
        (finding, query) = (false, "")
    }

    func startNew(beside: (side: Panes.Side, of: SessionID)? = nil) {
        leavePage()
        self.beside = beside
        page = .start
        opening = []
        start.begin()
        send(.folders)
        look()
    }

    func leaveStart() {
        guard page == .start, !order.isEmpty else { return }
        beside = nil
        page = .sessions
        look()
    }

    // MARK: Earlier conversations

    func openResume(_ words: String = "") {
        (finding, query) = (false, "")
        guard page != .resume else {
            if !words.isEmpty { resume.query = words }
            resume.wantsKeys += 1
            return
        }
        resumesFromStart = page == .start
        if !resumesFromStart { beside = nil }
        leavePage()
        page = .resume
        resume.begin(words)
        send(.folders)
        look()
    }

    func leaveResume() {
        guard page == .resume else { return }
        if resumesFromStart || order.isEmpty {
            page = .start
            start.wantsTask += 1
        } else {
            page = .sessions
            takeKeys()
        }
        look()
    }

    /// The latest that is not on the board. On the new session page, the latest in the folder chosen there.
    private func askForLatest() {
        guard continuing == nil, opening.isEmpty else { return }
        if page == .start, start.typing, start.chosen == nil { return start.typePath() }
        continuing = if page == .start, let chosen = start.chosen { .folder(chosen) } else { .anywhere }
        // What is known may be old: the conversation may have gone on in Terminal since.
        send(.folders)
    }

    private func continueLatest() {
        guard let continuing else { return }
        self.continuing = nil
        let folders = switch continuing {
        case .anywhere: start.folders
        case .folder(let wanted): start.folders.filter { $0.path == wanted.path }
        }
        let all = folders.flatMap { folder in folder.earlier.map { (folder: folder, one: $0) } }.filter { talks[$0.one.id] == nil }
        let latest = all.filter { $0.one.elsewhere == nil }.max { $0.one.used < $1.one.used }
        let inPlace = { (talk: Talk) in if case .folder(let wanted) = continuing { talk.session.folder == wanted.path } else { true } }
        // One that was closed a moment ago is not among them yet.
        if let last = justClosed.filter(inPlace).max(by: { $0.session.touched < $1.session.touched }), last.session.touched >= latest?.one.used ?? 0 { return bringBack(last.id) }
        if let latest { return carryOn(latest.one, in: latest.folder) }
        guard case .folder(let folder) = continuing else {
            return tell(all.isEmpty ? "There is no earlier conversation to continue." : "Every earlier conversation is open in another app.")
        }
        if let here = order.compactMap({ talks[$0] }).filter(inPlace).max(by: { $0.session.touched < $1.session.touched }) { return go(to: here.id) }
        tell(all.compactMap(\.one.elsewhere).first.map { "The conversation in \(folder.name) is open in \($0). Close it there first." } ?? "There is no earlier conversation in \(folder.name) to continue.")
    }

    /// Closed a moment ago, with Undo still on offer.
    var justClosed: [Talk] { closing.keys.compactMap { talks[$0] } }

    func bringBack(_ id: SessionID) {
        guard let one = closing[id] else { return }
        one.undo()
        endSlip()
        go(to: id)
    }

    func toggleCatchUp() {
        let was = page
        leavePage()
        beside = nil
        page = was == .catchUp ? .sessions : .catchUp
        look()
    }

    /// Opens what the new session page says.
    func begin() {
        guard opening.isEmpty else { return }
        if let words = Resume.asked(start.task) {
            start.task = ""
            return openResume(words)
        }
        continuing = nil
        guard let folder = start.chosen else { return start.typePath() }
        let id = UUID().uuidString.lowercased(), task = start.task.trimmed
        // The words stay in their box until the session is here: the folder may be refused.
        coming[id] = task
        opening.insert(id)
        send(.open(id: id, folder: folder.path, resume: false, copy: folder.copies, say: task.isEmpty ? nil : task, mode: start.mode))
    }

    func carryOn(_ earlier: Folder.Earlier, in folder: Folder) {
        if order.contains(earlier.id) { return go(to: earlier.id) }
        wake(earlier.id, in: folder.path)
    }

    func wake(_ id: SessionID, in folder: String) {
        coming[id] = ""
        opening.insert(id)
        send(.open(id: id, folder: folder, resume: true, copy: false, say: nil))
    }

    // MARK: Panes

    /// Another session beside this one: whoever waits, then whoever has something new, then the next in line.
    private func split(_ side: Panes.Side) {
        guard let front else { return startNew() }
        let rest = order.filter { !panes.contains($0) }.compactMap { talks[$0] }
        let next = rest.first { $0.ask != nil } ?? rest.first { $0.session.unread }
            ?? order.firstIndex(of: front).flatMap { at in (order[at...] + order[..<at]).first { !panes.contains($0) } }.flatMap { talks[$0] }
        guard let next else { return startNew(beside: (side, front)) }
        place(next.id, side, of: front)
    }

    func place(_ id: SessionID, _ side: Panes.Side, of target: SessionID) {
        guard order.contains(id), id != target else { return }
        leavePage()
        (page, enlarged, review) = (.sessions, false, nil)
        guard splits(target, side) else { return swap(target, for: id) }
        arranged()
        panes.place(id, side, of: target)
        front = id
        look()
        keep()
    }

    func openBeside(_ id: SessionID) {
        if let front, page == .sessions { place(id, .right, of: front) } else { go(to: id) }
    }

    /// The pane has room for two, whatever is enlarged over it.
    private func splits(_ id: SessionID, _ side: Panes.Side) -> Bool {
        panes.measure(room).panes.first { $0.id == id }.map { Panes.splits($0.frame.size, side) } ?? true
    }

    /// How large its pane is now.
    func size(of id: SessionID) -> CGSize { arrangement.measure(room).panes.first { $0.id == id }?.frame.size ?? .zero }

    /// Shows a session where another one is. If both are on show, they trade places.
    func swap(_ target: SessionID, for id: SessionID) {
        guard order.contains(id), id != target else { return }
        review = nil
        arranged()
        panes.swap(target, for: id)
        front = id
        look()
        keep()
    }

    func closePane(_ id: SessionID) {
        guard panes.ids.count > 1 else { return }
        let next = panes.neighbour(of: id, .left) ?? panes.neighbour(of: id, .right) ?? panes.neighbour(of: id, .above)
        panes.remove(id)
        enlarged = false
        if front == id { front = next.flatMap { panes.contains($0) ? $0 : nil } ?? panes.ids.first }
        look()
        keep()
    }

    /// `place` is measured from the corner of the panes, like the divider's line.
    func drag(_ divider: Panes.Divider, to place: CGFloat) {
        guard divider.length > 0 else { return }
        panes.drag(divider.path, divider.index, to: (place - divider.start) / divider.length, in: divider.length)
    }
    func dropDivider() { look(); keep() }
    func evenOut(_ divider: Panes.Divider) { panes.evenOut(divider.path); look(); keep() }

    /// What the panes share when there are several. The sidebar has its words then.
    private var room: CGSize { CGSize(width: width - Self.sidebar.wide, height: stage.height > 0 ? stage.height : 800) }

    /// Whoever waits, then the unread, then those at work.
    private func rank(_ talk: Talk) -> Int { talk.ask != nil ? 0 : talk.session.unread ? 1 : talk.working || talk.session.background != nil ? 2 : 3 }

    private func ranked(_ ids: [SessionID]) -> [SessionID] {
        let all = ids.compactMap { talks[$0] }
        return (0...3).flatMap { at in all.filter { rank($0) == at } }.map(\.id)
    }

    private var awake: [SessionID] { ranked(order.filter { talks[$0]?.session.state != .asleep }) }

    /// As many as fit, in the sidebar's order. Those asleep longest are left out first, never the one in front.
    private func fitting(_ ids: [SessionID]) -> [SessionID] {
        let spare = ids.count - Panes.most(in: room, each: Panes.glance), order = order.filter(ids.contains)
        guard spare > 0 else { return order }
        let worth = { (talk: Talk) in (talk.session.state == .asleep ? 0 : 4 - self.rank(talk), talk.session.touched) }
        let out = order.compactMap { talks[$0] }.filter { $0.id != front }.sorted { worth($0) < worth($1) }.prefix(spare).map(\.id)
        return order.filter { !out.contains($0) }
    }

    private func isLaid(_ who: Laid.Who) -> Bool { page == .sessions && roomy && !enlarged && laid?.who == who }

    /// Shows several at once. Once more goes back to what was there before the first time.
    private func layOut(_ who: Laid.Who) {
        let back = isLaid(who) ? laid : nil
        leavePage()
        (page, enlarged, review, beside) = (.sessions, false, nil, nil)
        if let back {
            (panes, laid) = (back.panes.keeping { order.contains($0) }, nil)
            if front.map(panes.contains) != true { front = back.front }
        } else {
            laid = Laid(who: who, panes: laid?.panes ?? panes, front: laid?.front ?? front)
            let ids: [SessionID], left: Int
            switch who {
            case .running:
                ids = Array(awake.prefix(Panes.most(in: room)))
                left = awake.count - ids.count
                if left > 0 { tell(left == 1 ? "1 running session is not shown. There is no room to read it." : "\(left) running sessions are not shown. There is no room to read them.") }
            case .all:
                ids = fitting(order)
                left = order.count - ids.count
                tell(leftOut: left)
            }
            panes = .grid(ids, in: room)
            if who == .all { laid?.made = panes }
        }
        if front.map(panes.contains) != true { front = panes.ids.first }
        look()
        keep()
    }

    private func tell(leftOut: Int) {
        if leftOut > 0 { tell(leftOut == 1 ? "1 session is not shown. There is no room for more." : "\(leftOut) sessions are not shown. There is no room for more.") }
    }

    /// Everyone is laid out again for a window of another size. What was moved by hand stays as long as it fits.
    private func refit() {
        guard roomy, stage.height > 0, let laid, laid.who == .all else { return }
        let untouched = laid.made == panes, here = panes.ids
        if !untouched, panes.measure(room).panes.allSatisfy({ $0.frame.width >= Panes.glance.width && $0.frame.height >= Panes.glance.height }) { return }
        let all = untouched ? order : here, ids = fitting(all)
        panes = .grid(ids, in: room)
        if untouched { self.laid?.made = panes }
        if ids.count < here.count { tell(leftOut: all.count - ids.count) }
    }

    /// Moved by hand, those who were running are an arrangement of its own. Everyone at once stays what it is.
    private func arranged() { if laid?.who == .running { laid = nil } }

    /// Someone new takes their place among everyone, as long as there is room.
    private func join(_ id: SessionID) {
        guard laid?.who == .all, panes.ids.count < Panes.most(in: room, each: Panes.glance) else { return }
        let untouched = laid?.made == panes
        panes = .grid(order.filter { $0 == id || panes.contains($0) }, in: room)
        if untouched || panes.ids.count == order.count { laid?.made = panes }
    }

    /// The one in front, then those on show, then whoever matters most.
    private func atOnce(_ count: Int) {
        guard let front else { return }
        let shown = [front] + panes.ids.filter { $0 != front }
        leavePage()
        (page, enlarged, review, beside, laid) = (.sessions, false, nil, nil, nil)
        panes = .atOnce(Array((shown + ranked(order.filter { !shown.contains($0) })).prefix(count)))
        look()
        keep()
    }

    private func canShow(_ count: Int) -> Bool {
        guard front != nil, order.count >= count else { return false }
        guard count > 1 else { return page != .sessions || panes.ids.count > 1 }
        return roomy && Panes.atOnce(order.prefix(count).map(\.self)).measure(room).panes.allSatisfy {
            $0.frame.width >= Panes.least.width && $0.frame.height >= Panes.least.height
        }
    }

    // MARK: Closing

    func close(_ id: SessionID) {
        guard let talk = talks[id], order.contains(id) else { return }
        askFirst(talk, "Close \(talk.session.name)?", yes: "Close session") { [weak self] in self?.takeOff(id) }
    }

    /// Does something at once, or once someone has said so when it ends work that goes on in the background.
    private func askFirst(_ talk: Talk, _ title: String, yes: String, _ act: @escaping () -> Void) {
        guard let work = talk.session.background else { return act() }
        doubt = Doubt(title: title, words: Self.stops([work]), yes: yes, act: act)
    }

    func goAhead(_ doubt: Doubt) {
        self.doubt = nil
        doubt.act()
    }

    func leaveIt() { doubt = nil }

    private static func stops(_ works: [String]) -> String {
        let names = works.map { "“\($0)”" }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        return "This stops \(names), which \(works.count == 1 ? "is" : "are") still running."
    }

    /// What quitting now would stop. Nil when nobody is at work.
    public var leaving: (title: String, words: String)? {
        let busy = order.compactMap { talks[$0]?.session }.filter { $0.state == .working || $0.background != nil }
        guard let first = busy.first else { return nil }
        let works = busy.compactMap(\.background), working = busy.count { $0.state == .working }, one = busy.count == 1
        let words = [
            works.isEmpty ? nil : Self.stops(works),
            working == 0 ? nil : working == 1 ? "Claude stops where it is." : "Claude stops where it is in each of them.",
            "\(one ? "The conversation is" : "The conversations are") kept, and you can carry on next time.",
        ]
        return (one ? "\(first.name) is still working" : "\(busy.count) sessions are still working", words.compactMap(\.self).joined(separator: " "))
    }

    private func takeOff(_ id: SessionID) {
        guard let talk = talks[id], let at = order.firstIndex(of: id) else { return }
        if voice?.id == id { endVoice(.edit) }
        flushAnswer(id)
        held[id] = nil
        let (was, front, laid, enlarged) = (panes, front, laid, enlarged)
        takeAway(id)
        let left = panes
        closed.append(talk.session)
        let callOff = clock.after(Self.undoTime) { [weak self] in self?.reallyClose(id) }
        let undo = { [weak self] in
            guard let self, closing.removeValue(forKey: id) != nil else { return }
            callOff()
            closed.removeAll { $0.id == id }
            order.insert(id, at: min(at, order.count))
            if panes == left { (panes, self.front, self.laid, self.enlarged) = (was, front, laid, enlarged) } else { join(id) }
            leaveStart()
            look()
            keep()
        }
        closing[id] = Closing(callOff: callOff, undo: undo)
        tell("Closed \(talk.session.name)", undo: undo)
    }

    private func reallyClose(_ id: SessionID) {
        guard closing.removeValue(forKey: id) != nil else { return }
        send(.close(id: id))
    }

    /// Off the sidebar and out of the panes. The next in line takes its place when it was alone.
    private func takeAway(_ id: SessionID) {
        let at = order.firstIndex(of: id) ?? 0
        order.removeAll { $0 == id }
        let next = order.isEmpty ? nil : order[min(at, order.count - 1)], untouched = laid?.made == panes
        if panes.contains(id), panes.ids.count > 1 { closePane(id) } else if panes.contains(id) || front == id {
            (panes, front, review) = (Panes(next.map(Panes.Node.pane)), next, nil)
        }
        if untouched { laid?.made = panes }
        laid?.panes.remove(id)
        if laid?.panes.root == nil { laid?.panes = Panes(next.map(Panes.Node.pane)) }
        if order.count < 2 { laid = nil }
        // The page with the earlier ones needs nobody on the board, and someone may be looking for one.
        if order.isEmpty, page != .resume { startNew() }
        look()
        keep()
    }

    private func reopen() {
        guard let last = reopenable else { return }
        if let one = closing[last.id] {
            one.undo()
            return endSlip()
        }
        // It stays on the list until it is here: the engine may refuse it.
        wake(last.id, in: last.folder)
    }

    private var reopenable: Session? { closed.last { !opening.contains($0.id) } }

    func move(_ id: SessionID, before other: SessionID?) {
        guard id != other, let from = order.firstIndex(of: id) else { return }
        order.remove(at: from)
        order.insert(id, at: other.flatMap { order.firstIndex(of: $0) } ?? order.count)
        send(.order(ids: order))
    }

    // MARK: Writing

    /// Keeps what is written, and wakes a sleeping session on the first letter so its answer comes sooner.
    func write(_ words: String, in talk: Talk) {
        guard words != talk.draft else { return }
        // A slash may become "/resume", which is not for this session.
        if talk.draft.isEmpty, !words.hasPrefix("/"), talk.session.state == .asleep { send(.warm(id: talk.id)) }
        talk.draft = words
        keepSoon?()
        keepSoon = clock.after(1.5) { [weak self] in self?.keep() }
    }

    func attach(_ paths: [String], to id: SessionID) {
        guard let talk = talks[id], !paths.isEmpty else { return }
        enlarge(id)
        for path in paths where !talk.files.contains(path) { talk.files.append(path) }
        talk.wantsKeys += 1
        keep()
    }

    func detach(_ path: String, from talk: Talk) {
        talk.files.removeAll { $0 == path }
        keep()
    }

    func post(_ talk: Talk) {
        let words = talk.draft.trimmed
        guard !words.isEmpty || !talk.files.isEmpty else { return }
        if talk.files.isEmpty, let asked = Resume.asked(words) {
            write("", in: talk)
            return openResume(asked)
        }
        // Time to see the request before the words count as its answer.
        if let caught = talk.caught, clock.now() < caught + 2 { return }
        if !talk.questions.isEmpty, talk.files.isEmpty {
            // Words instead of a choice answer the question. When there are several, only the one on show.
            if talk.questions.count == 1 { answer(talk, .said(words: words)) } else if let reply = written(words, talk) { answer(talk, reply) }
        } else {
            send(.say(id: talk.id, text: words, files: talk.files))
        }
        (talk.draft, talk.files, talk.refused, talk.trouble) = ("", [], nil, nil)
        talk.latest += 1
        keepSoon?()
        // What was sent must not come back as a draft.
        if lastKept.drafts?[talk.id] != nil || lastKept.files?[talk.id] != nil { keep() }
    }

    private func written(_ words: String, _ talk: Talk) -> Reply? {
        guard talk.current?.several == true else { return talk.pick(words) }
        if !talk.isPicked(words) { _ = talk.pick(words) }
        return talk.next()
    }

    func stop(_ id: SessionID) { send(.stop(id: id)) }

    // MARK: Answering

    /// Sends an answer. On the catch-up page it waits until it can no longer be taken back.
    func answer(_ talk: Talk, _ reply: Reply) {
        guard let ask = talk.ask else { return }
        talk.answered = ask.id
        talk.refused = if case .deny(nil) = reply { ask.refused } else { nil }
        guard page == .catchUp else { return send(.answer(id: talk.id, ask: ask.id, reply: reply)) }
        let id = talk.id
        held[id] = Held(ask: ask, reply: reply, words: reply.told(ask), callOff: clock.after(Self.undoTime) { [weak self] in self?.flushAnswer(id) })
    }

    func pick(_ label: String, in talk: Talk) {
        if let reply = talk.pick(label) { answer(talk, reply) }
    }

    func next(in talk: Talk) {
        if let reply = talk.next() { answer(talk, reply) }
    }

    func takeBack(_ id: SessionID) {
        guard let one = held[id], let callOff = one.callOff else { return }
        callOff()
        held[id] = nil
        talks[id]?.answered = nil
        talks[id]?.refused = nil
        talks[id]?.unpick()
    }

    private func flushAnswer(_ id: SessionID) {
        guard let one = held[id], let callOff = one.callOff else { return }
        callOff()
        held[id]?.callOff = nil
        send(.answer(id: id, ask: one.ask.id, reply: one.reply))
    }

    private func flushAnswers() { held.keys.sorted().forEach(flushAnswer) }

    /// Sends everything that was waiting for its Undo. For when the app ends.
    public func settle() {
        flushAnswers()
        if let voice {
            cancelVoice()
            if let talk = talks[voice.id] { add([voice.settled, voice.guess].map(\.trimmed).joined(separator: " "), to: talk) }
        }
        keep()
        for (id, one) in closing.sorted(by: { $0.key < $1.key }) {
            one.callOff()
            reallyClose(id)
        }
    }

    // MARK: Reading changes

    func read(_ path: String?, of id: SessionID) {
        guard front == id, single else { return }
        review = Review(id: id, wanted: path)
        send(.changes(id: id))
    }

    func turnFile(_ by: Int) {
        guard let files = review?.files, !files.isEmpty, let at = review?.at else { return }
        review?.at = (at + by + files.count) % files.count
    }

    func looksRight() {
        guard let review, let files = review.files, review.at + 1 < files.count else { return closeReview() }
        turnFile(1)
    }

    func closeReview() { review = nil }

    func askForChange() {
        closeReview()
        frontTalk?.wantsKeys += 1
    }

    // MARK: Talking

    func talk(to talk: Talk) {
        if let voice {
            if voice.id != talk.id { nextVoice = talk.id }
            return
        }
        enlarge(talk.id)
        voice = Voice(id: talk.id)
        let names = [talk.session.name, talk.session.branch ?? ""] + talk.session.files.map(\.name)
        hearing = Task { [weak self, listener] in
            for await heard in await listener.start(names: names.filter { !$0.isEmpty }) {
                guard let self, !Task.isCancelled else { return }
                hear(heard)
            }
        }
    }

    /// For the sample, which has no microphone.
    func pretendVoice(_ voice: Voice) { self.voice = voice }

    func hear(_ heard: Ear.Heard) {
        guard var voice else { return }
        if voice.take(heard) { self.voice = voice }
        switch heard {
        case .done(let words):
            let talk = talks[voice.id]
            let send = voice.then == .send
            (self.voice, hearing) = (nil, nil)
            if let talk {
                add(words, to: talk)
                // Asking for the keyboard brings its pane to the front, so only when it still is.
                if send { post(talk) } else if frontTalk === talk { talk.wantsKeys += 1 }
            }
            talkNext()
        case .failed(let failure):
            talks[voice.id]?.trouble = failure.words
            (self.voice, hearing) = (nil, nil)
            talkNext()
        default: break
        }
    }

    private func add(_ words: String, to talk: Talk) {
        guard !words.trimmed.isEmpty else { return }
        write([talk.draft.trimmed, words.trimmed].filter { !$0.isEmpty }.joined(separator: " "), in: talk)
    }

    private func talkNext() {
        defer { nextVoice = nil }
        if let talk = frontTalk, talk.id == nextVoice { self.talk(to: talk) }
    }

    /// Nobody goes on listening behind someone's back: once its session is no longer in front, the words go in its box.
    private func hush() {
        guard let voice, voice.stage != .finishing, !listening else { return }
        endVoice(.edit)
    }

    /// Stops listening. What was said is sent, or put in the message box to change first.
    func endVoice(_ then: Voice.Then) {
        guard voice != nil else { return }
        voice?.then = then
        voice?.stage = .finishing
        Task { [listener] in await listener.finish() }
    }

    func cancelVoice() {
        guard voice != nil else { return }
        hearing?.cancel()
        (voice, hearing, nextVoice) = (nil, nil, nil)
        Task { [listener] in await listener.cancel() }
    }

    // MARK: Small things

    func tell(_ words: String, for seconds: Double? = undoTime, undo: (() -> Void)? = nil) {
        endSlip()
        slip = Slip(words: words, undo: undo)
        if let seconds { callOffSlip = clock.after(seconds) { [weak self] in self?.endSlip() } }
    }

    func endSlip() {
        callOffSlip?()
        (slip, callOffSlip) = (nil, nil)
    }

    func undoSlip() {
        let undo = slip?.undo
        endSlip()
        undo?()
    }

    func resize(_ by: Int?) {
        step = by.map { min(max(step + $0, -2), 5) } ?? 0
        keep()
    }

    func find() {
        finding = true
        wantsFind += 1
    }

    func toggleEnlarged() {
        enlarged.toggle()
        look()
    }

    /// Gives a small pane the room to read and write in.
    func enlarge(_ id: SessionID) {
        guard isGlance(id) else { return }
        touch(id)
        toggleEnlarged()
        takeKeys()
    }

    func dark(_ on: Bool) {
        guard on != isDark else { return }
        isDark = on
        send(.dark(on: on))
    }

    func flip(_ talk: Talk) {
        guard !talk.session.terminal else { return turn(talk) }
        askFirst(talk, "Show Claude’s own screen?", yes: "Show the screen") { [weak self] in self?.turn(talk) }
    }

    private func turn(_ talk: Talk) {
        let columns = max(20, Int((stage.width - 48) / 8)), lines = max(8, Int((stage.height - 110) / 17))
        send(.terminal(id: talk.id, on: !talk.session.terminal, dark: isDark, columns: columns, lines: lines))
    }

    private func keep() {
        guard ready else { return }
        let unsent = talks.mapValues(\.unsent).merging(leftover) { here, _ in here }
        let drafts = unsent.compactMapValues { $0.words.isEmpty ? nil : $0.words }, files = unsent.compactMapValues { $0.files.isEmpty ? nil : $0.files }
        let kept = Kept(
            panes: laid?.panes ?? panes, front: front, step: step, details: details, drafts: drafts.isEmpty ? nil : drafts, files: files.isEmpty ? nil : files,
            task: start.task.trimmed.isEmpty ? nil : start.task)
        guard kept != lastKept else { return }
        lastKept = kept
        do { send(.remember(ui: try JSON(kept))) } catch {
            log.error("writing the window's own notes failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: From the menu bar

    public func can(_ action: BoardAction) -> Bool {
        let talk = frontTalk, several = page == .sessions && panes.ids.count > 1
        return switch action {
        case .newSession, .find, .larger, .smaller, .normalSize: true
        case .resume, .carryOn: ready
        case .catchUp: !order.isEmpty
        case .nextWaiting: !waiters.isEmpty
        case .splitRight: roomy && talk.map { splits($0.id, .right) } == true
        case .splitBelow: roomy && talk.map { splits($0.id, .below) } == true
        case .details: talk != nil && roomy && single && !isReviewing
        // The way back is always open: over there Claude may be asking or busy.
        case .terminal: talk.map { $0.session.terminal || (!$0.working && $0.ask == nil) } ?? false
        case .talk: talk.map { !$0.session.terminal } ?? false
        case .stop: talk?.working ?? false
        case .closePane: several
        case .closeSession: talk != nil
        case .reopen: reopenable != nil
        case .enlargePane: several && roomy
        case .nextSession, .previousSession: !order.isEmpty
        // Once more goes back.
        case .layOutAll: roomy && (isLaid(.running) || awake.count > 1)
        case .grid: roomy && (showsAll || order.count > 1)
        case .one: canShow(1)
        case .two: canShow(2)
        case .three: canShow(3)
        case .four: canShow(4)
        case .paneLeft: several && neighbour(.left) != nil
        case .paneRight: several && neighbour(.right) != nil
        case .paneUp: several && neighbour(.above) != nil
        case .paneDown: several && neighbour(.below) != nil
        }
    }

    private func neighbour(_ side: Panes.Side) -> SessionID? { front.flatMap { arrangement.neighbour(of: $0, side) } }

    public func perform(_ action: BoardAction) {
        guard can(action) else { return }
        switch action {
        case .newSession: startNew()
        case .resume: openResume()
        case .carryOn: askForLatest()
        case .catchUp: toggleCatchUp()
        case .nextWaiting: nextWaiting()
        case .splitRight: split(.right)
        case .splitBelow: split(.below)
        case .details: if showsDetails { details = false } else { (finding, details) = (false, true) }
        case .terminal: frontTalk.map(flip)
        case .talk: if listening { endVoice(.edit) } else { frontTalk.map(talk(to:)) }
        case .stop: front.map(stop)
        case .closePane: front.map(closePane)
        case .closeSession: front.map(close)
        case .reopen: reopen()
        case .enlargePane: toggleEnlarged()
        case .larger: resize(1)
        case .smaller: resize(-1)
        case .normalSize: resize(nil)
        case .nextSession: step(1)
        case .previousSession: step(-1)
        case .layOutAll: layOut(.running)
        case .grid: layOut(.all)
        case .one: atOnce(1)
        case .two: atOnce(2)
        case .three: atOnce(3)
        case .four: atOnce(4)
        case .paneLeft: neighbour(.left).map(go)
        case .paneRight: neighbour(.right).map(go)
        case .paneUp: neighbour(.above).map(go)
        case .paneDown: neighbour(.below).map(go)
        case .find: find()
        }
    }

    /// Whoever waits out of sight, going on from the one in front.
    private func nextWaiting() {
        let start = front.flatMap { order.firstIndex(of: $0) } ?? 0
        let round = order[start...].dropFirst() + order[...start]
        guard let next = round.first(where: elsewhere.contains) ?? round.first(where: waiters.contains) else { return }
        go(to: next)
    }

    private func step(_ by: Int) {
        guard !order.isEmpty else { return }
        let at = front.flatMap { order.firstIndex(of: $0) } ?? 0
        go(to: order[(at + by + order.count) % order.count])
    }
}

public enum BoardAction: CaseIterable, Sendable {
    case newSession, resume, carryOn, catchUp, nextWaiting, splitRight, splitBelow, details, terminal, talk, stop
    case closePane, closeSession, reopen, enlargePane, larger, smaller, normalSize
    case nextSession, previousSession, layOutAll, grid, one, two, three, four, paneLeft, paneRight, paneUp, paneDown, find
}

extension Reply {
    /// What became of the question, for the card it was asked on.
    func told(_ ask: Ask) -> String {
        switch (self, ask) {
        case (.allow, .permission): "Allowed once"
        case (.allow, .plan): "Going ahead"
        case (.allow, _): "Allowed"
        case (.always, _): "Allowed from now on"
        case (.deny, .plan): "Not yet"
        case (.deny, _): "Not allowed"
        case (.choose, _), (.said, _): "Answered"
        }
    }
}

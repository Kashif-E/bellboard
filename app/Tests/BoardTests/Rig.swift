import Foundation
@testable import Board

/// A model with a clock turned by hand, and everything it said to the engine.
@MainActor
final class Rig {
    private(set) var sent: [Command] = []
    /// Without the notes the window keeps for itself, which change whenever a kept draft does.
    var said: [Command] { sent.filter { if case .remember = $0 { false } else { true } } }
    private(set) var news: [News] = []
    private(set) var now = Date(timeIntervalSince1970: 1_798_185_510)
    private var due: [(at: Date, id: Int, act: @MainActor () -> Void)] = []
    private var count = 0
    let ear = Script()
    private(set) var model: BoardModel!

    init(_ sessions: [Session] = [], closed: [Session] = [], ui: JSON = .null) {
        let clock = Clockwork(now: { [unowned self] in now }, after: { [unowned self] seconds, act in
            count += 1
            let id = count
            due.append((now + seconds, id, act))
            return { MainActor.assumeIsolated { self.due.removeAll { $0.id == id } } }
        })
        model = BoardModel(send: { [unowned self] in sent.append($0) }, clock: clock, listener: ear)
        model.onNews = { [unowned self] in news.append($0) }
        model.stage = CGRect(x: 280, y: 0, width: 1000, height: 820)
        model.hear(.hello(sessions: sessions, closed: closed, ui: ui))
    }

    func wait(_ seconds: Double) {
        let end = now + seconds
        while let next = due.filter({ $0.at <= end }).min(by: { $0.at < $1.at }) {
            now = next.at
            due.removeAll { $0.id == next.id }
            next.act()
        }
        now = end
    }

    /// The notes the window left last.
    var kept: JSON? { sent.compactMap { if case .remember(let ui) = $0 { ui } else { nil } }.last }
    func clear() { (sent, news) = ([], []) }
    func talk(_ id: SessionID) -> Talk { model.talks[id]! }
    func change(_ id: SessionID, _ body: (inout Session) -> Void) {
        var session = talk(id).session
        body(&session)
        model.hear(.session(session))
    }

    /// Says what the test tells it to.
    actor Script: Listener {
        private(set) var calls: [String] = []
        private var say: AsyncStream<Ear.Heard>.Continuation?
        func start(names: [String]) -> AsyncStream<Ear.Heard> {
            calls.append("start " + names.joined(separator: ","))
            let (stream, say) = AsyncStream<Ear.Heard>.makeStream()
            self.say = say
            return stream
        }
        func finish() { calls.append("finish") }
        func cancel() { calls.append("cancel") }
    }
}

extension Session {
    static func plain(_ id: SessionID, _ state: State = .ready, unread: Bool = false, seen: Int = 0, ask: Ask? = nil) -> Session {
        Session(
            id: id, name: id, folder: "/work/\(id)", branch: "main", copy: false, title: nil, buddy: .cat, state: ask == nil ? state : .asking,
            line: "", gist: "", since: 0, touched: 0, unread: unread, seen: seen, ask: ask, plan: [], files: [], terminal: false)
    }
}

extension Ask {
    static func run(_ id: String) -> Ask {
        .permission(.init(id: id, title: "Run this command?", why: nil, detail: "npm test", lines: [], always: "Always allow `npm test`"))
    }
    static func pick(_ id: String, _ questions: Question...) -> Ask { .questions(id: id, questions) }
}

extension Question {
    init(_ title: String, _ labels: [String], several: Bool = false) {
        self.init(title: title, options: labels.map { Choice(label: $0, note: "") }, several: several)
    }
}

func says(_ count: Int) -> [Item] { (0..<count).map { .say(text: "Line \($0)", live: false) } }

import Buddies
import Foundation
import Screen

// Everything the window and the engine say to each other: one JSON object at a time.
// Mirrors engine/src/protocol.rs, where each field is explained. Both are tested against contract/. Change all three
// together.

public typealias SessionID = String

// MARK: To the engine

public enum Command: Equatable, Sendable {
    case open(id: SessionID, folder: String, resume: Bool, copy: Bool, say: String?, mode: Mode? = nil)
    case warm(id: SessionID)
    case say(id: SessionID, text: String, files: [String])
    case answer(id: SessionID, ask: String, reply: Reply)
    case stop(id: SessionID)
    case stopJob(id: SessionID, job: String)
    case mode(id: SessionID, mode: Mode)
    case seen(id: SessionID)
    case close(id: SessionID)
    case order(ids: [SessionID])
    case folders
    case changes(id: SessionID)
    case terminal(id: SessionID, on: Bool, dark: Bool, columns: Int, lines: Int)
    case resize(id: SessionID, columns: Int, lines: Int)
    case type(id: SessionID, text: String, paste: Bool)
    case key(id: SessionID, key: String, shift: Bool, control: Bool, option: Bool, command: Bool)
    case mouse(id: SessionID, act: MouseAct, column: Int, line: Int, clicks: Int, shift: Bool, option: Bool, control: Bool)
    case scroll(id: SessionID, lines: Int, column: Int, line: Int)
    case copy(id: SessionID)
    case dark(on: Bool)
    case remember(ui: JSON)
}

public enum MouseAct: String, Codable, Sendable { case press, drag, release, move }

public enum Reply: Equatable, Sendable {
    case allow
    case always
    case deny(words: String?)
    case choose(answers: [[String]])
    case said(words: String)
}

// MARK: From the engine

public enum Event: Equatable, Sendable {
    /// `closed` can be reopened, the latest first.
    case hello(sessions: [Session], closed: [Session] = [], ui: JSON)
    case session(Session)
    case closed(id: SessionID)
    case items(id: SessionID, from: Int, items: [Item])
    /// What was known comes at once, and again when it has been looked up: then it is `fresh`.
    case folders([Folder], fresh: Bool = true)
    case changes(id: SessionID, files: [Change])
    case screen(id: SessionID, Frame)
    case copied(text: String)
    /// A message that never reached Claude, for the box it was written in.
    case back(id: SessionID, text: String, files: [String])
    /// Another copy of the app has this board. Nothing else comes.
    case busy
    case trouble(id: SessionID?, words: String)
}

public struct Session: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case asleep, starting, working, asking, ready, stopped, failed }
    public var id: SessionID
    public var name: String
    public var folder: String
    public var branch: String?
    public var copy: Bool
    public var title: String?
    public var buddy: Buddy
    public var state: State
    public var line: String
    public var gist: String
    public var since: Double
    public var touched: Double
    public var unread: Bool
    public var seen: Int
    /// "Run every test": work that goes on after the turn that started it.
    public var background: String?
    /// Agents, workflows and commands in the background, the oldest first.
    public var work: [Job] = []
    public var ask: Ask?
    public var plan: [PlanStep]
    public var files: [FileNote]
    public var terminal: Bool
    /// Nil until Claude has said it: its settings decide, and nobody chose anything else.
    public var mode: Mode?
}

/// What Claude may do without asking.
public enum Mode: String, Codable, Sendable { case ask, edits, plan, auto, never, unchecked }

/// Something Claude started that goes on beside its own turn.
public struct Job: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case agent, workflow, command }
    public enum State: String, Codable, Sendable { case waiting, running, done, failed, stopped }
    public struct Phase: Codable, Equatable, Sendable {
        public var title: String
        public var jobs: [Job]
    }
    public var id: String
    public var kind: Kind
    public var name: String
    public var state: State
    /// What it does now, or how it ended.
    public var line: String
    public var since: Double
    public var until: Double?
    /// The parts of a workflow. Those still to come have no jobs yet.
    public var phases: [Phase]
}

public enum Ask: Equatable, Sendable {
    public struct Permission: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var why: String?
        public var detail: String
        public var lines: [Line]
        /// The whole phrase on its button, with code in backticks.
        public var always: String?
    }
    case permission(Permission)
    case plan(id: String, text: String)
    case questions(id: String, [Question])
    case trust(id: String, folder: String)

    public var id: String {
        switch self {
        case .permission(let p): p.id
        case .plan(let id, _), .questions(let id, _), .trust(let id, _): id
        }
    }
}

public struct Question: Codable, Equatable, Sendable {
    public var title: String
    public var options: [Choice]
    public var several: Bool
}

public struct Choice: Codable, Equatable, Sendable {
    public var label: String
    public var note: String
}

public struct PlanStep: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case todo, now, done }
    public var text: String
    public var state: State
}

public struct FileNote: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var added: Int
    public var removed: Int
}

public enum Item: Equatable, Sendable {
    case you(text: String, files: [String])
    case say(text: String, live: Bool)
    case steps([Step])
    case note(String)
    case problem(String)
}

public struct Step: Codable, Equatable, Identifiable, Sendable {
    public enum Icon: String, Codable, Sendable { case read, edit, run, web, helper, tool, halted }
    public var id: String
    public var icon: Icon
    public var label: String
    public var note: String
    public var running: Bool
    public var failed: Bool
    public var lines: [String]
    public var paths: [String]
}

public struct Folder: Codable, Equatable, Identifiable, Sendable {
    public struct Earlier: Codable, Equatable, Identifiable, Sendable {
        public var id: SessionID
        public var title: String
        /// The first thing the person wrote in it. Empty when it is the title, or not known.
        public var said = ""
        public var used: Double
        public var elsewhere: String?
    }
    public var id: String { path }
    public var path: String
    public var name: String
    public var used: Double
    public var open: Bool
    public var git: Bool
    public var earlier: [Earlier]
}

public struct Change: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var added: Int
    public var removed: Int
    public var why: String
    public var lines: [Line]
}

public struct Line: Codable, Equatable, Sendable {
    public enum Mark: String, Codable, Sendable { case same, added, removed, gap }
    public var mark: Mark
    public var number: Int
    public var text: String
}

// MARK: Reading and writing

/// Any JSON, for what the window asks the engine to remember.
public enum JSON: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), list([JSON]), object([String: JSON])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .list(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public init(_ value: some Encodable) throws { self = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(value)) }
    public func read<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: JSONEncoder().encode(self)) }
}

struct Key: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringLiteral value: String) { stringValue = value }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func unknown(_ word: String, _ c: KeyedDecodingContainer<Key>, _ key: Key) -> DecodingError {
    .dataCorruptedError(forKey: key, in: c, debugDescription: "\(word) is not known here")
}

extension Command: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        func name(_ word: String, _ id: SessionID? = nil) throws {
            try c.encode(word, forKey: "do")
            if let id { try c.encode(id, forKey: "id") }
        }
        switch self {
        case .open(let id, let folder, let resume, let copy, let say, let mode):
            try name("open", id)
            try c.encode(folder, forKey: "folder")
            try c.encode(resume, forKey: "resume")
            try c.encode(copy, forKey: "copy")
            try c.encode(say, forKey: "say")
            try c.encode(mode, forKey: "mode")
        case .warm(let id): try name("warm", id)
        case .say(let id, let text, let files):
            try name("say", id)
            try c.encode(text, forKey: "text")
            try c.encode(files, forKey: "files")
        case .answer(let id, let ask, let reply):
            try name("answer", id)
            try c.encode(ask, forKey: "ask")
            try c.encode(reply, forKey: "reply")
        case .stop(let id): try name("stop", id)
        case .stopJob(let id, let job):
            try name("stop_job", id)
            try c.encode(job, forKey: "job")
        case .mode(let id, let mode):
            try name("mode", id)
            try c.encode(mode, forKey: "mode")
        case .seen(let id): try name("seen", id)
        case .close(let id): try name("close", id)
        case .order(let ids):
            try name("order")
            try c.encode(ids, forKey: "ids")
        case .folders: try name("folders")
        case .changes(let id): try name("changes", id)
        case .terminal(let id, let on, let dark, let columns, let lines):
            try name("terminal", id)
            try c.encode(on, forKey: "on")
            try c.encode(dark, forKey: "dark")
            try c.encode(columns, forKey: "columns")
            try c.encode(lines, forKey: "lines")
        case .resize(let id, let columns, let lines):
            try name("resize", id)
            try c.encode(columns, forKey: "columns")
            try c.encode(lines, forKey: "lines")
        case .type(let id, let text, let paste):
            try name("type", id)
            try c.encode(text, forKey: "text")
            try c.encode(paste, forKey: "paste")
        case .key(let id, let key, let shift, let control, let option, let command):
            try name("key", id)
            try c.encode(key, forKey: "key")
            try c.encode(shift, forKey: "shift")
            try c.encode(control, forKey: "control")
            try c.encode(option, forKey: "option")
            try c.encode(command, forKey: "command")
        case .mouse(let id, let act, let column, let line, let clicks, let shift, let option, let control):
            try name("mouse", id)
            try c.encode(act, forKey: "act")
            try c.encode(column, forKey: "column")
            try c.encode(line, forKey: "line")
            try c.encode(clicks, forKey: "clicks")
            try c.encode(shift, forKey: "shift")
            try c.encode(option, forKey: "option")
            try c.encode(control, forKey: "control")
        case .scroll(let id, let lines, let column, let line):
            try name("scroll", id)
            try c.encode(lines, forKey: "lines")
            try c.encode(column, forKey: "column")
            try c.encode(line, forKey: "line")
        case .copy(let id): try name("copy", id)
        case .dark(let on):
            try name("dark")
            try c.encode(on, forKey: "on")
        case .remember(let ui):
            try name("remember")
            try c.encode(ui, forKey: "ui")
        }
    }
}

extension Reply: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .allow: try c.encode("allow", forKey: "kind")
        case .always: try c.encode("always", forKey: "kind")
        case .deny(let words):
            try c.encode("deny", forKey: "kind")
            try c.encode(words, forKey: "words")
        case .choose(let answers):
            try c.encode("choose", forKey: "kind")
            try c.encode(answers, forKey: "answers")
        case .said(let words):
            try c.encode("said", forKey: "kind")
            try c.encode(words, forKey: "words")
        }
    }
}

extension Event: Decodable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let id = { try c.decode(SessionID.self, forKey: "id") }
        switch try c.decode(String.self, forKey: "is") {
        case "hello":
            self = .hello(
                sessions: try c.decode([Session].self, forKey: "sessions"), closed: try c.decode([Session].self, forKey: "closed"),
                ui: try c.decode(JSON.self, forKey: "ui"))
        case "session": self = .session(try c.decode(Session.self, forKey: "session"))
        case "closed": self = .closed(id: try id())
        case "items": self = .items(id: try id(), from: try c.decode(Int.self, forKey: "from"), items: try c.decode([Item].self, forKey: "items"))
        case "folders": self = .folders(try c.decode([Folder].self, forKey: "folders"), fresh: try c.decode(Bool.self, forKey: "fresh"))
        case "changes": self = .changes(id: try id(), files: try c.decode([Change].self, forKey: "files"))
        case "screen": self = .screen(id: try id(), try c.decode(Frame.self, forKey: "screen"))
        case "copied": self = .copied(text: try c.decode(String.self, forKey: "text"))
        case "back": self = .back(id: try id(), text: try c.decode(String.self, forKey: "text"), files: try c.decode([String].self, forKey: "files"))
        case "busy": self = .busy
        case "trouble": self = .trouble(id: try c.decodeIfPresent(SessionID.self, forKey: "id"), words: try c.decode(String.self, forKey: "words"))
        case let word: throw unknown(word, c, "is")
        }
    }
}

extension Item: Decodable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let text = { try c.decode(String.self, forKey: "text") }
        switch try c.decode(String.self, forKey: "kind") {
        case "you": self = .you(text: try text(), files: try c.decode([String].self, forKey: "files"))
        case "say": self = .say(text: try text(), live: try c.decode(Bool.self, forKey: "live"))
        case "steps": self = .steps(try c.decode([Step].self, forKey: "steps"))
        case "note": self = .note(try text())
        case "problem": self = .problem(try text())
        case let word: throw unknown(word, c, "kind")
        }
    }
}

extension Ask: Codable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let id = try c.decode(String.self, forKey: "id")
        switch try c.decode(String.self, forKey: "kind") {
        case "permission": self = .permission(try Permission(from: decoder))
        case "plan": self = .plan(id: id, text: try c.decode(String.self, forKey: "text"))
        case "questions": self = .questions(id: id, try c.decode([Question].self, forKey: "questions"))
        case "trust": self = .trust(id: id, folder: try c.decode(String.self, forKey: "folder"))
        case let word: throw unknown(word, c, "kind")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: "id")
        switch self {
        case .permission(let p):
            try c.encode("permission", forKey: "kind")
            try p.encode(to: encoder)
        case .plan(_, let text):
            try c.encode("plan", forKey: "kind")
            try c.encode(text, forKey: "text")
        case .questions(_, let questions):
            try c.encode("questions", forKey: "kind")
            try c.encode(questions, forKey: "questions")
        case .trust(_, let folder):
            try c.encode("trust", forKey: "kind")
            try c.encode(folder, forKey: "folder")
        }
    }
}

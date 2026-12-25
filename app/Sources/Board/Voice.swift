/// Turns speech into words. `Ear` does it for real; tests have their own.
protocol Listener: Sendable {
    func start(names: [String]) async -> AsyncStream<Ear.Heard>
    /// Ends the recording and settles the last words.
    func finish() async
    func cancel() async
}

extension Ear: Listener {}

/// Someone is talking to a session.
struct Voice: Equatable {
    enum Stage: Equatable { case starting, downloading(Double), listening, finishing }
    enum Then { case send, edit }

    let id: SessionID
    var stage = Stage.starting
    var settled = "", guess = ""
    /// The last moments of sound, newest last.
    var levels = [Double](repeating: 0, count: 32)
    /// What happens to the words when it ends by itself, or is ended.
    var then = Then.edit

    /// False when nothing changed.
    mutating func take(_ heard: Ear.Heard) -> Bool {
        switch heard {
        case .downloading(let part): if stage != .finishing { stage = .downloading(part) }
        case .listening: if stage != .finishing { stage = .listening }
        case .level(let level): levels = levels.dropFirst() + [level]
        case .words(let settled, let guess): (self.settled, self.guess) = (settled, guess)
        case .done, .failed: return false
        }
        return true
    }

    func words(working: Bool) -> String {
        switch stage {
        case .starting, .listening: working ? "Listening while Claude works" : "Listening"
        case .downloading(let part): "Getting ready to listen, \(Int(part * 100))%"
        case .finishing: "Writing it down"
        }
    }
}

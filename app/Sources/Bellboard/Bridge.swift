import Board
import CEngine
import Foundation
import os

let log = Logger(subsystem: "app.bellboard.Bellboard", category: "app")

/// Called on the engine's own thread, so it stands outside the bridge: inside, Swift would take it for main actor code
/// and stop the app at the first event.
private func heard(_ context: UnsafeMutableRawPointer?, _ json: UnsafePointer<UInt8>?, _ length: Int) {
    guard let context, let json else { return }
    Unmanaged<Mailbox>.fromOpaque(context).takeUnretainedValue().take(Data(bytes: json, count: length))
}

/// Reads JSON where it arrives, so long conversations never hold up the window.
private final class Mailbox: Sendable {
    let events: AsyncStream<Event>.Continuation
    init(_ events: AsyncStream<Event>.Continuation) { self.events = events }

    func take(_ json: Data) {
        do {
            events.yield(try JSONDecoder().decode(Event.self, from: json))
        } catch {
            log.error("reading an event from the engine failed: \(String(describing: error), privacy: .private)")
        }
    }
}

/// The Rust engine. What it says arrives in order on the main actor.
@MainActor
final class Bridge {
    private var engine: UnsafeMutableRawPointer?
    private let mailbox: Mailbox
    let events: AsyncStream<Event>

    init() {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        self.events = events
        mailbox = Mailbox(continuation)
    }

    /// False when the engine could not start.
    func start() -> Bool {
        engine = bb_start(nil, heard, Unmanaged.passUnretained(mailbox).toOpaque())
        return engine != nil
    }

    func send(_ command: Command) {
        guard let engine else { return }
        do {
            let json = try JSONEncoder().encode(command)
            json.withUnsafeBytes { bytes in
                bb_send(engine, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
            }
        } catch {
            log.error("writing a command for the engine failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Ends every session here. Their conversations are kept.
    func stop() {
        guard let engine else { return }
        self.engine = nil
        bb_stop(engine)
        mailbox.events.finish()
    }
}

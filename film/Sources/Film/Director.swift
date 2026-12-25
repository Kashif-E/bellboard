import AppKit
import SwiftUI
@testable import Board
@testable import Buddies

/// Plays the script: moves a pointer that only this window knows about, presses keys, and writes down when.
@MainActor final class Director {
    let model: BoardModel, crew: Pretend, window: FilmWindow
    var notes = Notes()
    private(set) var pointer = CGPoint(x: 900, y: 420)
    /// Everything before this is gone through quickly and not filmed.
    let from: Double
    private(set) var zero = 0.0, quick = true
    private var reached = 0.0, parked = 0.0
    var began: () async throws -> Void = {}
    private(set) var faults: [String] = []

    init(_ model: BoardModel, _ crew: Pretend, _ window: FilmWindow, from: Double) { (self.model, self.crew, self.window, self.from) = (model, crew, window, from) }

    var now: Double { quick ? reached : CACurrentMediaTime() - zero }

    /// Waits for this moment of the film.
    func at(_ time: Double) async throws {
        if quick {
            if time < from { reached = time; return try await Task.sleep(for: .milliseconds(40)) }
            try await Task.sleep(for: .milliseconds(700))
            try await began()
            (quick, zero) = (false, CACurrentMediaTime() - from)
        }
        // Once it is out of the picture, the pointer is over nothing.
        if let last = notes.shown.last, last[1] < min(time, now) - 0.05, parked < last[1] { parked = last[1]; rest() }
        let left = time - now
        if left > 0 { try await Task.sleep(for: .seconds(left), tolerance: .milliseconds(1)) } else if left < -0.12 { print("late by", -left, "at", time) }
    }

    func check(_ holds: Bool, _ what: String) { if !holds { faults.append("\(now.rounded()) s: \(what)"); print("NOT AS PLANNED at", now, what) } }

    // MARK: The pointer

    private func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) -> NSEvent? {
        let height = window.contentView?.bounds.height ?? 0
        return NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
    }

    private func hover(_ point: CGPoint) {
        window.spot = NSPoint(x: point.x, y: (window.contentView?.bounds.height ?? 0) - point.y)
        event(.mouseMoved, point).map { window.contentView?.mouseMoved(with: $0) }
    }

    /// Between the sidebar and the panes, where nothing answers to it.
    private func rest() { hover(CGPoint(x: 276, y: 754)) }

    static func ease(_ x: Double) -> Double { let x = min(max(x, 0), 1); return x * x * x * (x * (6 * x - 15) + 10) }

    /// On its way so that it arrives at `time`.
    func move(to: CGPoint, by time: Double, taking: Double = 0.75, dragging: Bool = false) async throws {
        let from = pointer
        try await at(time - taking)
        let began = now
        notes.moves.append(.init(at: began, for_: taking, from: from, to: to))
        pointer = to
        if !quick {
            while now < began + taking {
                let part = Self.ease((now - began) / taking), point = CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                if dragging { event(.leftMouseDragged, point).map { NSApp.postEvent($0, atStart: false) } } else { hover(point) }
                try await Task.sleep(for: .milliseconds(12))
            }
        } else if dragging {
            for step in 1...8 {
                let point = CGPoint(x: from.x + (to.x - from.x) * Double(step) / 8, y: from.y + (to.y - from.y) * Double(step) / 8)
                event(.leftMouseDragged, point).map { NSApp.postEvent($0, atStart: false) }
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        if dragging { event(.leftMouseDragged, to).map { NSApp.postEvent($0, atStart: false) } } else { hover(to) }
    }

    func press(_ clicks: Int = 1) { event(.leftMouseDown, pointer, clicks: clicks).map { NSApp.postEvent($0, atStart: false) } }
    func release(_ clicks: Int = 1) { event(.leftMouseUp, pointer, clicks: clicks).map { NSApp.postEvent($0, atStart: false) } }

    func click(at time: Double, twice: Bool = false) async throws {
        try await at(time)
        for count in 1...(twice ? 2 : 1) {
            notes.presses.append([now, now + 0.09])
            press(count)
            try await Task.sleep(for: .milliseconds(85))
            release(count)
            if twice, count == 1 { try await Task.sleep(for: .milliseconds(90)) }
        }
        try await Task.sleep(for: .milliseconds(60))
    }

    func show(_ from: Double, _ until: Double) { notes.shown.append([from, until]) }

    // MARK: Keys, words, camera

    func key(_ keys: String, _ words: String, _ action: BoardAction?, at time: Double, for long: Double = 2) async throws {
        notes.caps.append(.init(at: time - 0.14, until: time + long, keys: keys, words: words))
        try await at(time)
        if let action {
            check(model.can(action), "\(words) cannot be done")
            model.perform(action)
        }
    }

    func say(_ words: String, _ from: Double, _ until: Double) { notes.caps.append(.init(at: from, until: until, keys: "", words: words)) }

    func shot(_ at: Double, _ for_: Double, _ x: Double, _ y: Double, _ zoom: Double) { notes.shots.append(.init(at: at, for_: for_, middle: CGPoint(x: x, y: y), zoom: zoom)) }

    // MARK: Where things are

    func pane(_ id: SessionID) -> CGRect {
        guard let frame = model.arrangement.measure(model.stage.size).panes.first(where: { $0.id == id })?.frame else { check(false, "no pane for \(id)"); return .zero }
        return frame.offsetBy(dx: model.stage.minX, dy: model.stage.minY)
    }

    func row(_ id: SessionID) -> CGPoint {
        guard let frame = model.rowFrames[id] else { check(false, "no row for \(id)"); return .zero }
        return CGPoint(x: frame.minX + 110, y: frame.midY)
    }
}

import Foundation
@testable import Board
@testable import Screen

/// Two more sessions, so that all eight buddies are there, and what everyone gets up to on that Thursday.
@MainActor enum Crew {
    static let extra: [(Session, [Item])] = {
        let dog: [Item] = [
            .you(text: "Draw the height lines on the trail map. Every ten metres, thicker every fifty.", files: []),
            .say(text: "The heights come from the survey file. I’ll draw the lines once and keep them, so the map stays quick to move.", live: false),
        ]
        let cat: [Item] = [
            .you(text: "Let me loop four bars while I practise.", files: []),
            .say(text: "Done. Drag across the bars you want and they repeat until you tap them again.", live: false),
        ]
        var one = Pretend.session("trail-map", .dog, .working, "Drawing the height lines", 3)
        var two = Pretend.session("piano-practice", .cat, .ready, "Loops the bars you pick", 31)
        (one.seen, two.seen) = (dog.count, cat.count)
        return [(one, dog), (two, cat)]
    }()

    static func edit(_ crew: Pretend, _ id: SessionID, _ body: (inout Session) -> Void) { crew.change(id, body) }

    static func finish(_ crew: Pretend, _ id: SessionID, _ line: String, unread: Bool) {
        crew.change(id) { ($0.state, $0.ask, $0.line, $0.touched, $0.unread) = (.ready, nil, line, Pretend.at(0), unread) }
    }

    static func step(_ label: String, _ note: String, _ icon: Step.Icon, _ lines: [String] = [], paths: [String] = [], running: Bool = false) -> Step {
        Step(id: label, icon: icon, label: label, note: note, running: running, failed: false, lines: lines, paths: paths)
    }

    /// Claude's own screen, as it would stand after the chime.
    static func screen(_ columns: Int, _ lines: Int) -> Frame {
        typealias Run = Frame.Run
        let clay: UInt32 = 0xC4623F, soft: UInt32 = 0x77787E, good: UInt32 = 0x2E7D46
        let wide = min(columns, 96), bar = String(repeating: "─", count: wide - 2)
        func row(_ runs: (Int, String, UInt32?, Frame.Style)...) -> [Run] { runs.map { Run(at: $0.0, cells: $0.1.count, text: $0.1, ink: $0.2, style: $0.3) } }
        var rows: [[Run]] = [
            [], row((0, "✻", clay, .bold), (2, "Claude Code", nil, .bold)), row((2, "/work/recipe-box", soft, [])), [],
            row((0, ">", soft, []), (2, "And play a soft chime when the timer ends.", soft, [])), [],
            row((0, "●", good, []), (2, "Read", nil, .bold), (6, "(TimerStore.swift)", nil, [])), row((2, "⎿  Read 41 lines", soft, [])), [],
            row((0, "●", good, []), (2, "Update", nil, .bold), (8, "(TimerStore.swift)", nil, [])), row((2, "⎿  Updated with 3 additions", soft, [])), [],
            row((0, "●", good, []), (2, "Bash", nil, .bold), (6, "(swift test)", nil, [])), row((2, "⎿  44 tests passed", soft, [])), [],
            row((0, "●", nil, []), (2, "Done. A soft chime plays when the timer ends, and your next tap stops it.", nil, [])), [],
            row((0, "╭" + bar + "╮", soft, [])), row((0, "│", soft, []), (2, ">", nil, []), (wide - 1, "│", soft, [])), row((0, "╰" + bar + "╯", soft, [])),
            row((2, "? for shortcuts", soft, [])),
        ]
        let at = rows.count - 3
        while rows.count < lines { rows.append([]) }
        return Frame(columns: columns, lines: lines, rows: Array(rows.prefix(lines)), cursor: .init(column: 4, line: at, shape: .block), back: 0)
    }
}

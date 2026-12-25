import AppKit
import SwiftUI
import Testing
@testable import Screen

/// What a frame looks like, drawn off screen.
@MainActor struct PictureTests {
    private func picture(_ frame: Frame, cell: CGFloat = 8, dark: Bool = false, solid: Bool = true, composing: String = "") throws -> NSBitmapImageRep {
        let view = Terminal(cell: cell)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = CGSize(width: CGFloat(frame.columns) * cell, height: CGFloat(frame.lines) * (cell * 2.25).rounded())
        view.frame = CGRect(origin: .zero, size: size)
        view.show(frame)
        if !composing.isEmpty {
            view.setMarkedText(composing, selectedRange: NSRange(location: 0, length: 1), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor((dark ? Palette.dark : .light).page)
        context.fill(CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
        context.translateBy(x: 0, y: size.height * 2)
        context.scaleBy(x: 2, y: -2)
        view.paint(view.bounds, in: context, solid: solid)
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }

    private func save(_ picture: NSBitmapImageRep, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["BELLBOARD_PICTURES"] else { return }
        try #require(picture.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    /// To look at it: BELLBOARD_PICTURES=<folder> swift test --filter PictureTests
    @Test(arguments: [false, true]) func aBusyScreen(dark: Bool) throws {
        try save(picture(.busy(dark: dark), dark: dark), "Terminal-\(dark ? "dark" : "light")")
        try save(picture(.busy(dark: dark), cell: 7, dark: dark, solid: false), "Terminal-small-\(dark ? "dark" : "light")")
    }

    @Test func framesJoinUpWithNoGaps() throws {
        let row = { (text: String) in [Frame.Run(at: 0, cells: 3, text: text, ink: 0x000000, style: .dim)] }
        let picture = try picture(Frame(columns: 3, lines: 4, rows: [row("╭─╮"), row("│ │"), row("├─┤"), row("╰─╯")], cursor: nil, back: 0))
        let ink = { (x: Int, y: Int) in 1 - (picture.colorAt(x: x, y: y)?.redComponent ?? 1) }
        // Down the middle of the left edge, below the curve: one even colour across every row, joints included.
        let down = (28..<112).map { ink(7, $0) }
        #expect(down.allSatisfy { abs($0 - down[0]) < 0.01 } && down[0] > 0.5)
        let across = (8..<40).map { ink($0, 2 * 18 * 2 + 17) }
        #expect(across.allSatisfy { abs($0 - across[0]) < 0.01 } && across[0] > 0.5)
    }

    @Test func lettersKeepToTheirColumns() throws {
        // A line of the same letter repeats exactly every cell, bold or not, and wide ones every two.
        for (text, cells, style) in [("MMMMMM", 1, Frame.Style()), ("MMMMMM", 1, .bold), ("ññññññ", 1, .italic), ("国国国", 2, [])] {
            let picture = try picture(Frame(
                columns: 6, lines: 1, rows: [[.init(at: 0, cells: 6, text: text, ink: 0, style: style)]], cursor: nil, back: 0))
            let step = 16 * cells
            for y in 0..<36 {
                for x in step..<(96 - step) {
                    let (one, two) = (picture.colorAt(x: x, y: y)?.redComponent ?? 0, picture.colorAt(x: x - step, y: y)?.redComponent ?? 0)
                    if abs(one - two) > 0.02 && x >= 2 * step { Issue.record("\(text) drifts at \(x), \(y)"); return }
                }
            }
        }
    }

    @Test func aSymbolFromAnotherFontMovesNothingAfterIt() throws {
        let plain = try picture(Frame(columns: 6, lines: 1, rows: [[.init(at: 0, cells: 6, text: "a  bcd")]], cursor: nil, back: 0))
        let mixed = try picture(Frame(columns: 6, lines: 1, rows: [[.init(at: 0, cells: 6, text: "a国bcd")]], cursor: nil, back: 0))
        for y in 0..<36 {
            for x in 48..<96 { #expect(plain.colorAt(x: x, y: y) == mixed.colorAt(x: x, y: y)) }
        }
    }

    /// These have coloured twins among the emoji, but Claude means plain signs in its own colour.
    @Test(arguments: ["⏺", "⏸", "✔", "☑", "▶"]) func signsKeepTheirPlainForm(sign: String) throws {
        let picture = try picture(Frame(columns: 3, lines: 1, rows: [[.init(at: 0, cells: 1, text: sign, ink: 0x000000)]], cursor: nil, back: 0))
        var dark = 0
        for y in 0..<36 {
            for x in 0..<48 {
                let color = try #require(picture.colorAt(x: x, y: y))
                #expect(abs(color.redComponent - color.blueComponent) < 0.03)
                if color.redComponent < 0.5 { dark += 1 }
            }
        }
        #expect(dark > 20)
    }

    @Test func everyFaceIsItsOwn() throws {
        let styles: [Frame.Style] = [[], .bold, .italic, [.bold, .italic]]
        let pictures = try styles.map { style in
            try picture(Frame(columns: 3, lines: 1, rows: [[.init(at: 0, cells: 3, text: "Rag", style: style)]], cursor: nil, back: 0)).tiffRepresentation
        }
        #expect(Set(pictures).count == 4)
    }

    @Test func aBlockCursorShowsItsLetterInThePagesColour() throws {
        let frame = Frame(columns: 3, lines: 1, rows: [[.init(at: 0, cells: 3, text: "aMa")]], cursor: .init(column: 1, line: 0, shape: .block), back: 0)
        let solid = try picture(frame), hollow = try picture(frame, solid: false)
        let red = { (picture: NSBitmapImageRep, x: Int, y: Int) in picture.colorAt(x: x, y: y)?.redComponent ?? -1 }
        #expect(abs(red(solid, 17, 1) - 0x2b / 255) < 0.01)
        #expect((16..<32).contains { x in (8..<30).contains { red(solid, x, $0) > 0.9 } })
        // Hollow: an edge, and the page inside it.
        #expect(red(hollow, 24, 0) < 0.8 && red(hollow, 24, 4) > 0.95)
    }

    @Test func composedTextIsShownAtTheCursor() throws {
        let frame = Frame(columns: 12, lines: 1, rows: [[.init(at: 0, cells: 2, text: "> ")]], cursor: .init(column: 2, line: 0, shape: .block), back: 0)
        let shown = try picture(frame, composing: "ni hao")
        try save(shown, "Composing")
        #expect((32..<128).contains { x in (0..<36).contains { (shown.colorAt(x: x, y: $0)?.redComponent ?? 1) < 0.5 } })
    }

    @Test func aFullScreenIsDrawnWellInsideAFrame() throws {
        var rows = Frame.busy(dark: true).rows
        while rows.count < 60 { rows += rows.prefix(60 - rows.count) }
        let wide = rows.map { row in row + row.map { Frame.Run(at: $0.at + 110, cells: $0.cells, text: $0.text, ink: $0.ink, paper: $0.paper, style: $0.style) } }
        let frame = Frame(columns: 220, lines: 60, rows: wide, cursor: nil, back: 0)
        let painter = Painter(cell: 8)
        let context = try #require(CGContext(
            data: nil, width: 3520, height: 2160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let draw = { for (line, row) in frame.rows.enumerated() { painter.draw(row, line: line, in: context, .dark) } }
        draw()
        let took = ContinuousClock().measure { for _ in 0..<10 { draw() } } / 10
        print("a whole 220 by 60 screen takes \(took)")
        #expect(took < .milliseconds(60))
    }
}

extension Frame {
    /// A busy moment in Claude Code, with a bit of everything it draws.
    static func busy(dark: Bool) -> Frame {
        let orange: UInt32 = 0xD97757, grey: UInt32 = dark ? 0x999999 : 0x666666, green: UInt32 = dark ? 0x4EBA65 : 0x2C7A39
        let blue: UInt32 = dark ? 0xB1B9F9 : 0x5769F7, red: UInt32 = dark ? 0xFF6B80 : 0xAB2B3F
        let added: UInt32 = dark ? 0x225C2B : 0x69DB7C, removed: UInt32 = dark ? 0x7A2936 : 0xFFA8B4, band: UInt32 = dark ? 0x373737 : 0xF0F0F0
        typealias Piece = (String, UInt32?, UInt32?, Style)
        func line(_ pieces: Piece...) -> [Run] {
            var at = 0
            return pieces.map { text, ink, paper, style in
                let cells = text.reduce(0) { $0 + $1.cells }
                defer { at += cells }
                return Run(at: at, cells: cells, text: text, ink: ink, paper: paper, style: style)
            }
        }
        let rule = String(repeating: "─", count: 74)
        let rows: [[Run]] = [
            line(("╭─── ", orange, nil, []), ("Claude Code", orange, nil, .bold), (" ───────────────────────────────────────────────────╮", orange, nil, [])),
            line(("│", orange, nil, []), ("   ▐▛███▜▌   ", orange, nil, []), ("Opus 5.6", nil, nil, .bold), (" · ~/work/tide-tables", nil, nil, .dim), (String(repeating: " ", count: 25), nil, nil, []), ("│", orange, nil, [])),
            line(("│", orange, nil, []), ("  ▝▜█████▛▘  ", orange, nil, []), ("/help for help, ", nil, nil, .dim), ("https://claude.com/code", blue, nil, .underline), (String(repeating: " ", count: 15), nil, nil, []), ("│", orange, nil, [])),
            line(("╰" + String(repeating: "─", count: 67) + "╯", orange, nil, [])),
            [],
            line(("❯ ", grey, band, []), ("Why is 潮汐表 slow for Falmouth? 👍 naïve café", nil, band, []), (String(repeating: " ", count: 26), nil, band, [])),
            [],
            line(("⏺", nil, nil, []), (" The list reads every harbour each time it is drawn. ", nil, nil, []), ("TideStore.load()", blue, nil, [])),
            line(("  is called from the ", nil, nil, []), ("row", nil, nil, .italic), (", so 412 rows read 412 files. ", nil, nil, []), ("Not good", nil, nil, [.bold, .italic]), (" old", nil, nil, .strike)),
            [],
            line(("⏺", green, nil, []), (" Update", nil, nil, .bold), ("(Sources/TideList.swift)", nil, nil, [])),
            line(("  ⎿  Added 2 lines, removed 1 line", nil, nil, [])),
            line(("      18 ", grey, nil, []), ("  struct TideList: View {", nil, nil, [])),
            line(("      19 - ", nil, removed, []), ("    let tides = TideStore.load()", nil, removed, []), (String(repeating: " ", count: 31), nil, removed, [])),
            line(("      19 + ", nil, added, []), ("    @State private var tides: [Tide] = []", nil, added, []), (String(repeating: " ", count: 22), nil, added, [])),
            line(("      20 + ", nil, added, []), ("    // read once, à côté du 港", nil, added, []), (String(repeating: " ", count: 33), nil, added, [])),
            [],
            line(("⏺", red, nil, []), (" Bash", nil, nil, .bold), ("(swift test --filter TideListTests)", nil, nil, [])),
            line(("  ⎿  ", nil, nil, .dim), ("✘ 1 failed", red, nil, []), (", ", nil, nil, []), ("✔ 11 passed", green, nil, []), (" … +14 lines (ctrl+o to expand)", nil, nil, .dim)),
            line(("     ┌──────────┬───────┐  ░░▒▒▓▓██ ▁▂▃▄▅▆▇█ ▏▎▍▌▋▊▉   ┏━┳━┓", nil, nil, [])),
            line(("     │ harbour  │  time │  ☐ todo ☒ done ⚠️ care ⚡ → ← ┣━╋━┫", nil, nil, [])),
            line(("     └──────────┴───────┘  ● ○ ◐ ✓ ✗ ★ ∴ ≥ … “quoted”  ┗━┻━┛", nil, nil, [])),
            [],
            line(("✻", orange, nil, []), (" Pondering… ", orange, nil, []), ("(1m 12s · ↓ 2.4k tokens · esc to interrupt)", nil, nil, .dim)),
            [],
            line((rule, grey, nil, [])),
            line(("❯ ", nil, nil, []), ("run them ", nil, nil, []), ("again please", nil, nil, .selected)),
            line((rule, grey, nil, [])),
            line(("  ⏵⏵ accept edits on", 0xAF87FF, nil, []), (" (shift+tab to cycle)", nil, nil, .dim)),
        ]
        return Frame(columns: 76, lines: rows.count, rows: rows, cursor: .init(column: 23, line: 26, shape: .block), back: 0)
    }
}

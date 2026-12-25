import AppKit

/// What is written on one line, cell by cell, and what can be made of it.
struct Written {
    /// The first cell of a wide letter holds it; the second is empty.
    private(set) var cells: [Character?]

    init(_ row: [Frame.Run], columns: Int) {
        cells = Array(repeating: " ", count: max(columns, 0))
        for run in row {
            for letter in run.letters {
                for column in letter.column..<letter.column + letter.cells where cells.indices.contains(column) {
                    cells[column] = column == letter.column ? letter.text : nil
                }
            }
        }
    }

    var text: String { String(cells.compactMap(\.self)) }

    /// The web address at a column, and the columns it covers.
    func link(at column: Int) -> (url: URL, columns: Range<Int>)? {
        let ends = { (cell: Character?) in cell.map { $0.isWhitespace || "\"'<>`│|".contains($0) } ?? false }
        guard cells.indices.contains(column), !ends(cells[column]) else { return nil }
        var from = (cells[..<column].lastIndex(where: ends) ?? -1) + 1
        var to = cells[column...].firstIndex(where: ends) ?? cells.endIndex
        guard let start = (from..<to).first(where: { String(cells[$0..<to].compactMap(\.self)).hasPrefix("http") }) else { return nil }
        from = start
        while to > from, let last = cells[to - 1], ".,)];:!?".contains(last) { to -= 1 }
        guard (from..<to).contains(column), let url = Self.openable(String(cells[from..<to].compactMap(\.self))) else { return nil }
        return (url, from..<to)
    }

    /// Only web addresses open. A session's output can come from anywhere, and other kinds of link can launch apps.
    static func openable(_ address: String) -> URL? {
        guard address.hasPrefix("https://") || address.hasPrefix("http://"),
              let url = URL(string: address), url.host()?.isEmpty == false else { return nil }
        return url
    }
}

extension Frame.Run {
    struct Letter: Equatable {
        var text: Character
        var column: Int
        var cells: Int
    }

    /// Where each letter stands.
    var letters: [Letter] {
        let letters = Array(text)
        var column = at
        return letters.map { text in
            let cells = letters.count == 1 ? cells : text.cells
            defer { column += cells }
            return Letter(text: text, column: column, cells: cells)
        }
    }
}

extension Character {
    /// Columns it takes in a terminal, which counts each code point by itself.
    var cells: Int { isASCII ? 1 : max(unicodeScalars.reduce(0) { $0 + $1.cells }, 1) }
}

extension Unicode.Scalar {
    fileprivate var cells: Int {
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        switch value {
        case 0x1160...0x11FF: return 0
        // Halves of flags.
        case 0x1F1E6...0x1F1FF: return 1
        case 0x1100...0x115F, 0x2329...0x232A, 0x2E80...0x303E, 0x3041...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3,
             0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF01...0xFF60, 0xFFE0...0xFFE6, 0x16FE0...0x18DFF,
             0x1AFF0...0x1B2FF, 0x1F200...0x1F265, 0x20000...0x3FFFD: return 2
        default: return properties.isEmojiPresentation ? 2 : 1
        }
    }
}

/// What a paste or a drop puts in.
enum Pasted: Equatable {
    case text(String)
    /// Claude Code reads a copied picture itself when it sees Control-V.
    case picture

    @MainActor init?(_ board: NSPasteboard) {
        if let paths = Self.paths(on: board) {
            self = .text(paths.map { Self.quoted($0) + " " }.joined())
        } else if let text = board.string(forType: .string), !text.isEmpty {
            self = .text(text)
        } else if board.canReadObject(forClasses: [NSImage.self]) {
            self = .picture
        } else {
            return nil
        }
    }

    @MainActor static func paths(on board: NSPasteboard) -> [String]? {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? nil : urls.map { $0.path(percentEncoded: false) }
    }

    /// As a shell would need it.
    static func quoted(_ path: String) -> String {
        let safe = path.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || "/._-+@%:,~".unicodeScalars.contains($0) }
        return safe ? path : "'" + path.replacing("'", with: "'\\''") + "'"
    }
}

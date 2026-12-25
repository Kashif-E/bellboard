/// Claude's own screen as the engine sends it. Mirrors `Screen` in engine/src/protocol.rs.
public struct Frame: Codable, Equatable, Sendable {
    public var columns: Int
    public var lines: Int
    public var rows: [[Run]]
    public var cursor: Cursor?
    /// Scrolled back this many lines.
    public var back: Int

    public init(columns: Int, lines: Int, rows: [[Run]], cursor: Cursor?, back: Int) {
        (self.columns, self.lines, self.rows, self.cursor, self.back) = (columns, lines, rows, cursor, back)
    }

    /// Neighbouring cells that look the same.
    public struct Run: Codable, Equatable, Sendable {
        public var at: Int
        /// Columns covered: two for each wide character.
        public var cells: Int
        public var text: String
        /// 0xRRGGBB. Nil is the theme's own.
        public var ink: UInt32?
        public var paper: UInt32?
        public var style: Style

        public init(at: Int, cells: Int, text: String, ink: UInt32? = nil, paper: UInt32? = nil, style: Style = []) {
            (self.at, self.cells, self.text) = (at, cells, text)
            (self.ink, self.paper, self.style) = (ink, paper, style)
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            at = try c.decode(Int.self, forKey: .at)
            cells = try c.decode(Int.self, forKey: .cells)
            text = try c.decode(String.self, forKey: .text)
            ink = try c.decodeIfPresent(UInt32.self, forKey: .ink)
            paper = try c.decodeIfPresent(UInt32.self, forKey: .paper)
            style = try c.decodeIfPresent(Style.self, forKey: .style) ?? []
        }
    }

    public struct Style: OptionSet, Codable, Equatable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1), italic = Style(rawValue: 2), underline = Style(rawValue: 4)
        public static let strike = Style(rawValue: 8), dim = Style(rawValue: 16), selected = Style(rawValue: 32)
    }

    public struct Cursor: Codable, Equatable, Sendable {
        public enum Shape: String, Codable, Sendable { case block, beam, underline }
        public var column: Int
        public var line: Int
        public var shape: Shape
        public init(column: Int, line: Int, shape: Shape) { (self.column, self.line, self.shape) = (column, line, shape) }
    }
}

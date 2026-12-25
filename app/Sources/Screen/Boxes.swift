import CoreGraphics

/// Lines and blocks drawn as shapes instead of letters, so frames join up with no gaps between rows.
enum Box: Equatable {
    /// How far a line reaches from the cell's centre: 0 not at all, 1 light, 2 heavy.
    case arms(up: Int, right: Int, down: Int, left: Int)
    /// A rounded corner: does the curve go down (or up), and right (or left)?
    case corner(down: Bool, right: Bool)
    /// Filled parts of the cell as fractions, and how solid the fill is.
    case blocks([CGRect], solid: CGFloat)

    init?(_ letter: Character) {
        guard let scalar = letter.unicodeScalars.first, (0x2500...0x259F).contains(scalar.value) else { return nil }
        guard let box = Self.arms(letter) ?? Self.corner(letter) ?? Self.block(letter, scalar.value) else { return nil }
        self = box
    }

    var solid: CGFloat { if case .blocks(_, let solid) = self { solid } else { 1 } }

    private static func arms(_ letter: Character) -> Box? {
        let (up, right, down, left): (Int, Int, Int, Int)
        switch letter {
        case "─": (up, right, down, left) = (0, 1, 0, 1)
        case "━": (up, right, down, left) = (0, 2, 0, 2)
        case "│": (up, right, down, left) = (1, 0, 1, 0)
        case "┃": (up, right, down, left) = (2, 0, 2, 0)
        case "┌": (up, right, down, left) = (0, 1, 1, 0)
        case "┐": (up, right, down, left) = (0, 0, 1, 1)
        case "└": (up, right, down, left) = (1, 1, 0, 0)
        case "┘": (up, right, down, left) = (1, 0, 0, 1)
        case "├": (up, right, down, left) = (1, 1, 1, 0)
        case "┤": (up, right, down, left) = (1, 0, 1, 1)
        case "┬": (up, right, down, left) = (0, 1, 1, 1)
        case "┴": (up, right, down, left) = (1, 1, 0, 1)
        case "┼": (up, right, down, left) = (1, 1, 1, 1)
        case "┏": (up, right, down, left) = (0, 2, 2, 0)
        case "┓": (up, right, down, left) = (0, 0, 2, 2)
        case "┗": (up, right, down, left) = (2, 2, 0, 0)
        case "┛": (up, right, down, left) = (2, 0, 0, 2)
        case "┣": (up, right, down, left) = (2, 2, 2, 0)
        case "┫": (up, right, down, left) = (2, 0, 2, 2)
        case "┳": (up, right, down, left) = (0, 2, 2, 2)
        case "┻": (up, right, down, left) = (2, 2, 0, 2)
        case "╋": (up, right, down, left) = (2, 2, 2, 2)
        case "╴": (up, right, down, left) = (0, 0, 0, 1)
        case "╵": (up, right, down, left) = (1, 0, 0, 0)
        case "╶": (up, right, down, left) = (0, 1, 0, 0)
        case "╷": (up, right, down, left) = (0, 0, 1, 0)
        default: return nil
        }
        return .arms(up: up, right: right, down: down, left: left)
    }

    private static func corner(_ letter: Character) -> Box? {
        switch letter {
        case "╭": .corner(down: true, right: true)
        case "╮": .corner(down: true, right: false)
        case "╰": .corner(down: false, right: true)
        case "╯": .corner(down: false, right: false)
        default: nil
        }
    }

    private static func block(_ letter: Character, _ value: UInt32) -> Box? {
        func part(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        let whole = part(0, 0, 1, 1), upper = part(0, 0, 1, 0.5), lower = part(0, 0.5, 1, 0.5)
        let upperLeft = part(0, 0, 0.5, 0.5), upperRight = part(0.5, 0, 0.5, 0.5)
        let lowerLeft = part(0, 0.5, 0.5, 0.5), lowerRight = part(0.5, 0.5, 0.5, 0.5)
        let parts: [CGRect]
        switch letter {
        case "▀": parts = [upper]
        case "▁"..."█":
            let height = CGFloat(value - 0x2580) / 8
            parts = [part(0, 1 - height, 1, height)]
        case "▉"..."▏": parts = [part(0, 0, CGFloat(0x2590 - value) / 8, 1)]
        case "▐": parts = [part(0.5, 0, 0.5, 1)]
        case "░": return .blocks([whole], solid: 0.25)
        case "▒": return .blocks([whole], solid: 0.5)
        case "▓": return .blocks([whole], solid: 0.75)
        case "▔": parts = [part(0, 0, 1, 0.125)]
        case "▕": parts = [part(0.875, 0, 0.125, 1)]
        case "▖": parts = [lowerLeft]
        case "▗": parts = [lowerRight]
        case "▘": parts = [upperLeft]
        case "▙": parts = [upperLeft, lower]
        case "▚": parts = [upperLeft, lowerRight]
        case "▛": parts = [upper, lowerLeft]
        case "▜": parts = [upper, lowerRight]
        case "▝": parts = [upperRight]
        case "▞": parts = [upperRight, lowerLeft]
        case "▟": parts = [upperRight, lower]
        default: return nil
        }
        return .blocks(parts, solid: 1)
    }

    /// Adds this box to what is filled, in one go, so see-through colours do not darken where parts meet.
    func add(to path: CGMutablePath, in cell: CGRect) {
        let (w, h) = (cell.width, cell.height)
        let light = max((w / 8).rounded(), 1)
        // The centre, on a whole point.
        let (x, y) = (cell.minX + ((w - light) / 2).rounded(.down), cell.minY + ((h - light) / 2).rounded(.down))
        switch self {
        case .blocks(let parts, _):
            for part in parts {
                path.addRect(CGRect(
                    x: cell.minX + part.minX * w, y: cell.minY + part.minY * h, width: part.width * w, height: part.height * h))
            }
        case .arms(let up, let right, let down, let left):
            let thick = { (weight: Int) in light * CGFloat(weight) }
            if left > 0 { path.addRect(CGRect(x: cell.minX, y: y, width: x + light - cell.minX, height: thick(left))) }
            if right > 0 { path.addRect(CGRect(x: x, y: y, width: cell.maxX - x, height: thick(right))) }
            if up > 0 { path.addRect(CGRect(x: x, y: cell.minY, width: thick(up), height: y + light - cell.minY)) }
            if down > 0 { path.addRect(CGRect(x: x, y: y, width: thick(down), height: cell.maxY - y)) }
        case .corner(let down, let right):
            let middle = CGPoint(x: x + light / 2, y: y + light / 2)
            let line = CGMutablePath()
            line.move(to: CGPoint(x: middle.x, y: down ? cell.maxY : cell.minY))
            let end = CGPoint(x: right ? cell.maxX : cell.minX, y: middle.y)
            line.addArc(tangent1End: middle, tangent2End: end, radius: min(w, h) / 2 * 0.95)
            line.addLine(to: end)
            path.addPath(line.copy(strokingWithWidth: light, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
        }
    }
}

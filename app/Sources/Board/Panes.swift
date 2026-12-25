import CoreGraphics

/// How sessions share the window: a tree of rows and columns, with no drawing in it.
public struct Panes: Equatable, Sendable {
    public enum Side: CaseIterable, Sendable {
        case left, right, above, below

        var across: Bool { self == .left || self == .right }
        var first: Bool { self == .left || self == .above }
    }

    /// Where a dragged session would land on the pane under the pointer.
    public enum Zone: Equatable, Sendable {
        case beside(Side)
        /// Takes the pane's place; if both are on show they trade places.
        case swap

        /// `u` and `v` run from 0 to 1 across and down the pane.
        public init(u: CGFloat, v: CGFloat) {
            let middle: ClosedRange<CGFloat> = 0.3...0.7
            guard !middle.contains(u) || !middle.contains(v) else { self = .swap; return }
            let edges: [(CGFloat, Side)] = [(u, .left), (1 - u, .right), (v, .above), (1 - v, .below)]
            self = .beside(edges.min { $0.0 < $1.0 }?.1 ?? .right)
        }
    }

    public struct Part: Equatable, Sendable {
        /// Of the whole row or column, which adds up to 1.
        public var share: CGFloat
        public var node: Node

        public init(_ share: CGFloat, _ node: Node) { (self.share, self.node) = (share, node) }
    }

    public indirect enum Node: Equatable, Sendable {
        case pane(SessionID)
        /// Side by side.
        case row([Part])
        /// One above the other.
        case column([Part])
    }

    /// A line between two panes that can be dragged.
    public struct Divider: Equatable, Sendable {
        /// The way down the tree to the row or column it belongs to.
        public var path: [Int]
        /// It sits after this part.
        public var index: Int
        /// It parts neighbours in a row, so it stands upright and moves sideways.
        public var across: Bool
        public var line: CGRect
        /// The span of the whole row or column, which a dragged position is measured against.
        public var start: CGFloat
        public var length: CGFloat
    }

    public struct Pane: Equatable, Identifiable, Sendable {
        public var id: SessionID
        public var frame: CGRect
    }

    public var root: Node?

    public init(_ root: Node? = nil) { self.root = root }

    /// Room for a header, a message box and a few lines between them.
    public static let readable = CGSize(width: 360, height: 320)

    /// Room for a name and the last thing that matters. Nothing is laid out smaller.
    public static let glance = CGSize(width: 240, height: 150)

    /// Too small for a conversation: the header, a question and the message box would leave nothing between them.
    public static func isSmall(_ size: CGSize) -> Bool { size.width < 300 || size.height < 300 }

    /// Below this a small pane's message box would take the room of what is said.
    public static func hasBox(_ size: CGSize) -> Bool { size.height >= 240 }

    /// Half of it still says something.
    public static func splits(_ size: CGSize, _ side: Side) -> Bool { side.across ? size.width >= 2 * glance.width : size.height >= 2 * glance.height }

    /// How many fit at once when each has at least this much room.
    public static func most(in size: CGSize, each: CGSize = readable) -> Int {
        max(Int(size.width / each.width), 1) * max(Int(size.height / each.height), 1)
    }

    /// Everything at once, in rows. Panes stay wide before they become many to a row, because Claude writes in lines.
    public static func grid(_ ids: [SessionID], in size: CGSize) -> Panes {
        guard !ids.isEmpty else { return Panes() }
        let short = { (columns: Int) -> Int in
            let rows = (ids.count + columns - 1) / columns
            let pane = CGSize(width: max(size.width, 1) / CGFloat(columns), height: max(size.height, 1) / CGFloat(rows))
            let fits = { (least: CGSize) in pane.width >= least.width && pane.height >= least.height }
            // Any arrangement that can be read comes before one that cannot, and that before one that says nothing.
            let worse = fits(readable) ? 0 : !isSmall(pane) ? 1 : fits(glance) ? 2 : 3
            // About 90 letters by 24 lines is a comfortable session, and 45 by 6 a comfortable glance.
            let good = worse < 2 ? CGSize(width: 720, height: 440) : CGSize(width: 320, height: 240)
            return Int(max(good.width / pane.width, 1) * max(good.height / pane.height, 1) * 1000) + worse * 1_000_000
        }
        let columns = (1...ids.count).min { short($0) < short($1) } ?? 1
        let count = (ids.count + columns - 1) / columns
        // The first rows have one more when it does not come out even.
        let rows = (0..<count).map { row in
            let each = ids.count / count, more = ids.count % count, from = row * each + min(row, more)
            return line(ids[from..<from + each + (row < more ? 1 : 0)].map(Node.pane), across: true)
        }
        return Panes(line(rows, across: false))
    }

    /// Up to four, the first one first: side by side, one large beside two, or two by two.
    public static func atOnce(_ ids: [SessionID]) -> Panes {
        let all = ids.map(Node.pane)
        guard all.count > 2 else { return Panes(all.isEmpty ? nil : line(all, across: true)) }
        guard all.count > 3 else { return Panes(line([all[0], line(Array(all[1...]), across: false)], across: true)) }
        return Panes(line([line(Array(all[..<2]), across: true), line(Array(all[2...]), across: true)], across: false))
    }

    /// The same room for each. One alone needs no row.
    private static func line(_ nodes: [Node], across: Bool) -> Node {
        let parts = nodes.map { Part(1 / CGFloat(nodes.count), $0) }
        return nodes.count == 1 ? nodes[0] : across ? .row(parts) : .column(parts)
    }

    /// Reading order.
    public var ids: [SessionID] { root?.ids ?? [] }

    public func contains(_ id: SessionID) -> Bool { ids.contains(id) }

    public mutating func remove(_ id: SessionID) { root = root?.without(id) }

    /// Puts a session beside another, moving it there if it is already on show.
    public mutating func place(_ id: SessionID, _ side: Side, of target: SessionID) {
        guard id != target else { return }
        remove(id)
        if root?.insert(id, side, of: target) != true { root = .pane(id) }
    }

    /// Shows a session where another one was. If both are on show, they trade places.
    public mutating func swap(_ target: SessionID, for id: SessionID) {
        guard let root else { self.root = .pane(id); return }
        self.root = root.renamed { $0 == target ? id : $0 == id ? target : $0 }
    }

    public func measure(_ size: CGSize) -> (panes: [Pane], dividers: [Divider]) {
        var panes: [Pane] = [], dividers: [Divider] = []
        root?.measure(CGRect(origin: .zero, size: size), [], &panes, &dividers)
        return (panes, dividers)
    }

    /// Smaller than this, a pane cannot be read or written in.
    public static let least = CGSize(width: 300, height: 190)

    /// Moves a divider to a place along its row or column, from 0 to 1. `length` is how long that is in points.
    public mutating func drag(_ path: [Int], _ index: Int, to place: CGFloat, in length: CGFloat? = nil) {
        let across = divides(path)
        root?.change(path[...]) { parts in
            guard parts.indices.contains(index), parts.indices.contains(index + 1) else { return }
            let before = parts[..<index].reduce(0) { $0 + $1.share }
            let both = parts[index].share + parts[index + 1].share
            var (least, other) = (min(0.12, both / 2), min(0.12, both / 2))
            if let length, let across {
                (least, other) = (parts[index].node.least(across) / length, parts[index + 1].node.least(across) / length)
                // Among many panes there is less to share out.
                if least + other > both {
                    (least, other) = (parts[index].node.least(across, Self.glance) / length, parts[index + 1].node.least(across, Self.glance) / length)
                }
                if least + other > both { (least, other) = (both * least / (least + other), both * other / (least + other)) }
            }
            parts[index].share = min(max(place - before, least), both - other)
            parts[index + 1].share = both - parts[index].share
        }
    }

    /// Whether the row or column at the end of this path is a row.
    private func divides(_ path: [Int]) -> Bool? {
        var node = root
        for step in path { node = node?.line.flatMap { $0.parts.indices.contains(step) ? $0.parts[step].node : nil } }
        return node?.line?.across
    }

    public mutating func evenOut(_ path: [Int]) {
        root?.change(path[...]) { parts in
            for i in parts.indices { parts[i].share = 1 / CGFloat(parts.count) }
        }
    }

    /// The pane you would reach by moving that way, preferring the one most in line.
    public func neighbour(of id: SessionID, _ side: Side) -> SessionID? {
        let panes = measure(CGSize(width: 1000, height: 1000)).panes
        guard let from = panes.first(where: { $0.id == id })?.frame else { return nil }
        let far = { (to: CGRect) -> CGFloat? in
            let gap = switch side {
            case .left: from.minX - to.maxX
            case .right: to.minX - from.maxX
            case .above: from.minY - to.maxY
            case .below: to.minY - from.maxY
            }
            let shared = side.across
                ? min(from.maxY, to.maxY) - max(from.minY, to.minY)
                : min(from.maxX, to.maxX) - max(from.minX, to.minX)
            return gap >= -1 && shared > 1 ? gap * 10 - shared : nil
        }
        return panes.filter { $0.id != id }
            .compactMap { pane in far(pane.frame).map { (pane.id, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    /// Only the panes that still have a session.
    public func keeping(_ keep: (SessionID) -> Bool) -> Panes {
        ids.filter { !keep($0) }.reduce(into: self) { $0.remove($1) }
    }
}

extension Panes.Node {
    private static func split(_ across: Bool, _ parts: [Panes.Part]) -> Self { across ? .row(parts) : .column(parts) }

    /// The room it needs, side to side or top to bottom.
    fileprivate func least(_ across: Bool, _ pane: CGSize = Panes.least) -> CGFloat {
        guard let line else { return across ? pane.width : pane.height }
        let each = line.parts.map { $0.node.least(across, pane) }
        return line.across == across ? each.reduce(0, +) : each.max() ?? 0
    }

    fileprivate var line: (across: Bool, parts: [Panes.Part])? {
        switch self {
        case .pane: nil
        case .row(let parts): (true, parts)
        case .column(let parts): (false, parts)
        }
    }

    var ids: [SessionID] {
        if case .pane(let id) = self { return [id] }
        return line?.parts.flatMap(\.node.ids) ?? []
    }

    mutating func insert(_ id: SessionID, _ side: Panes.Side, of target: SessionID) -> Bool {
        if self == .pane(target) {
            let pair = [Panes.Part(0.5, self), Panes.Part(0.5, .pane(id))]
            self = .split(side.across, side.first ? pair.reversed() : pair)
            return true
        }
        guard case (let across, var parts)? = line else { return false }
        // Already going the right way: join the line instead of nesting inside it.
        if across == side.across, let at = parts.firstIndex(where: { $0.node == .pane(target) }) {
            parts[at].share /= 2
            parts.insert(Panes.Part(parts[at].share, .pane(id)), at: side.first ? at : at + 1)
        } else {
            guard let at = parts.firstIndex(where: { $0.node.ids.contains(target) }),
                  parts[at].node.insert(id, side, of: target) else { return false }
        }
        self = .split(across, parts)
        return true
    }

    func without(_ id: SessionID) -> Self? {
        guard let (across, parts) = line else { return self == .pane(id) ? nil : self }
        var left = parts.flatMap { part -> [Panes.Part] in
            guard let node = part.node.without(id) else { return [] }
            // A row that has come to sit directly in a row becomes part of it.
            if let inner = node.line, inner.across == across {
                return inner.parts.map { Panes.Part($0.share * part.share, $0.node) }
            }
            return [Panes.Part(part.share, node)]
        }
        guard left.count > 1 else { return left.first?.node }
        let whole = left.reduce(0) { $0 + $1.share }
        for i in left.indices { left[i].share /= whole }
        return .split(across, left)
    }

    func renamed(_ name: (SessionID) -> SessionID) -> Self {
        if case .pane(let id) = self { return .pane(name(id)) }
        guard let (across, parts) = line else { return self }
        return .split(across, parts.map { Panes.Part($0.share, $0.node.renamed(name)) })
    }

    /// Changes the row or column at the end of a path. A stale path from before a pane closed does nothing.
    mutating func change(_ path: ArraySlice<Int>, _ body: (inout [Panes.Part]) -> Void) {
        guard case (let across, var parts)? = line else { return }
        if let next = path.first {
            guard parts.indices.contains(next) else { return }
            parts[next].node.change(path.dropFirst(), body)
        } else {
            body(&parts)
        }
        self = .split(across, parts)
    }

    func measure(_ area: CGRect, _ path: [Int], _ panes: inout [Panes.Pane], _ dividers: inout [Panes.Divider]) {
        if case .pane(let id) = self { panes.append(.init(id: id, frame: area)) }
        guard let (across, parts) = line else { return }
        let (start, length) = across ? (area.minX, area.width) : (area.minY, area.height)
        var (done, from) = (CGFloat(0), start)
        for (index, part) in parts.enumerated() {
            done += part.share
            let last = index + 1 == parts.count
            // Edges land on whole points, so text in every pane stays sharp.
            let to = last ? start + length : (start + length * done).rounded()
            let own = across
                ? CGRect(x: from, y: area.minY, width: to - from, height: area.height)
                : CGRect(x: area.minX, y: from, width: area.width, height: to - from)
            part.node.measure(own, path + [index], &panes, &dividers)
            if !last {
                let line = across
                    ? CGRect(x: to, y: area.minY, width: 0, height: area.height)
                    : CGRect(x: area.minX, y: to, width: area.width, height: 0)
                dividers.append(.init(path: path, index: index, across: across, line: line, start: start, length: length))
            }
            from = to
        }
    }
}

// Written as {"row":[[0.5,{"pane":"a"}],[0.5,{"pane":"b"}]]}, the way the old app did.

extension Panes: Codable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        root = c.decodeNil() ? nil : try c.decode(Node.self)
        guard Set(ids).count == ids.count else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "a session is shown twice")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(root)
    }
}

extension Panes.Node: Codable {
    private enum Word: String, CodingKey { case pane, row, column }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Word.self)
        func parts(_ word: Word) throws -> [Panes.Part]? {
            guard let parts = try c.decodeIfPresent([Panes.Part].self, forKey: word) else { return nil }
            guard parts.count > 1, parts.allSatisfy({ $0.share > 0 && $0.share < 1 }) else {
                throw DecodingError.dataCorruptedError(forKey: word, in: c, debugDescription: "the shares make no sense")
            }
            return parts
        }
        if let row = try parts(.row) { self = .row(row) }
        else if let column = try parts(.column) { self = .column(column) }
        else { self = .pane(try c.decode(SessionID.self, forKey: .pane)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Word.self)
        switch self {
        case .pane(let id): try c.encode(id, forKey: .pane)
        case .row(let parts): try c.encode(parts, forKey: .row)
        case .column(let parts): try c.encode(parts, forKey: .column)
        }
    }
}

extension Panes.Part: Codable {
    public init(from decoder: any Decoder) throws {
        var c = try decoder.unkeyedContainer()
        self.init(try c.decode(CGFloat.self), try c.decode(Panes.Node.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(share)
        try c.encode(node)
    }
}

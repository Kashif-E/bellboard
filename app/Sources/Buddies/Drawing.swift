/// What a pixel is made of. The letters are the ones in design/cast.js.
enum Ink: Character {
    case fur = "F", shade = "f", pale = "p", outline = "o", coat = "U", fold = "u", hem = "O"
    case eye = "E", glint = "W", mouth = "N", blush = "i", tongue = "r", lamp = "C"
    case laptop = "G", metal = "g", band = "K", cup = "k", snore = "Z"
}

/// Buddies are 24 pixels across and 28 down.
struct Pixels: Equatable {
    static let width = 24, height = 28
    private var cells = [Ink?](repeating: nil, count: width * height)

    subscript(x: Int, y: Int) -> Ink? {
        get { Self.holds(x, y) ? cells[y * Self.width + x] : nil }
        set { if Self.holds(x, y) { cells[y * Self.width + x] = newValue } }
    }

    private static func holds(_ x: Int, _ y: Int) -> Bool { (0..<width).contains(x) && (0..<height).contains(y) }

    mutating func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ink: Ink?) {
        for j in y..<y + h { for i in x..<x + w { self[i, j] = ink } }
    }

    /// The same box on the left and, mirrored, on the right.
    mutating func both(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ink: Ink) {
        box(x, y, w, h, ink)
        box(Self.width - x - w, y, w, h, ink)
    }

    mutating func oval(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ ink: Ink) {
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let (dx, dy) = ((Double(x) - cx) / rx, (Double(y) - cy) / ry)
                if dx * dx + dy * dy <= 1 { self[x, y] = ink }
            }
        }
    }

    /// Each part is its own layer with its own darker edge, so parts stay readable where they overlap.
    /// - open: feet at the very bottom get no line under them.
    mutating func add(edge: Ink?, open: Bool = false, _ draw: (inout Pixels) -> Void) {
        var part = Pixels()
        draw(&part)
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                guard let ink = part[x, y] else { continue }
                let below = part[x, y + 1] != nil || (open && y == Self.height - 1)
                let inside = below && part[x - 1, y] != nil && part[x + 1, y] != nil && part[x, y - 1] != nil
                self[x, y] = inside ? ink : edge ?? ink
            }
        }
    }

    /// One row lower, losing the last.
    mutating func sink() {
        cells = [Ink?](repeating: nil, count: Self.width) + cells.dropLast(Self.width)
    }
}

/// One buddy in one moment. A line for line port of `draw` in design/cast.js.
struct Drawing {
    private let buddy: Buddy, act: Act, tick: Int, closed: Bool
    /// Smiling with closed eyes. A bust cheers with its face only.
    private let happy: Bool
    private var out = Pixels()
    /// How far the head has moved down.
    private let nod: Int

    static func pixels(_ buddy: Buddy, _ act: Act, tick: Int, bust: Bool, closed: Bool) -> Pixels {
        // Head and shoulders: only a wave shows a hand, because that one means "I need you".
        let quiet = bust && (act == .work || act == .cheer)
        var drawing = Drawing(buddy, quiet ? .rest : act, tick: tick, happy: act == .cheer, closed: closed)
        drawing.draw()
        if bust {
            for x in 0..<Pixels.width where drawing.out[x, 19] != nil {
                drawing.out[x, 19] = buddy == .ghost ? .outline : .hem
            }
        }
        return drawing.out
    }

    private init(_ buddy: Buddy, _ act: Act, tick: Int, happy: Bool, closed: Bool) {
        (self.buddy, self.act, self.tick, self.happy, self.closed) = (buddy, act, tick, happy, closed)
        nod = switch act {
        case .sleep: 2
        case .rest where !happy && tick % 8 >= 4: 1
        case .cheer where tick % 2 == 0: -1
        default: 0
        }
    }

    private var beat: Bool { tick % 2 == 0 }
    private var tall: Bool { buddy == .dog || buddy == .robot }

    private mutating func draw() {
        if act != .work { tail() }
        body()
        // These two have ears where the others have hands.
        if tall { raise() }
        if act != .work && act != .cheer {
            lower(left: true)
            if act != .wave { lower(left: false) }
        }
        head()
        mark(face)
        if !tall { raise() }
        if act == .listen { mark(headphones) }
        if act == .work { laptop() }
        if act == .sleep { mark(snore) }
        if buddy == .ghost && act != .work { out.sink() }
    }

    private mutating func layer(_ edge: Ink, _ draw: (inout Pixels) -> Void) { out.add(edge: edge, open: !closed, draw) }
    private mutating func mark(_ draw: (inout Pixels) -> Void) { out.add(edge: nil, draw) }

    private mutating func tail() {
        if buddy == .fox {
            layer(.outline) { $0.oval(19.5, 21, 3.6, 4.6, .fur); $0.oval(20.5, 18, 2.2, 2.4, .pale) }
        }
        if buddy == .cat {
            layer(.outline) { $0.box(17, 23, 4, 3, .fur); $0.box(19, 17, 3, 7, .fur) }
        }
    }

    private mutating func body() {
        guard buddy != .ghost else {
            let gaps = beat ? [7, 12, 17] : [6, 11, 16]
            return layer(.outline) {
                $0.oval(11.5, 11, 7.6, 9, .fur)
                $0.box(4, 11, 16, 14, .fur)
                $0.box(4, 25, 16, 2, .fur)
                for x in gaps { $0.box(x, 26, 2, 1, nil) }
                $0.box(5, 22, 14, 3, .shade)
            }
        }
        layer(.outline) { $0.both(7, 25, 4, 3, .fur) }
        layer(.hem) {
            $0.box(7, 16, 10, 10, .coat)
            $0.box(6, 17, 12, 9, .coat)
            $0.box(9, 22, 6, 2, .fold)
            $0.box(7, 24, 10, 1, .fold)
        }
    }

    private var sleeve: (ink: Ink, edge: Ink) { buddy == .ghost ? (.fur, .outline) : (.coat, .hem) }

    private func side(_ left: Bool, _ x: Int, _ w: Int) -> Int { left ? Pixels.width - x - w : x }

    private mutating func lower(left: Bool) {
        let x = side(left, 17, 3), sleeve = sleeve
        layer(sleeve.edge) { $0.box(x, 18, 3, 6, sleeve.ink) }
        if buddy != .ghost { mark { $0.box(x, 23, 3, 2, .fur) } }
    }

    private mutating func raise() {
        if act == .cheer { lift(left: true) }
        if act == .cheer || act == .wave { lift(left: false) }
    }

    private mutating func lift(left: Bool) {
        let shoulder = side(left, 17, 5), arm = side(left, 20, 3), hand = side(left, 20, 4)
        let (sleeve, tall) = (sleeve, tall)
        let high = (tall ? 1 : 7) + (beat ? 0 : 1)
        layer(sleeve.edge) {
            $0.box(shoulder, 17, 5, 3, sleeve.ink)
            $0.box(arm, tall ? 5 : 12, 3, tall ? 14 : 7, sleeve.ink)
        }
        layer(.outline) { $0.box(hand, high, 4, 5, .fur) }
    }

    private mutating func head() {
        let n = nod, d = Double(nod)
        switch buddy {
        case .cat:
            layer(.outline) {
                $0.both(3, n + 2, 3, 6, .fur); $0.both(4, n + 3, 4, 5, .fur); $0.both(5, n + 4, 1, 3, .blush)
                $0.oval(11.5, d + 11, 8.6, 6.4, .fur)
                $0.box(10, n + 5, 1, 2, .shade); $0.box(13, n + 5, 1, 2, .shade)
                $0.oval(11.5, d + 15, 4.2, 2.4, .pale)
            }
        case .rabbit:
            layer(.outline) {
                $0.both(6, n, 4, 9, .fur); $0.both(7, n + 1, 2, 6, .blush)
                $0.oval(11.5, d + 12, 7.4, 5.6, .fur); $0.oval(11.5, d + 15, 3.4, 2, .pale)
            }
        case .bear:
            layer(.outline) {
                for x in [4.5, 18.5] { $0.oval(x, d + 5, 3, 3, .fur); $0.oval(x, d + 5, 1.2, 1.2, .blush) }
                $0.oval(11.5, d + 11, 8.6, 7, .fur); $0.oval(11.5, d + 14, 4.4, 3, .pale)
            }
        case .frog:
            layer(.outline) {
                $0.oval(6, d + 6, 3.7, 3.7, .fur); $0.oval(17, d + 6, 3.7, 3.7, .fur)
                $0.oval(11.5, d + 12, 9.6, 5.6, .fur); $0.oval(11.5, d + 16, 6, 1.6, .pale)
            }
        case .robot:
            layer(.outline) { $0.box(11, n + 1, 2, 5, .fur) }
            mark { $0.box(11, n, 2, 2, .blush) }
            layer(.outline) { $0.both(2, n + 9, 3, 5, .shade); $0.box(4, n + 6, 16, 11, .fur); $0.box(5, n + 5, 14, 12, .fur) }
            mark { $0.box(7, n + 8, 10, 6, .pale); $0.box(6, n + 9, 12, 4, .pale) }
        case .ghost: break
        case .dog:
            layer(.outline) {
                $0.oval(11.5, d + 10.5, 7.8, 6.6, .fur); $0.oval(15.5, d + 9, 3.6, 4, .shade); $0.oval(11.5, d + 14, 4.4, 2.8, .pale)
            }
            layer(.outline) { $0.both(1, n + 6, 4, 8, .shade); $0.both(2, n + 5, 3, 10, .shade) }
        case .fox:
            layer(.outline) {
                $0.both(2, n + 1, 2, 8, .shade); $0.both(3, n + 2, 4, 7, .fur); $0.both(4, n + 4, 2, 3, .shade)
                $0.oval(11.5, d + 10.5, 8.6, 5.6, .fur)
                $0.both(1, n + 11, 4, 3, .pale); $0.box(4, n + 13, 16, 2, .pale); $0.box(6, n + 15, 12, 1, .pale)
                $0.box(8, n + 16, 8, 1, .pale); $0.box(10, n + 17, 4, 1, .pale); $0.box(10, n + 11, 4, 3, .fur)
            }
        }
    }

    private var shut: Bool { act == .sleep || (act == .rest && !happy && tick % 11 == 7) }
    private var open: Bool { happy || act == .wave }

    private func eye(_ p: inout Pixels, _ x: Int, _ y: Int, _ tall: Int, glint: Int?) {
        let ink: Ink = buddy == .robot ? .lamp : .eye
        if shut {
            p.box(x, y + tall - 1, 2, 1, ink)
        } else if happy {
            p.box(x, y, 2, 1, ink)
            p[x - 1, y + 1] = ink
            p[x + 2, y + 1] = ink
        } else {
            p.box(x, y, 2, tall, ink)
            if let glint { p[x + glint, y] = .glint }
        }
    }

    private func face(_ p: inout Pixels) {
        let glance = act == .work && tick / 2 % 2 == 1 ? 1 : 0
        let eyes = { (p: inout Pixels, x: Int, y: Int, tall: Int, glint: Int?) in
            eye(&p, x + glance, nod + y, tall, glint: glint)
            eye(&p, 22 - x + glance, nod + y, tall, glint: glint)
        }
        switch buddy {
        case .frog:
            for x in [5, 16] {
                if !shut && !happy { p.box(x == 5 ? 4 : 16, nod + 5, 3, 3, .glint) }
                eye(&p, x + glance, nod + 5, shut ? 2 : 3, glint: nil)
            }
            p.both(7, nod + (act == .sad ? 14 : 12), 1, 1, .mouth)
            p.box(8, nod + 13, 8, 1, .mouth)
            if open { p.box(9, nod + 14, 6, 1, .tongue) }
            p.both(3, nod + 12, 2, 1, .blush)
        case .robot:
            eyes(&p, 8, 10, 3, nil)
            p.box(10, nod + 15, 4, 1, .shade)
        case .ghost:
            eyes(&p, 8, 9, 4, 0)
            p.box(11, nod + 14, 2, open ? 2 : 1, .mouth)
            p.both(6, nod + 14, 2, 1, .blush)
            // The scarf.
            p.box(6, 18, 12, 2, .coat)
            p.box(14, 20, 3, 3, .coat)
            p.box(14, 23, 1, 1, .fold)
            p.box(16, 23, 1, 1, .fold)
        case .cat:
            eyes(&p, 7, 10, 3, 0)
            p.box(11, nod + 13, 2, 1, .mouth)
            if act == .sad { p.box(10, nod + 15, 4, 1, .mouth) }
            else if open { p.box(11, nod + 14, 2, 2, .tongue) }
            else { p.both(9, nod + 14, 1, 1, .mouth); p.box(10, nod + 15, 4, 1, .mouth) }
            p.both(4, nod + 13, 2, 1, .blush)
        case .rabbit:
            eyes(&p, 8, 11, 3, 0)
            p.box(11, nod + 14, 2, 1, .mouth)
            if open { p.box(11, nod + 15, 2, 1, .tongue) }
            p.both(6, nod + 14, 2, 1, .blush)
            if !open { p.box(11, nod + 15, 2, 2, .glint) }
        case .bear, .dog:
            eyes(&p, 7, buddy == .bear ? 11 : 10, buddy == .bear ? 2 : 3, buddy == .bear ? nil : 1)
            p.box(10, nod + 12, 4, 2, .mouth)
            if act == .sad { p.box(10, nod + 15, 4, 1, .mouth) }
            else if open { p.box(11, nod + 14, 2, buddy == .dog ? 3 : 2, .tongue) }
            else { p.both(10, nod + 14, 1, 1, .mouth); p.box(11, nod + 15, 2, 1, .mouth) }
        case .fox:
            eyes(&p, 7, 11, 3, 0)
            p.box(11, nod + 15, 2, 1, .mouth)
            if open { p.box(11, nod + 16, 2, 2, .tongue) }
        }
    }

    private func headphones(_ p: inout Pixels) {
        let top = switch buddy {
        case .frog, .ghost: 2
        case .robot, .bear: 4
        case .rabbit: 6
        case .cat, .dog, .fox: 5
        }
        let snug = buddy == .rabbit || buddy == .ghost ? 1 : 0, narrow = buddy == .ghost ? 1 : 0
        p.box(6 + narrow, nod + top, 12 - 2 * narrow, 1, .band)
        p.both(4 + narrow, nod + top + 1, 2, 1, .band)
        p.both(3 + snug, nod + top + 2, 1, 9 - top, .band)
        p.both(1 + snug, nod + 8, 3, 6, .band)
        p.both(2 + snug, nod + 9, 1, 4, .cup)
    }

    private mutating func laptop() {
        let beat = beat
        layer(.metal) { $0.box(5, 18, 14, 8, .laptop) }
        mark { $0.box(11, 21, 2, 2, .metal) }
        mark { $0.box(3, 26, 18, 2, .metal) }
        layer(.outline) { $0.box(3, beat ? 23 : 24, 3, 3, .fur) }
        layer(.outline) { $0.box(18, beat ? 24 : 23, 3, 3, .fur) }
    }

    private func snore(_ p: inout Pixels) {
        let top = 2 - tick / 3 % 3
        p.box(20, top, 4, 1, .snore)
        p[22, top + 1] = .snore
        p[21, top + 2] = .snore
        p.box(20, top + 3, 4, 1, .snore)
    }
}

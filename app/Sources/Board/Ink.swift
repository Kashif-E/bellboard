import AppKit
import SwiftUI

/// The design's colours. Each knows its light and dark self, and a stronger one for Increase Contrast.
enum Ink {
    static let page = pick("fafaf8", "1f2023")
    static let card = pick("fefefd", "25262a")
    static let ink = pick("2b2c31", "d8d9dd", strong: ("000000", "ffffff"))
    static let soft = pick("5a5d65", "b0b2ba", strong: ("3a3c42", "d8d9dd"))
    static let faint = pick("666870", "a0a2ab", strong: ("3a3c42", "d8d9dd"))
    static let line = pick("1e2028", 0.10, "ffffff", 0.09, strong: 0.45)
    static let fill = pick("1e2028", 0.055, "ffffff", 0.07, strong: 0.12)
    static let on = pick("1e2028", 0.09, "ffffff", 0.11, strong: 0.2)
    static let half = pick("1e2028", 0.045, "ffffff", 0.05, strong: 0.1)
    static let hover = pick("80828c", 0.10, "80828c", 0.14, strong: 0.2)
    static let me = pick("ececea", "313338")
    static let side = pick("efefed", "292a2e")
    static let glass = pick("ffffff", 0.82, "36373d", 0.84, strong: 1)
    static let edge = pick("1e2028", 0.18, "ffffff", 0.07, strong: 0.6)
    static let due = pick("7a4a00", "efc07a")
    static let dueDot = pick("b57200", "e6a33c")
    static let dueFill = pick("e09214", 0.15, "f0a01c", 0.14, strong: 0.25)
    static let bad = pick("a8322d", "f0a09a")
    static let badFill = pick("f8e6e4", "402a2b")
    static let good = pick("1f6b38", "9fd3ac")
    static let goodFill = pick("e4f1e6", "22352a")
    static let ring = pick("4a74c9", "7f9fe0")
    static let link = pick("2f5bb5", "9db8f0")

    private static func pick(_ light: String, _ dark: String, strong: (String, String)? = nil) -> NSColor {
        let (light, dark) = (color(light), color(dark))
        let most = strong.map { (color($0.0), color($0.1)) } ?? (light, dark)
        return make(light, dark, most.0, most.1)
    }

    private static func pick(_ light: String, _ a: CGFloat, _ dark: String, _ b: CGFloat, strong: CGFloat) -> NSColor {
        make(color(light, a), color(dark, b), color(light, max(a, strong)), color(dark, max(b, strong)))
    }

    private static func make(_ light: NSColor, _ dark: NSColor, _ strong: NSColor, _ strongDark: NSColor) -> NSColor {
        NSColor(name: nil) { look in
            switch look.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: dark
            case .accessibilityHighContrastAqua: strong
            case .accessibilityHighContrastDarkAqua: strongDark
            default: light
            }
        }
    }

    private static func color(_ hex: String, _ alpha: CGFloat = 1) -> NSColor {
        let n = UInt32(hex, radix: 16) ?? 0
        let part = { (shift: UInt32) in CGFloat((n >> shift) & 255) / 255 }
        return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: alpha)
    }
}

extension Color {
    static func ink(_ color: NSColor) -> Color { Color(nsColor: color) }
}

extension ShapeStyle where Self == Color {
    static var ink: Color { .ink(Ink.ink) }
    static var soft: Color { .ink(Ink.soft) }
    static var faint: Color { .ink(Ink.faint) }
    static var page: Color { .ink(Ink.page) }
    static var wash: Color { .ink(Ink.fill) }
    static var due: Color { .ink(Ink.due) }
    static var bad: Color { .ink(Ink.bad) }
}

extension NSFont {
    /// Between semibold and bold, for headings.
    static func heading(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: NSFont.Weight(0.35)) }
    static func mono(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }
}

extension Font {
    static let body14 = Font.system(size: 14)
    static let bold14 = Font.system(size: 14, weight: .semibold)
    static let small = Font.system(size: 13)
    static func heading(_ size: CGFloat) -> Font { Font(NSFont.heading(size)) }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

extension EnvironmentValues {
    /// How many points Larger Text adds to the small text: half of what it adds to what was said, which stays the largest.
    @Entry var larger: CGFloat = 0
}

private struct Letters: ViewModifier {
    let size: CGFloat, weight: Font.Weight, design: Font.Design
    @Environment(\.larger) private var larger

    func body(content: Content) -> some View { content.font(.system(size: size + larger, weight: weight, design: design)) }
}

extension View {
    /// Small text that grows with Larger Text.
    func letters(_ size: CGFloat, _ weight: Font.Weight = .regular, _ design: Font.Design = .default) -> some View {
        modifier(Letters(size: size, weight: weight, design: design))
    }
}

// MARK: Glass

extension EnvironmentValues {
    /// Off-screen pictures cannot show glass. There a plain stand-in is drawn, the one the design used.
    @Entry var plainGlass = false
}

private struct Glassy<S: InsettableShape>: ViewModifier {
    let shape: S, tint: NSColor, touch: Bool
    @Environment(\.plainGlass) private var plain
    @Environment(\.appearsActive) private var active

    func body(content: Content) -> some View {
        // In a window that is not in front, the Mac swaps tinted glass for a flat dark grey. Paper is drawn there
        // instead. The content stays the same view either way, so a half-written message keeps its place.
        let glass = active && !plain
        content
            .glassEffect(glass ? .regular.tint(Color.ink(tint)).interactive(touch) : .identity, in: shape)
            .background { if !glass { Color.clear.modifier(Lifted(shape: shape, fill: tint)) } }
            // White glass on a nearly white page has no edge of its own.
            .overlay { if glass { shape.strokeBorder(Color.ink(Ink.edge), lineWidth: 0.5).allowsHitTesting(false) } }
    }
}

/// A sheet of paper resting on the page.
struct Lifted<S: InsettableShape>: ViewModifier {
    let shape: S, fill: NSColor
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background(Color.ink(fill), in: shape)
            .background {
                // Only around it: what lies on glass or paper must not turn grey.
                shape.fill(Color.page).shadow(color: .black.opacity(dark ? 0.24 : 0.08), radius: 13, y: dark ? 10 : 8)
                    .mask { Rectangle().padding(-80).overlay { shape.blendMode(.destinationOut) }.compositingGroup() }
            }
            .overlay { shape.strokeBorder(Color.ink(Ink.edge), lineWidth: dark ? 1 : 0.5).allowsHitTesting(false) }
    }
}

extension View {
    /// Liquid Glass. `touch` for glass that is itself pressed.
    func glassy(_ shape: some InsettableShape, tint: NSColor = Ink.glass, touch: Bool = false) -> some View {
        modifier(Glassy(shape: shape, tint: tint, touch: touch))
    }
}

// MARK: Buttons

/// Every button that is not a word on its own: a shape that answers the pointer.
struct Quiet: ButtonStyle {
    var radius: CGFloat = 10
    var fill: NSColor?
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, radius: radius, fill: fill).opacity(enabled ? 1 : 0.4)
    }

    private struct Face: View {
        let configuration: Configuration, radius: CGFloat, fill: NSColor?
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .contentShape(shape)
                .background { if let fill { shape.fill(Color.ink(fill)) } }
                .background { shape.fill(Color.ink(Ink.hover)).opacity(enabled && (over || configuration.isPressed) ? configuration.isPressed ? 1.6 : 1 : 0) }
                .animation(.easeOut(duration: 0.12), value: over)
                .onHover { over = $0 }
        }
    }
}

/// A word on a capsule. `strong` is the one most people want.
struct Pill: ButtonStyle {
    var strong = false
    var height: CGFloat = 36
    var inset: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, strong: strong, height: height, inset: inset)
    }

    private struct Face: View {
        let configuration: Configuration, strong: Bool, height: CGFloat, inset: CGFloat
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .letters(14, strong ? .semibold : .regular)
                .foregroundStyle(strong ? Color.page : .ink)
                .lineLimit(1)
                .padding(.horizontal, inset)
                .frame(minHeight: height)
                .background(strong ? Color.ink : .wash, in: Capsule(style: .circular))
                .overlay { Capsule(style: .circular).fill(Color.ink(Ink.hover)).opacity(over || configuration.isPressed ? configuration.isPressed ? 2 : 1 : 0) }
                .contentShape(.capsule)
                .opacity(enabled ? 1 : 0.4)
                .animation(.easeOut(duration: 0.12), value: over)
                .onHover { over = $0 }
        }
    }
}

/// A round button with only a picture on it, so it always says what it does.
struct Sign: View {
    let symbol: String, name: String
    /// "⌘N"
    var key = ""
    var size: CGFloat = 16
    var weight = Font.Weight.regular
    var frame: CGFloat = 36
    var radius: CGFloat = 18
    var fill: NSColor?
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: size, weight: weight)).foregroundStyle(.ink).frame(width: frame, height: frame)
        }
        .buttonStyle(Quiet(radius: radius, fill: fill))
        .help(key.isEmpty ? name : "\(name) (\(key))")
        .accessibilityLabel(name)
    }
}

/// The dot of someone who waits, or has something new.
struct Dot: View {
    var color = Ink.dueDot
    var name: String?

    var body: some View {
        let dot = Circle().fill(Color.ink(color)).frame(width: 8, height: 8)
        if let name { dot.accessibilityElement().accessibilityLabel(name) } else { dot.accessibilityHidden(true) }
    }
}

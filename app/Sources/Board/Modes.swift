import SwiftUI

extension Mode {
    /// Its name while Claude Code's settings decide.
    public static let usual = "Usual mode"

    /// Those that can be chosen, in the order the key goes through them, which is Claude Code's.
    public static let offered: [Mode] = [.ask, .edits, .plan, .auto]

    public var name: String {
        switch self {
        case .ask: "Ask first"
        case .edits: "Accept edits"
        case .plan: "Plan"
        case .auto: "Auto"
        case .never: "Never asks"
        case .unchecked: "No checks"
        }
    }

    var note: String {
        switch self {
        case .ask: "Asks before it changes files or runs commands"
        case .edits: "Changes, moves and deletes files without asking"
        case .plan: "Looks around and makes a plan, but changes nothing"
        case .auto: "Works without asking. Claude checks each step for risks"
        case .never: "Skips whatever it would have to ask for"
        case .unchecked: "Does everything without asking"
        }
    }

    var symbol: String {
        switch self {
        case .ask: "hand.raised"
        case .edits: "pencil"
        case .plan: "map"
        case .auto: "sparkles"
        case .never: "nosign"
        case .unchecked: "lock.open"
        }
    }

    /// From one that is not on offer, and from the usual one, it goes on as from the first.
    /// - usual: the round ends with leaving it to Claude Code's settings, which only a session that has not begun can.
    static func after(_ mode: Mode?, usual: Bool = false) -> Mode? {
        if usual, mode == .ask { return nil }
        let at = mode.map { offered.firstIndex(of: $0) ?? offered.count - 1 } ?? 0
        return offered[(at + 1) % offered.count]
    }
}

extension BoardModel {
    /// Of the session in front, or of the one about to be started.
    public var mode: Mode? { page == .start ? start.mode : frontTalk?.session.mode }

    /// On Claude's own screen the mode is changed there.
    public var hasMode: Bool { page == .start || frontTalk.map { !$0.session.terminal } ?? false }

    public var canBeUsual: Bool { page == .start }

    /// - mode: nil leaves it to Claude Code's settings.
    public func choose(_ mode: Mode?) {
        if page == .start { start.mode = mode } else if let mode { frontTalk.map { choose(mode, for: $0) } }
    }

    func choose(_ mode: Mode, for talk: Talk) {
        guard !talk.session.terminal, talk.session.mode != mode else { return }
        talk.trouble = nil
        send(.mode(id: talk.id, mode: mode))
    }

    /// Shift and Tab, as in Claude Code. Only from a message box: anywhere else it goes back one control.
    func turnMode(writing: Bool) -> Bool {
        guard writing, hasMode, !finding, !listening else { return false }
        if page != .start, front.map(isGlance) == true { return false }
        let next = Mode.after(mode, usual: canBeUsual)
        choose(next)
        AccessibilityNotification.Announcement(next?.name ?? Mode.usual).post()
        return true
    }
}

/// What Claude may do without asking, in a few quiet words that open the choices.
struct ModeMenu: View {
    let mode: Mode?
    /// Only the sign, where words would push out others.
    var brief = false
    /// The settings can still be left to decide.
    var usual = false
    let choose: (Mode?) -> Void

    var body: some View {
        Menu {
            if usual {
                Toggle(isOn: Binding(get: { mode == nil }, set: { _ in choose(nil) })) {
                    Text(Mode.usual)
                    Text(Self.settings)
                }
                Divider()
            }
            ForEach(Mode.offered, id: \.self) { one in
                Toggle(isOn: Binding(get: { mode == one }, set: { _ in choose(one) })) {
                    Text(one.name)
                    Text(one.note)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: mode?.symbol ?? "gearshape").font(.system(size: 12, weight: .medium)).contentTransition(.symbolEffect(.replace))
                if !brief { Text(mode?.name ?? Mode.usual).font(.small) }
            }
            // Asking is what everyone expects. Anything else should be seen.
            .foregroundStyle(mode == nil || mode == .ask ? Color.soft : .ink)
            .padding(.horizontal, 10).frame(height: 32)
        }
        .menuStyle(.button).buttonStyle(Quiet(radius: 16)).menuIndicator(.hidden).fixedSize()
        .help("\(brief ? "\(mode?.name ?? Mode.usual): " : "")\(mode?.note ?? Self.settings) (⇧Tab)")
        .accessibilityLabel("Mode").accessibilityValue(mode?.name ?? Mode.usual)
    }

    private static let settings = "Claude Code’s settings decide what it may do"
}

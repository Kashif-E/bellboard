import SwiftUI

public enum ScreenAct: Equatable, Sendable {
    public enum Mouse: Sendable { case press, drag, release, move }
    case type(String, paste: Bool)
    /// Names as in `Command::Key`, engine/src/protocol.rs.
    case key(String, shift: Bool, control: Bool, option: Bool, command: Bool)
    case mouse(Mouse, column: Int, line: Int, clicks: Int, shift: Bool, option: Bool, control: Bool)
    /// Up is positive.
    case scroll(lines: Int, column: Int, line: Int)
    /// How many cells fit now.
    case resize(columns: Int, lines: Int)
    case copy
    /// A web address was command-clicked.
    case open(URL)
}

/// Claude's own terminal screen: draws a frame, and reports keys, mouse and size.
public struct ScreenView: View {
    let frame: Frame?, cell: CGFloat, focused: Bool, wantsKeys: Int, act: (ScreenAct) -> Void

    /// - cell: width of one letter in points.
    /// - focused: takes the keyboard when this becomes true, and gives it up when it becomes false.
    /// - wantsKeys: goes up when the keyboard went elsewhere and should come back, if it is focused.
    public init(frame: Frame?, cell: CGFloat = 8, focused: Bool, wantsKeys: Int = 0, act: @escaping (ScreenAct) -> Void) {
        (self.frame, self.cell, self.focused, self.wantsKeys, self.act) = (frame, cell, focused, wantsKeys, act)
    }

    public var body: some View { Surface(frame: frame, cell: cell, focused: focused, wantsKeys: wantsKeys, act: act) }
}

private struct Surface: NSViewRepresentable {
    let frame: Frame?, cell: CGFloat, focused: Bool, wantsKeys: Int, act: (ScreenAct) -> Void

    func makeNSView(context: Context) -> Terminal { Terminal(cell: cell) }

    func updateNSView(_ view: Terminal, context: Context) {
        view.act = act
        view.cellWidth = cell
        view.show(frame)
        view.wantsKeys = focused
        view.asked = wantsKeys
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Terminal, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 640, height: 432))
    }
}

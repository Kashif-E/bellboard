import Board
import SwiftUI

struct BoardMenus: Commands {
    let model: BoardModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item("New Session", .newSession, "n")
            Divider()
            item("Resume Session…", .resume, "o")
            item("Continue Latest Session", .carryOn, "o", [.command, .shift])
            item("Reopen Closed Session", .reopen, "t", [.command, .shift])
            Divider()
            item("Close Session", .closeSession, "w")
            item("Take Out of View", .closePane, "w", [.command, .option])
        }
        CommandGroup(after: .textEditing) {
            item("Find Session", .find, "f")
        }
        CommandGroup(replacing: .toolbar) {
            item("Larger Text", .larger, "+")
            item("Smaller Text", .smaller, "-")
            item("Normal Text", .normalSize, "0")
            Divider()
            item("Plan and Changes", .details, "p", [.command, .option])
            item("Claude’s Own Screen", .terminal, "t", [.command, .option])
        }
        CommandMenu("Session") {
            item("Catch Up", .catchUp, "e")
            item("Next Waiting", .nextWaiting, "j")
            Divider()
            item("Talk", .talk, "r")
            item("Stop Claude", .stop, ".")
            Menu("Mode") {
                if model.canBeUsual { Toggle(Mode.usual, isOn: Binding(get: { model.mode == nil }, set: { _ in model.choose(nil) })) }
                ForEach(Mode.offered, id: \.self) { mode in
                    Toggle(mode.name, isOn: Binding(get: { model.mode == mode }, set: { _ in model.choose(mode) }))
                }
            }
            .disabled(!model.hasMode)
            Divider()
            item("Next Session", .nextSession, "]", [.command, .shift])
            item("Previous Session", .previousSession, "[", [.command, .shift])
        }
        CommandMenu("Panes") {
            item("Grid of All Sessions", .grid, "g")
            item("One at Once", .one, "1", [.command, .option])
            item("Two at Once", .two, "2", [.command, .option])
            item("Three at Once", .three, "3", [.command, .option])
            item("Four at Once", .four, "4", [.command, .option])
            Divider()
            item("Open Another to the Right", .splitRight, "d")
            item("Open Another Below", .splitBelow, "d", [.command, .shift])
            item("Show All Running Sessions", .layOutAll, "e", [.command, .shift])
            item("Enlarge", .enlargePane, .return, [.command, .shift])
            Divider()
            item("Go Left", .paneLeft, .leftArrow, [.command, .option])
            item("Go Right", .paneRight, .rightArrow, [.command, .option])
            item("Go Up", .paneUp, .upArrow, [.command, .option])
            item("Go Down", .paneDown, .downArrow, [.command, .option])
        }
    }

    private func item(
        _ name: LocalizedStringKey, _ action: BoardAction, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command
    ) -> some View {
        Button(name) { model.perform(action) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(!model.can(action))
    }
}

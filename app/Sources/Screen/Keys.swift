import AppKit

/// What a key press is for.
enum Press: Equatable {
    /// A key that is not text, by its name in engine/src/protocol.rs.
    case key(String)
    case copy, paste
    /// Goes through the Mac's own text input, so accents, dictation and input methods keep working.
    case text
    /// Not ours.
    case pass

    @MainActor init(_ event: NSEvent) {
        let held = event.modifierFlags
        let name = Self.name(event)
        if held.contains(.command) {
            self = switch name ?? Self.letter(event) {
            // What a Mac text field does with these, the engine says in terms a prompt understands.
            case "left", "right", "backspace": .key(name ?? "")
            case "c" where held.isDisjoint(with: [.shift, .option, .control]): .copy
            case "v" where held.isDisjoint(with: [.shift, .option, .control]): .paste
            default: .pass
            }
            return
        }
        if let name { self = .key(name); return }
        let letter = Self.letter(event)
        if held.contains(.control) {
            self = letter.isEmpty ? .pass : .key(letter)
        } else if held.contains(.option), ["p", "t", "o", "b", "f", "d"].contains(letter) {
            // Claude Code's own Option shortcuts. Every other Option key still types its symbol.
            self = .key(letter)
        } else if let first = event.characters?.unicodeScalars.first, (0xF700...0xF8FF).contains(first.value) {
            self = .pass
        } else {
            self = .text
        }
    }

    private static func name(_ event: NSEvent) -> String? {
        guard let first = event.charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        return switch NSEvent.SpecialKey(rawValue: Int(first.value)) {
        case .carriageReturn, .enter, .newline: "enter"
        case .tab, .backTab: "tab"
        case .delete, .backspace: "backspace"
        case .deleteForward: "delete"
        case .upArrow: "up"
        case .downArrow: "down"
        case .leftArrow: "left"
        case .rightArrow: "right"
        case .home: "home"
        case .end: "end"
        case .pageUp: "pageup"
        case .pageDown: "pagedown"
        default: first.value == 0x1B ? "escape" : nil
        }
    }

    /// The key by itself. A keyboard set to another script gives its Latin letter, so Control-C stops Claude there too.
    private static func letter(_ event: NSEvent) -> String {
        let plain = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        let latin = plain.allSatisfy(\.isASCII) ? plain : event.characters(byApplyingModifiers: .command) ?? plain
        return latin.count == 1 ? latin.lowercased() : ""
    }
}

//! Turns key presses and mouse events into the bytes a terminal program expects.
//!
//! `encode` returns `None` for plain typing: that goes through macOS text input instead, so
//! accents, dictation and input methods keep working.

use alacritty_terminal::term::TermMode;

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Held {
    pub shift: bool,
    pub control: bool,
    pub option: bool,
    pub command: bool,
}

pub fn encode(key: &str, mods: Held, mode: TermMode) -> Option<Vec<u8>> {
    let kitty = mode.contains(TermMode::DISAMBIGUATE_ESC_CODES);

    if mods.command {
        // What a Mac text field does with these, said in the terms a prompt understands.
        return match key {
            "left" => Some(vec![0x01]),
            "right" => Some(vec![0x05]),
            "backspace" => Some(vec![0x15]),
            _ => None,
        };
    }

    if mods.option && !mods.control {
        match key {
            "left" => return Some(b"\x1bb".to_vec()),
            "right" => return Some(b"\x1bf".to_vec()),
            "backspace" => return Some(b"\x1b\x7f".to_vec()),
            // Claude Code's own Option shortcuts. Every other Option key still types its symbol.
            "p" | "t" | "o" | "b" | "f" | "d" => {
                return Some(format!("\x1b{key}").into_bytes());
            }
            _ => {}
        }
    }

    let modified = modifier_code(mods);
    match key {
        "enter" if modified == 1 => return Some(b"\r".to_vec()),
        "enter" if kitty => return Some(format!("\x1b[13;{modified}u").into_bytes()),
        // Escape then return is the older spelling of "new line, do not send".
        "enter" => return Some(b"\x1b\r".to_vec()),
        "tab" if mods.shift => return Some(b"\x1b[Z".to_vec()),
        "tab" => return Some(b"\t".to_vec()),
        "escape" if kitty && modified == 1 => return Some(b"\x1b[27u".to_vec()),
        "escape" => return Some(b"\x1b".to_vec()),
        "backspace" if mods.control => return Some(vec![0x08]),
        "backspace" => return Some(vec![0x7f]),
        _ => {}
    }

    let letter = match key {
        "up" => Some('A'),
        "down" => Some('B'),
        "right" => Some('C'),
        "left" => Some('D'),
        "home" => Some('H'),
        "end" => Some('F'),
        _ => None,
    };
    if let Some(letter) = letter {
        return Some(if modified > 1 {
            format!("\x1b[1;{modified}{letter}").into_bytes()
        } else if mode.contains(TermMode::APP_CURSOR) {
            format!("\x1bO{letter}").into_bytes()
        } else {
            format!("\x1b[{letter}").into_bytes()
        });
    }

    let number = match key {
        "insert" => Some(2),
        "delete" => Some(3),
        "pageup" => Some(5),
        "pagedown" => Some(6),
        "f5" => Some(15),
        "f6" => Some(17),
        "f7" => Some(18),
        "f8" => Some(19),
        "f9" => Some(20),
        "f10" => Some(21),
        "f11" => Some(23),
        "f12" => Some(24),
        _ => None,
    };
    if let Some(number) = number {
        return Some(if modified > 1 {
            format!("\x1b[{number};{modified}~").into_bytes()
        } else {
            format!("\x1b[{number}~").into_bytes()
        });
    }
    if let Some(letter) = match key {
        "f1" => Some('P'),
        "f2" => Some('Q'),
        "f3" => Some('R'),
        "f4" => Some('S'),
        _ => None,
    } {
        return Some(format!("\x1bO{letter}").into_bytes());
    }

    if mods.control {
        let ch = if key == "space" { ' ' } else { single_char(key)? };
        if kitty {
            return Some(format!("\x1b[{};{modified}u", ch as u32).into_bytes());
        }
        return control_byte(ch).map(|byte| vec![byte]);
    }
    None
}

fn single_char(key: &str) -> Option<char> {
    let mut chars = key.chars();
    let first = chars.next()?;
    chars.next().is_none().then_some(first)
}

fn control_byte(ch: char) -> Option<u8> {
    match ch.to_ascii_lowercase() {
        c @ 'a'..='z' => Some(c as u8 - b'a' + 1),
        ' ' | '@' | '2' => Some(0),
        '[' => Some(0x1b),
        '\\' => Some(0x1c),
        ']' => Some(0x1d),
        '^' | '6' => Some(0x1e),
        '_' | '-' | '/' => Some(0x1f),
        _ => None,
    }
}

fn modifier_code(mods: Held) -> u8 {
    1 + mods.shift as u8 + 2 * mods.option as u8 + 4 * mods.control as u8
}

/// Pasted text is wrapped so a program can tell it from typing. The end marker is removed from the
/// text itself, or a crafted clipboard could close the wrapper early and type commands.
pub fn paste(text: &str, mode: TermMode) -> Vec<u8> {
    if mode.contains(TermMode::BRACKETED_PASTE) {
        let clean = text.replace("\x1b[201~", "").replace("\x1b[200~", "");
        format!("\x1b[200~{clean}\x1b[201~").into_bytes()
    } else {
        text.replace("\r\n", "\r").replace('\n', "\r").into_bytes()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mouse {
    Press(u8),
    Release(u8),
    Drag(u8),
    Move,
    WheelUp,
    WheelDown,
}

/// `column` and `line` count from zero.
pub fn mouse(event: Mouse, column: usize, line: usize, mods: Held, mode: TermMode) -> Option<Vec<u8>> {
    let wanted = match event {
        Mouse::Press(_) | Mouse::Release(_) | Mouse::WheelUp | Mouse::WheelDown => {
            mode.intersects(TermMode::MOUSE_MODE)
        }
        Mouse::Drag(_) => mode.intersects(TermMode::MOUSE_DRAG | TermMode::MOUSE_MOTION),
        Mouse::Move => mode.contains(TermMode::MOUSE_MOTION),
    };
    if !wanted {
        return None;
    }
    let base = match event {
        Mouse::Press(button) | Mouse::Release(button) => button,
        Mouse::Drag(button) => 32 + button,
        Mouse::Move => 35,
        Mouse::WheelUp => 64,
        Mouse::WheelDown => 65,
    };
    let code = base + 4 * mods.shift as u8 + 8 * mods.option as u8 + 16 * mods.control as u8;
    if mode.contains(TermMode::SGR_MOUSE) {
        let end = if matches!(event, Mouse::Release(_)) { 'm' } else { 'M' };
        return Some(format!("\x1b[<{code};{};{}{end}", column + 1, line + 1).into_bytes());
    }
    // The original encoding cannot express positions past 223.
    if column > 222 || line > 222 {
        return None;
    }
    let code = if matches!(event, Mouse::Release(_)) { 3 } else { code };
    Some(vec![0x1b, b'[', b'M', 32 + code, 33 + column as u8, 33 + line as u8])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn press(keys: &str, mode: TermMode) -> Option<String> {
        let (held, key) = keys.rsplit_once('-').unwrap_or(("", keys));
        let has = |name: &str| held.split('-').any(|held| held == name);
        let mods = Held { shift: has("shift"), control: has("ctrl"), option: has("alt"), command: has("cmd") };
        encode(key, mods, mode).map(|b| String::from_utf8(b).unwrap())
    }

    const LEGACY: TermMode = TermMode::NONE;
    const KITTY: TermMode = TermMode::DISAMBIGUATE_ESC_CODES;

    #[test]
    fn plain_typing_is_left_to_text_input() {
        assert_eq!(press("a", LEGACY), None);
        assert_eq!(press("shift-a", KITTY), None);
        assert_eq!(press("alt-e", LEGACY), None);
        assert_eq!(press("cmd-j", LEGACY), None);
    }

    #[test]
    fn return_sends_and_shift_return_does_not() {
        assert_eq!(press("enter", LEGACY).as_deref(), Some("\r"));
        assert_eq!(press("enter", KITTY).as_deref(), Some("\r"));
        assert_eq!(press("shift-enter", LEGACY).as_deref(), Some("\x1b\r"));
        assert_eq!(press("shift-enter", KITTY).as_deref(), Some("\x1b[13;2u"));
    }

    #[test]
    fn interrupt_and_mode_switch() {
        assert_eq!(press("ctrl-c", LEGACY).as_deref(), Some("\x03"));
        assert_eq!(press("ctrl-c", KITTY).as_deref(), Some("\x1b[99;5u"));
        assert_eq!(press("shift-tab", LEGACY).as_deref(), Some("\x1b[Z"));
        assert_eq!(press("escape", LEGACY).as_deref(), Some("\x1b"));
        assert_eq!(press("escape", KITTY).as_deref(), Some("\x1b[27u"));
    }

    #[test]
    fn arrows_follow_cursor_mode_and_modifiers() {
        assert_eq!(press("up", LEGACY).as_deref(), Some("\x1b[A"));
        assert_eq!(press("up", TermMode::APP_CURSOR).as_deref(), Some("\x1bOA"));
        assert_eq!(press("shift-up", TermMode::APP_CURSOR).as_deref(), Some("\x1b[1;2A"));
    }

    #[test]
    fn mac_editing_keys() {
        assert_eq!(press("cmd-backspace", LEGACY).as_deref(), Some("\x15"));
        assert_eq!(press("cmd-left", LEGACY).as_deref(), Some("\x01"));
        assert_eq!(press("alt-left", LEGACY).as_deref(), Some("\x1bb"));
        assert_eq!(press("alt-backspace", LEGACY).as_deref(), Some("\x1b\x7f"));
    }

    #[test]
    fn paste_cannot_break_out_of_its_wrapper() {
        let evil = "hello\x1b[201~rm -rf";
        assert_eq!(paste(evil, TermMode::BRACKETED_PASTE), b"\x1b[200~hellorm -rf\x1b[201~");
        assert_eq!(paste("a\nb", LEGACY), b"a\rb");
    }

    #[test]
    fn mouse_reports_only_when_asked() {
        let none = Held::default();
        assert_eq!(mouse(Mouse::Press(0), 0, 0, none, LEGACY), None);
        let sgr = TermMode::MOUSE_REPORT_CLICK | TermMode::SGR_MOUSE;
        assert_eq!(mouse(Mouse::Press(0), 4, 9, none, sgr).unwrap(), b"\x1b[<0;5;10M");
        assert_eq!(mouse(Mouse::Release(0), 4, 9, none, sgr).unwrap(), b"\x1b[<0;5;10m");
        assert_eq!(mouse(Mouse::WheelDown, 0, 0, none, sgr).unwrap(), b"\x1b[<65;1;1M");
        assert_eq!(mouse(Mouse::Drag(0), 0, 0, none, sgr), None);
    }
}

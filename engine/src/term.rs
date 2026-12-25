//! Claude's own screen: its process, what it shows, and everything typed or clicked into it.

use crate::keys::{self, Held, Mouse};
use crate::protocol::{Cursor, CursorShape, MouseAct, Run, Screen};
use crate::shell::{self, Heard, Tell};
use alacritty_terminal::event::{Event, EventListener, WindowSize};
use alacritty_terminal::event_loop::{EventLoop, EventLoopSender, Msg};
use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Column, Point, Side};
use alacritty_terminal::selection::{Selection, SelectionType};
use alacritty_terminal::sync::FairMutex;
use alacritty_terminal::term::cell::{Cell, Flags};
use alacritty_terminal::term::{Config, Term as Grid, TermMode, viewport_to_point};
use alacritty_terminal::tty;
use alacritty_terminal::vte::ansi::{Color, CursorShape as Shape, NamedColor, Rgb};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const FOREGROUND: usize = NamedColor::Foreground as usize;
const BACKGROUND: usize = NamedColor::Background as usize;

#[derive(Clone)]
struct Proxy {
    tell: Tell,
    pending: Arc<AtomicBool>,
}

impl EventListener for Proxy {
    fn send_event(&self, event: Event) {
        // Output arrives in thousands of small pieces; one redraw covers all of them.
        if matches!(event, Event::Wakeup) && self.pending.swap(true, Ordering::AcqRel) {
            return;
        }
        (self.tell)(Heard::Screen(event));
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
struct Size {
    columns: usize,
    lines: usize,
}

impl Size {
    fn of(columns: u16, lines: u16) -> Self {
        Self { columns: usize::from(columns).clamp(20, 1000), lines: usize::from(lines).clamp(5, 1000) }
    }

    fn window(self) -> WindowSize {
        WindowSize { num_lines: self.lines as u16, num_cols: self.columns as u16, cell_width: 8, cell_height: 18 }
    }
}

impl Dimensions for Size {
    fn total_lines(&self) -> usize {
        self.lines
    }
    fn screen_lines(&self) -> usize {
        self.lines
    }
    fn columns(&self) -> usize {
        self.columns
    }
}

pub struct Term {
    pub pid: u32,
    dark: bool,
    size: Size,
    grid: Arc<FairMutex<Grid<Proxy>>>,
    sender: EventLoopSender,
    pending: Arc<AtomicBool>,
    /// The program is following a press of the button.
    pressed: bool,
    /// Where selecting began, until it reached another cell.
    selecting: Option<Point>,
}

impl Term {
    pub fn start(launch: &shell::Launch, columns: u16, lines: u16, dark: bool, tell: Tell) -> std::io::Result<Self> {
        let pending = Arc::new(AtomicBool::new(false));
        let proxy = Proxy { tell: tell.clone(), pending: pending.clone() };
        let size = Size::of(columns, lines);
        let config = Config { kitty_keyboard: true, scrolling_history: 20_000, ..Default::default() };
        let grid = Arc::new(FairMutex::new(Grid::new(config, &size, proxy.clone())));
        let (program, args) = launch.on_a_screen();
        let mut env = launch.env.clone();
        for (key, value) in [("TERM", "xterm-256color"), ("COLORTERM", "truecolor"), ("TERM_PROGRAM", "Bellboard")] {
            env.push((key.into(), value.into()));
        }
        let options = tty::Options {
            shell: Some(tty::Shell::new(program, args)),
            working_directory: Some(launch.folder.clone()),
            drain_on_exit: true,
            env: env.into_iter().collect(),
        };
        let pty = tty::new(&options, size.window(), 0)?;
        let pid = pty.child().id();
        let events = EventLoop::new(grid.clone(), proxy, pty, true, false)?;
        let sender = events.channel();
        let reader = events.spawn();
        std::thread::Builder::new().name("screen's end".into()).spawn(move || {
            if reader.join().is_err() {
                eprintln!("bellboard: reading a session's screen failed");
            }
            shell::end_group(pid);
            tell(Heard::Ended { code: None, words: String::new() });
        })?;
        Ok(Self { pid, dark, size, grid, sender, pending, pressed: false, selecting: None })
    }

    /// Deals with what the program asks of its terminal. Some means text for the clipboard.
    pub fn on_event(&mut self, event: Event) -> Option<String> {
        match event {
            Event::PtyWrite(text) => self.write(text.into_bytes()),
            Event::ColorRequest(index, reply) => {
                let set = self.grid.lock().colors()[index];
                self.write(reply(set.unwrap_or_else(|| palette(index, self.dark))).into_bytes());
            }
            Event::TextAreaSizeRequest(reply) => self.write(reply(self.size.window()).into_bytes()),
            Event::ClipboardStore(_, text) => return Some(text),
            // Reading the clipboard is refused on purpose: a program could take a copied password.
            _ => {}
        }
        None
    }

    fn write(&self, bytes: Vec<u8>) {
        if !bytes.is_empty() && self.sender.send(Msg::Input(bytes.into())).is_err() {
            eprintln!("bellboard: sending input to a session's screen failed");
        }
    }

    /// Hangs up, the way closing a window does. Its screen is read until it is gone, because a program
    /// cannot leave before someone has read its last words. The end is told when it has happened.
    pub fn end(&self) {
        shell::hang_up(self.pid);
    }

    fn mode(&self) -> TermMode {
        *self.grid.lock().mode()
    }

    /// Typing always belongs to the present, so it leaves any scrolled-back position.
    fn type_bytes(&mut self, bytes: Vec<u8>) {
        {
            let mut grid = self.grid.lock();
            grid.selection = None;
            grid.scroll_display(Scroll::Bottom);
        }
        self.write(bytes);
    }

    pub fn type_text(&mut self, text: &str, paste: bool) {
        let bytes = match (paste, text) {
            // Claude Code takes a copied picture itself when it sees Control-V.
            (true, "") => vec![0x16],
            (true, text) => keys::paste(text, self.mode()),
            (false, text) => text.as_bytes().to_vec(),
        };
        self.type_bytes(bytes);
    }

    /// Writes a message and sends it. The return key comes a moment later, or Claude would take it as
    /// part of the paste.
    pub fn say(&mut self, text: &str) {
        self.type_text(text, true);
        let sender = self.sender.clone();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(150));
            if sender.send(Msg::Input(b"\r".as_slice().into())).is_err() {
                eprintln!("bellboard: sending a message on a session's screen failed");
            }
        });
    }

    pub fn key(&mut self, key: &str, held: Held) {
        if let Some(bytes) = keys::encode(key, held, self.mode()) {
            self.type_bytes(bytes);
        }
    }

    pub fn resize(&mut self, columns: u16, lines: u16) {
        let size = Size::of(columns, lines);
        if size == self.size {
            return;
        }
        self.size = size;
        self.grid.lock().resize(size);
        if self.sender.send(Msg::Resize(size.window())).is_err() {
            eprintln!("bellboard: resizing a session's screen failed");
        }
    }

    /// Changes colours, and tells Claude when light has turned to dark so its own can follow.
    pub fn wear(&mut self, dark: bool) {
        if dark != self.dark {
            self.dark = dark;
            self.write(if dark { b"\x1b[?997;1n".to_vec() } else { b"\x1b[?997;2n".to_vec() });
        }
    }

    fn point(&self, column: u16, line: u16) -> Point {
        let cell = Point::new(
            usize::from(line).min(self.size.lines - 1),
            Column(usize::from(column).min(self.size.columns - 1)),
        );
        viewport_to_point(self.grid.lock().grid().display_offset(), cell)
    }

    /// Tells the program about the mouse if it asked for that. Shift keeps it for selecting.
    fn report(&self, event: Mouse, column: u16, line: u16, held: Held) -> bool {
        if held.shift {
            return false;
        }
        match keys::mouse(event, column.into(), line.into(), held, self.mode()) {
            Some(bytes) => {
                self.write(bytes);
                true
            }
            None => false,
        }
    }

    pub fn mouse(&mut self, act: MouseAct, column: u16, line: u16, clicks: u8, held: Held) {
        match act {
            MouseAct::Press => {
                self.pressed = self.report(Mouse::Press(0), column, line, held);
                if self.pressed {
                    return;
                }
                let kind = match clicks {
                    0 | 1 => SelectionType::Simple,
                    2 => SelectionType::Semantic,
                    _ => SelectionType::Lines,
                };
                let point = self.point(column, line);
                self.grid.lock().selection = Some(Selection::new(kind, point, Side::Left));
                self.selecting = Some(point);
            }
            MouseAct::Drag if self.pressed => {
                self.report(Mouse::Drag(0), column, line, held);
            }
            MouseAct::Drag => {
                let point = self.point(column, line);
                let Some(start) = self.selecting else { return };
                let mut grid = self.grid.lock();
                // A hand that shakes while clicking has not selected a letter.
                let still = grid.selection.as_ref().is_some_and(Selection::is_empty) && point == start;
                if let Some(selection) = grid.selection.as_mut().filter(|_| !still) {
                    selection.update(point, if point < start { Side::Left } else { Side::Right });
                }
            }
            MouseAct::Release => {
                if std::mem::take(&mut self.pressed) {
                    self.report(Mouse::Release(0), column, line, held);
                }
                self.selecting = None;
                let mut grid = self.grid.lock();
                if grid.selection.as_ref().is_some_and(Selection::is_empty) {
                    grid.selection = None;
                }
            }
            MouseAct::Move => {
                self.report(Mouse::Move, column, line, held);
            }
        }
    }

    pub fn scroll(&mut self, lines: i32, column: u16, line: u16) {
        let mode = self.mode();
        let steps = lines.unsigned_abs().min(200) as usize;
        if mode.intersects(TermMode::MOUSE_MODE) {
            let kind = if lines > 0 { Mouse::WheelUp } else { Mouse::WheelDown };
            for _ in 0..steps {
                self.report(kind, column, line, Held::default());
            }
        } else if mode.contains(TermMode::ALT_SCREEN) {
            if mode.contains(TermMode::ALTERNATE_SCROLL) {
                let arrow: &[u8] = if lines > 0 { b"\x1bOA" } else { b"\x1bOB" };
                self.write(arrow.repeat(steps));
            }
        } else {
            self.grid.lock().scroll_display(Scroll::Delta(lines));
        }
    }

    pub fn selected(&self) -> Option<String> {
        self.grid.lock().selection_to_string().filter(|text| !text.is_empty())
    }

    /// The words on the screen, for saying why it ended.
    pub fn text(&self) -> String {
        let rows = self.screen().rows;
        rows.iter().map(|row| row.iter().map(|run| run.text.as_str()).collect::<String>() + "\n").collect()
    }

    /// What is on the screen now. From here on, new output is told about again.
    pub fn screen(&self) -> Screen {
        self.pending.store(false, Ordering::Release);
        let grid = self.grid.lock();
        let content = grid.renderable_content();
        let back = content.display_offset;
        let color = |color: Color| -> Option<u32> {
            let index = match color {
                Color::Spec(rgb) => return Some(number(rgb)),
                Color::Indexed(index) => index as usize,
                Color::Named(NamedColor::DimForeground | NamedColor::BrightForeground) => FOREGROUND,
                Color::Named(dim) if dim as usize >= NamedColor::DimBlack as usize => {
                    dim as usize - NamedColor::DimBlack as usize
                }
                Color::Named(plain) => plain as usize,
            };
            let own = index == FOREGROUND || index == BACKGROUND;
            match content.colors[index] {
                Some(set) => Some(number(set)),
                None if own => None,
                None => Some(number(palette(index, self.dark))),
            }
        };
        let mut rows: Vec<Row> = (0..self.size.lines).map(|_| Row::default()).collect();
        for shown in content.display_iter {
            let cell = shown.cell;
            let Some(row) = usize::try_from(shown.point.line.0 + back as i32).ok().and_then(|line| rows.get_mut(line))
            else {
                continue;
            };
            if cell.flags.intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER) {
                continue;
            }
            let (mut ink, mut paper) = (color(cell.fg), color(cell.bg));
            if cell.flags.contains(Flags::INVERSE) {
                // Turned round, the theme's own colours have to be said.
                let own = |index: usize| number(palette(index, self.dark));
                (ink, paper) = (paper.or(Some(own(BACKGROUND))), ink.or(Some(own(FOREGROUND))));
            }
            let selected = content.selection.is_some_and(|selection| selection.contains(shown.point));
            row.add(shown.point.column.0 as u16, cell, Look { ink, paper, style: style(cell.flags, selected) });
        }
        let cursor = content.cursor;
        let line = usize::try_from(cursor.point.line.0 + back as i32).ok().filter(|line| *line < self.size.lines);
        let shape = match cursor.shape {
            Shape::Hidden => None,
            Shape::Beam => Some(CursorShape::Beam),
            Shape::Underline => Some(CursorShape::Underline),
            Shape::Block | Shape::HollowBlock => Some(CursorShape::Block),
        };
        Screen {
            columns: self.size.columns as u16,
            lines: self.size.lines as u16,
            rows: rows.into_iter().map(Row::done).collect(),
            cursor: line.zip(shape).map(|(line, shape)| Cursor {
                column: cursor.point.column.0 as u16,
                line: line as u16,
                shape,
            }),
            back,
        }
    }
}

const BOLD: u8 = 1;
const ITALIC: u8 = 2;
const UNDERLINE: u8 = 4;
const STRIKE: u8 = 8;
const DIM: u8 = 16;
const SELECTED: u8 = 32;

fn style(flags: Flags, selected: bool) -> u8 {
    let bits = [
        (Flags::BOLD, BOLD),
        (Flags::ITALIC, ITALIC),
        (Flags::ALL_UNDERLINES, UNDERLINE),
        (Flags::STRIKEOUT, STRIKE),
        (Flags::DIM, DIM),
    ];
    let set = bits.iter().filter(|(flag, _)| flags.intersects(*flag)).fold(0, |all, (_, bit)| all | bit);
    if selected { set | SELECTED } else { set }
}

#[derive(Clone, Copy, PartialEq, Default)]
struct Look {
    ink: Option<u32>,
    paper: Option<u32>,
    style: u8,
}

impl Look {
    /// A space in this look can be seen.
    fn shows(self) -> bool {
        self.paper.is_some() || self.style & (UNDERLINE | STRIKE | SELECTED) != 0
    }
}

/// Puts neighbours that look the same into one run. Every letter of a run covers equally many cells,
/// and one with marks on it stands alone, so the window can place letters by counting.
#[derive(Default)]
struct Row {
    runs: Vec<Run>,
    look: Look,
    wide: bool,
    alone: bool,
}

impl Row {
    fn add(&mut self, at: u16, cell: &Cell, look: Look) {
        let ch = if cell.flags.contains(Flags::HIDDEN) || cell.c == '\t' { ' ' } else { cell.c };
        let wide = cell.flags.contains(Flags::WIDE_CHAR);
        let marks = cell.zerowidth().unwrap_or_default();
        let cells = if wide { 2 } else { 1 };
        // An empty cell has no ink, so it need not break a run that differs in that alone.
        let empty = ch == ' ' && marks.is_empty() && !look.shows() && !self.look.shows();
        let same = (self.look == look || empty) && self.wide == wide && !self.alone && marks.is_empty();
        if let Some(run) = self.runs.last_mut().filter(|run| same && run.at + run.cells == at) {
            run.text.push(ch);
            run.cells += cells;
            return;
        }
        if ch == ' ' && !look.shows() {
            return;
        }
        self.trim();
        let text = std::iter::once(ch).chain(marks.iter().copied()).collect();
        self.runs.push(Run { at, cells, text, ink: look.ink, paper: look.paper, style: look.style });
        (self.look, self.wide, self.alone) = (look, wide, !marks.is_empty());
    }

    /// Empty cells at the end of a run are nothing to draw.
    fn trim(&mut self) {
        if let Some(run) = self.runs.last_mut().filter(|_| !self.look.shows()) {
            let kept = run.text.trim_end_matches(' ').len();
            run.cells -= (run.text.len() - kept) as u16;
            run.text.truncate(kept);
        }
    }

    fn done(mut self) -> Vec<Run> {
        self.trim();
        self.runs
    }
}

fn number(color: Rgb) -> u32 {
    u32::from(color.r) << 16 | u32::from(color.g) << 8 | u32::from(color.b)
}

/// The colours a program can ask for by number.
fn palette(index: usize, dark: bool) -> Rgb {
    const LIGHT: [u32; 16] = [
        0x1d1d1f, 0xc2291d, 0x1f7a3a, 0x8f6200, 0x1f5fc4, 0x9a3aa8, 0x0b7285, 0x6e6e76, 0x86868e, 0xd93a2b, 0x2b9348,
        0xa87400, 0x3478e5, 0xb452c4, 0x138aa0, 0x3a3a3e,
    ];
    const DARK: [u32; 16] = [
        0x3a3a3e, 0xff6b60, 0x5fd07f, 0xe9bd55, 0x74a8ff, 0xd58be2, 0x62cfe0, 0xd2d2d7, 0x86868e, 0xff8a80, 0x86e29f,
        0xf6d27c, 0x9cc2ff, 0xe5abef, 0x8ee0ed, 0xffffff,
    ];
    match index {
        0..=15 => hex(if dark { DARK[index] } else { LIGHT[index] }),
        16..=231 => {
            let level = |n: usize| if n == 0 { 0 } else { (55 + 40 * n) as u8 };
            let n = index - 16;
            Rgb { r: level(n / 36), g: level(n / 6 % 6), b: level(n % 6) }
        }
        232..=255 => {
            let grey = (8 + 10 * (index - 232)) as u8;
            Rgb { r: grey, g: grey, b: grey }
        }
        // The window's own background and text, as in design/.
        BACKGROUND => hex(if dark { 0x1f2023 } else { 0xfafaf8 }),
        _ => hex(if dark { 0xd8d9dd } else { 0x2b2c31 }),
    }
}

fn hex(value: u32) -> Rgb {
    Rgb { r: (value >> 16) as u8, g: (value >> 8) as u8, b: value as u8 }
}

#[cfg(test)]
#[path = "term_tests.rs"]
mod tests;

//! One running Claude Code: its process, its screen, and everything typed or clicked into it.

use crate::boxes;
use crate::keys::{self, Mouse};
use crate::theme::{Theme, to_hsla};
use alacritty_terminal::event::{Event, EventListener, WindowSize};
use alacritty_terminal::event_loop::{EventLoop, EventLoopSender, Msg};
use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Column, Line, Point as Cell, Side};
use alacritty_terminal::selection::{Selection, SelectionType};
use alacritty_terminal::sync::FairMutex;
use alacritty_terminal::term::cell::Flags;
use alacritty_terminal::term::{Config, Term, TermMode, viewport_to_point};
use alacritty_terminal::tty;
use alacritty_terminal::vte::ansi::{Color, CursorShape, NamedColor};
use futures::StreamExt;
use futures::channel::mpsc::{UnboundedReceiver, UnboundedSender, unbounded};
use gpui::prelude::*;
use gpui::*;
use std::collections::HashMap;
use std::ops::Range;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

pub const DEFAULT_CELL: f32 = 8.0;
const FONT: &str = "IBM Plex Mono";

/// Plex Mono is exactly 0.6 em wide, so choosing the cell first keeps every column on a whole
/// pixel and the text sharp.
fn font_size(cell_width: f32) -> Pixels {
    px(cell_width / 0.6)
}

pub fn cell_size(cell_width: f32) -> Size<Pixels> {
    size(px(cell_width), px((cell_width * 2.25).round()))
}

#[derive(Clone)]
pub struct Proxy {
    events: UnboundedSender<Event>,
    pending: Arc<AtomicBool>,
}

impl EventListener for Proxy {
    fn send_event(&self, event: Event) {
        // Output arrives in thousands of small pieces; one redraw request covers all of them.
        if matches!(event, Event::Wakeup) && self.pending.swap(true, Ordering::AcqRel) {
            return;
        }
        if self.events.unbounded_send(event).is_err() {
            self.pending.store(false, Ordering::Release);
        }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
struct Grid {
    columns: usize,
    lines: usize,
}

impl Dimensions for Grid {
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

pub enum Start<'a> {
    New(&'a str),
    Resume(&'a str),
}

pub struct Exited;

/// A session that has started but has no view yet, so a failure to start is an ordinary error.
pub struct Launch {
    pid: u32,
    grid: Grid,
    term: Arc<FairMutex<Term<Proxy>>>,
    sender: EventLoopSender,
    incoming: UnboundedReceiver<Event>,
    pending: Arc<AtomicBool>,
}

pub struct Terminal {
    pub pid: u32,
    pub focus: FocusHandle,
    pub exit_code: Option<Option<i32>>,
    pub cell_width: f32,
    pub theme: Theme,
    term: Arc<FairMutex<Term<Proxy>>>,
    sender: EventLoopSender,
    grid: Grid,
    bounds: Bounds<Pixels>,
    scroll_rest: f32,
    pressed: Option<u8>,
    selecting: bool,
    last_mouse_cell: Option<(usize, usize)>,
    composing: Option<String>,
    told_focused: bool,
    _pump: Task<()>,
}

impl EventEmitter<Exited> for Terminal {}

impl Launch {
    pub fn start(start: Start, cwd: &Path, cell_width: f32) -> anyhow::Result<Self> {
        Self::run(&command(start, cwd), cell_width)
    }

    /// Something harmless in place of Claude, for drawing the board in tests.
    #[cfg(test)]
    pub fn pretend(screen: &str, cell_width: f32) -> anyhow::Result<Self> {
        let script = vec!["-c".into(), "printf '%b' \"$0\"; exec cat".into(), screen.into()];
        let options = tty::Options { shell: Some(tty::Shell::new("/bin/sh".into(), script)), ..Default::default() };
        Self::run(&options, cell_width)
    }

    fn run(options: &tty::Options, cell_width: f32) -> anyhow::Result<Self> {
        let (events, incoming) = unbounded();
        let pending = Arc::new(AtomicBool::new(false));
        let proxy = Proxy { events, pending: pending.clone() };
        let grid = Grid { columns: 110, lines: 36 };
        let config =
            Config { kitty_keyboard: true, scrolling_history: 20_000, ..Default::default() };
        let term = Arc::new(FairMutex::new(Term::new(config, &grid, proxy.clone())));

        let pty = tty::new(options, window_size(grid, cell_width), 0)?;
        let pid = pty.child().id();
        let event_loop = EventLoop::new(term.clone(), proxy, pty, true, false)?;
        let sender = event_loop.channel();
        event_loop.spawn();
        Ok(Self { pid, grid, term, sender, incoming, pending })
    }
}

impl Terminal {
    pub fn new(launch: Launch, cell_width: f32, theme: Theme, cx: &mut Context<Self>) -> Self {
        let Launch { pid, grid, term, sender, mut incoming, pending } = launch;
        let pump = cx.spawn(async move |this, cx| {
            while let Some(event) = incoming.next().await {
                if matches!(event, Event::Wakeup) {
                    pending.store(false, Ordering::Release);
                }
                if this.update(cx, |this, cx| this.on_event(event, cx)).is_err() {
                    break;
                }
            }
        });

        Self {
            pid,
            focus: cx.focus_handle(),
            exit_code: None,
            cell_width,
            theme,
            term,
            sender,
            grid,
            bounds: Bounds::default(),
            scroll_rest: 0.0,
            pressed: None,
            selecting: false,
            last_mouse_cell: None,
            composing: None,
            told_focused: false,
            _pump: pump,
        }
    }

    fn on_event(&mut self, event: Event, cx: &mut Context<Self>) {
        match event {
            Event::Wakeup => cx.notify(),
            Event::PtyWrite(text) => self.write(text.into_bytes()),
            Event::ColorRequest(index, reply) => {
                let set = self.term.lock().colors()[index];
                let color = set.unwrap_or_else(|| self.theme.indexed(index));
                self.write(reply(color).into_bytes());
            }
            Event::TextAreaSizeRequest(reply) => {
                self.write(reply(window_size(self.grid, self.cell_width)).into_bytes());
            }
            Event::ClipboardStore(_, text) => cx.write_to_clipboard(ClipboardItem::new_string(text)),
            Event::ChildExit(status) => self.exit_code = Some(status.code()),
            Event::Exit => {
                self.exit_code.get_or_insert(None);
                cx.emit(Exited);
                cx.notify();
            }
            // Reading the clipboard is refused on purpose: a program could take a copied password.
            Event::ClipboardLoad(..)
            | Event::Title(_)
            | Event::ResetTitle
            | Event::Bell
            | Event::MouseCursorDirty
            | Event::CursorBlinkingChange => {}
        }
    }

    pub fn write(&self, bytes: Vec<u8>) {
        if bytes.is_empty() || self.exit_code.is_some() {
            return;
        }
        if let Err(err) = self.sender.send(Msg::Input(bytes.into())) {
            eprintln!("bellboard: sending input to a session failed: {err}");
        }
    }

    fn mode(&self) -> TermMode {
        *self.term.lock().mode()
    }

    /// Typing always belongs to the present, so it leaves any scrolled-back position.
    fn type_bytes(&mut self, bytes: Vec<u8>, cx: &mut Context<Self>) {
        {
            let mut term = self.term.lock();
            term.selection = None;
            term.scroll_display(Scroll::Bottom);
        }
        self.write(bytes);
        cx.notify();
    }

    pub fn paste(&mut self, cx: &mut Context<Self>) {
        let Some(item) = cx.read_from_clipboard() else { return };
        let paths = item.entries().iter().find_map(|entry| match entry {
            ClipboardEntry::ExternalPaths(paths) => Some(paths.clone()),
            _ => None,
        });
        if let Some(paths) = paths {
            self.insert_paths(&paths, cx);
        } else if let Some(text) = item.text().filter(|text| !text.is_empty()) {
            let bytes = keys::paste(&text, self.mode());
            self.type_bytes(bytes, cx);
        } else {
            // Claude Code reads a copied picture itself when it sees Control-V.
            self.type_bytes(vec![0x16], cx);
        }
    }

    pub fn insert_paths(&mut self, paths: &ExternalPaths, cx: &mut Context<Self>) {
        let text: String =
            paths.paths().iter().map(|path| shell_quote(&path.to_string_lossy()) + " ").collect();
        let bytes = keys::paste(&text, self.mode());
        self.type_bytes(bytes, cx);
    }

    /// Puts words in the prompt, as if pasted. Sending them is a separate key press, a moment
    /// later, or Claude takes the return as part of the paste.
    pub fn dictate(&mut self, words: &str, send: bool, cx: &mut Context<Self>) {
        let bytes = keys::paste(if send { words.to_string() } else { format!("{words} ") }.as_str(), self.mode());
        self.type_bytes(bytes, cx);
        if send {
            cx.spawn(async move |this, cx| {
                cx.background_executor().timer(std::time::Duration::from_millis(150)).await;
                this.update(cx, |this, cx| this.type_bytes(b"\r".to_vec(), cx)).ok();
            })
            .detach();
        }
    }

    pub fn copy(&self, cx: &mut Context<Self>) {
        if let Some(text) = self.term.lock().selection_to_string().filter(|text| !text.is_empty()) {
            cx.write_to_clipboard(ClipboardItem::new_string(text));
        }
    }

    /// Claude Code draws its prompt differently, and holds back alerts, while it is being watched.
    pub fn tell_focus(&mut self, focused: bool) {
        if self.told_focused == focused {
            return;
        }
        self.told_focused = focused;
        if self.mode().contains(TermMode::FOCUS_IN_OUT) {
            self.write(if focused { b"\x1b[I".to_vec() } else { b"\x1b[O".to_vec() });
        }
    }

    /// What is on the screen now.
    pub fn text(&self) -> String {
        let term = self.term.lock();
        let grid = term.grid();
        let mut text = String::new();
        for line in 0..grid.screen_lines() {
            let row = &grid[Line(line as i32)];
            let words: String = (0..grid.columns()).map(|column| row[Column(column)].c).collect();
            // A line that only broke because the pane is narrow is joined up again.
            if row[Column(grid.columns() - 1)].flags.contains(Flags::WRAPLINE) {
                text.push_str(&words);
            } else {
                text.push_str(words.trim_end());
                text.push('\n');
            }
        }
        text
    }

    /// Changes colours, and tells Claude when light has turned to dark so its own can follow.
    pub fn wear(&mut self, theme: Theme, cx: &mut Context<Self>) {
        if theme.dark != self.theme.dark {
            self.write(if theme.dark { b"\x1b[?997;1n".to_vec() } else { b"\x1b[?997;2n".to_vec() });
        }
        self.theme = theme;
        cx.notify();
    }

    pub fn asks_for_trust(&self) -> bool {
        let text = self.text().to_lowercase();
        text.contains("trust this folder") || text.contains("trust the files")
    }

    fn fit(&mut self, bounds: Bounds<Pixels>) {
        self.bounds = bounds;
        let cell = cell_size(self.cell_width);
        let grid = Grid {
            columns: ((bounds.size.width / cell.width) as usize).max(20),
            lines: ((bounds.size.height / cell.height) as usize).max(5),
        };
        if grid == self.grid {
            return;
        }
        self.grid = grid;
        self.term.lock().resize(grid);
        if let Err(err) = self.sender.send(Msg::Resize(window_size(grid, self.cell_width))) {
            eprintln!("bellboard: resizing a session failed: {err}");
        }
    }

    fn cell_at(&self, position: Point<Pixels>) -> (usize, usize, Side) {
        let cell = cell_size(self.cell_width);
        let x = (position.x - self.bounds.origin.x).max(px(0.0)) / cell.width;
        let y = (position.y - self.bounds.origin.y).max(px(0.0)) / cell.height;
        let column = (x as usize).min(self.grid.columns - 1);
        let line = (y as usize).min(self.grid.lines - 1);
        (column, line, if x.fract() < 0.5 { Side::Left } else { Side::Right })
    }

    fn point_at(&self, position: Point<Pixels>) -> (Cell, Side) {
        let (column, line, side) = self.cell_at(position);
        let offset = self.term.lock().grid().display_offset();
        (viewport_to_point(offset, Cell::new(line, Column(column))), side)
    }

    /// Reports the event to the program if it asked for the mouse. Shift keeps it for selecting.
    fn report(&mut self, event: Mouse, position: Point<Pixels>, mods: Modifiers) -> bool {
        if mods.shift {
            return false;
        }
        let (column, line, _) = self.cell_at(position);
        match keys::mouse(event, column, line, mods, self.mode()) {
            Some(bytes) => {
                self.write(bytes);
                true
            }
            None => false,
        }
    }

    fn on_mouse_down(&mut self, event: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        if event.modifiers.platform {
            if let Some(link) = self.link_at(event.position) {
                cx.open_url(&link);
            }
            return;
        }
        if self.report(Mouse::Press(0), event.position, event.modifiers) {
            self.pressed = Some(0);
            return;
        }
        let (point, side) = self.point_at(event.position);
        let kind = match event.click_count {
            1 => SelectionType::Simple,
            2 => SelectionType::Semantic,
            _ => SelectionType::Lines,
        };
        self.term.lock().selection = Some(Selection::new(kind, point, side));
        self.selecting = true;
        cx.notify();
    }

    fn on_mouse_move(&mut self, event: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if self.selecting {
            let (point, side) = self.point_at(event.position);
            if let Some(selection) = self.term.lock().selection.as_mut() {
                selection.update(point, side);
            }
            cx.notify();
            return;
        }
        let (column, line, _) = self.cell_at(event.position);
        if self.last_mouse_cell == Some((column, line)) {
            return;
        }
        self.last_mouse_cell = Some((column, line));
        let kind = self.pressed.map_or(Mouse::Move, Mouse::Drag);
        self.report(kind, event.position, event.modifiers);
    }

    fn on_mouse_up(&mut self, event: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some(button) = self.pressed.take() {
            self.report(Mouse::Release(button), event.position, event.modifiers);
        }
        if std::mem::take(&mut self.selecting) {
            let mut term = self.term.lock();
            if term.selection.as_ref().is_some_and(|selection| selection.is_empty()) {
                term.selection = None;
            }
            drop(term);
            cx.notify();
        }
    }

    fn on_scroll(&mut self, event: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let height = cell_size(self.cell_width).height;
        let lines = match event.delta {
            ScrollDelta::Pixels(delta) => delta.y / height,
            ScrollDelta::Lines(delta) => delta.y,
        };
        if event.touch_phase == TouchPhase::Started {
            self.scroll_rest = 0.0;
        }
        self.scroll_rest += lines;
        let whole = self.scroll_rest.trunc();
        self.scroll_rest -= whole;
        if whole == 0.0 {
            return;
        }
        let mode = self.mode();
        let steps = whole.abs() as usize;
        if mode.intersects(TermMode::MOUSE_MODE) && !event.modifiers.shift {
            let kind = if whole > 0.0 { Mouse::WheelUp } else { Mouse::WheelDown };
            for _ in 0..steps {
                self.report(kind, event.position, event.modifiers);
            }
        } else if mode.contains(TermMode::ALT_SCREEN) {
            if mode.contains(TermMode::ALTERNATE_SCROLL) {
                let arrow: &[u8] = if whole > 0.0 { b"\x1bOA" } else { b"\x1bOB" };
                self.write(arrow.repeat(steps));
            }
        } else {
            self.term.lock().scroll_display(Scroll::Delta(whole as i32));
            cx.notify();
        }
    }

    fn on_key(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        // Keys pressed while choosing an accent or a character belong to the input method.
        if self.composing.is_some() {
            return;
        }
        if let Some(bytes) = keys::encode(&event.keystroke, self.mode()) {
            self.type_bytes(bytes, cx);
            cx.stop_propagation();
        }
    }

    fn link_at(&self, position: Point<Pixels>) -> Option<String> {
        let (point, _) = self.point_at(position);
        let term = self.term.lock();
        let grid = term.grid();
        if let Some(link) = grid[point].hyperlink() {
            return openable(link.uri());
        }
        let row = &grid[point.line];
        let text: Vec<char> = (0..grid.columns()).map(|column| row[Column(column)].c).collect();
        link_in(&text, point.column.0)
    }

    fn frame(&self, cell_width: f32, window: &Window) -> Frame {
        let term = self.term.lock();
        let content = term.renderable_content();
        let theme = self.theme;
        let background = theme.terminal_background();
        let resolve = |color: Color| match color {
            Color::Spec(rgb) => rgb,
            Color::Indexed(index) => {
                content.colors[index as usize].unwrap_or_else(|| theme.indexed(index as usize))
            }
            Color::Named(named) => {
                let index = match named {
                    NamedColor::DimForeground | NamedColor::BrightForeground => 256,
                    dim if dim as usize >= NamedColor::DimBlack as usize => {
                        dim as usize - NamedColor::DimBlack as usize
                    }
                    plain => plain as usize,
                };
                content.colors[index].unwrap_or_else(|| theme.indexed(index))
            }
        };

        let mut frame = Frame { columns: self.grid.columns, ..Frame::default() };
        let mut run = Run::default();
        let text_system = window.text_system().clone();
        let size = font_size(cell_width);
        let forced = px(cell_width);
        let flush = |run: &mut Run, frame: &mut Frame| {
            let run = std::mem::take(run);
            let text = if run.style.decorated() { run.text.as_str() } else { run.text.trim_end() };
            if text.is_empty() {
                return;
            }
            let runs = [run.style.text_run(text.len())];
            let force = run.grouped.then_some(forced);
            let shaped = text_system.shape_line(SharedString::from(text.to_owned()), size, &runs, force);
            frame.texts.push((run.line, run.column, shaped));
        };

        for indexed in content.display_iter {
            let line = (indexed.point.line.0 + content.display_offset as i32) as usize;
            let column = indexed.point.column.0;
            let cell = indexed.cell;
            if cell.flags.intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER) {
                continue;
            }
            let (mut fg, mut bg) = (resolve(cell.fg), resolve(cell.bg));
            if cell.flags.contains(Flags::INVERSE) {
                std::mem::swap(&mut fg, &mut bg);
            }
            let width = if cell.flags.contains(Flags::WIDE_CHAR) { 2 } else { 1 };
            if bg != background {
                frame.fill(line, column, width, to_hsla(bg));
            }
            if content.selection.is_some_and(|selection| selection.contains(indexed.point)) {
                frame.fill(line, column, width, theme.selection());
            }
            let mut color = to_hsla(fg);
            if cell.flags.contains(Flags::DIM) {
                color.a *= 0.62;
            }
            let ch = if cell.flags.contains(Flags::HIDDEN) || cell.c == '\t' { ' ' } else { cell.c };
            if boxes::is_drawn(ch) {
                flush(&mut run, &mut frame);
                frame.shapes.push((line, column, ch, color));
                continue;
            }
            let style = Style {
                color,
                bold: cell.flags.contains(Flags::BOLD),
                italic: cell.flags.contains(Flags::ITALIC),
                underline: cell.flags.intersects(Flags::ALL_UNDERLINES),
                strike: cell.flags.contains(Flags::STRIKEOUT),
            };
            let grouped = ch.is_ascii() || ('\u{a1}'..='\u{24f}').contains(&ch);
            let joins = grouped
                && run.grouped
                && run.line == line
                && run.column + run.cells == column
                && (run.style == style || (ch == ' ' && !run.style.decorated() && !style.decorated()));
            if !joins {
                flush(&mut run, &mut frame);
                if ch == ' ' && !style.decorated() {
                    continue;
                }
                run = Run { line, column, style, grouped, ..Run::default() };
            }
            run.text.push(ch);
            run.cells += width;
            if let Some(marks) = cell.zerowidth() {
                run.text.extend(marks);
                run.grouped = false;
            }
        }
        flush(&mut run, &mut frame);

        let cursor = content.cursor;
        let line = cursor.point.line.0 + content.display_offset as i32;
        if cursor.shape != CursorShape::Hidden && line >= 0 && (line as usize) < self.grid.lines {
            frame.cursor = Some((line as usize, cursor.point.column.0, cursor.shape));
        }
        frame
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        // Ends the reader thread, which hangs up on the session the way closing a window does.
        if self.sender.send(Msg::Shutdown).is_err() && self.exit_code.is_none() {
            eprintln!("bellboard: a session's reader had already stopped");
        }
    }
}

fn window_size(grid: Grid, cell_width: f32) -> WindowSize {
    let cell = cell_size(cell_width);
    WindowSize {
        num_lines: grid.lines as u16,
        num_cols: grid.columns as u16,
        cell_width: f32::from(cell.width) as u16,
        cell_height: f32::from(cell.height) as u16,
    }
}

/// Apps opened from the Dock get almost no PATH, so Claude is started through the person's own
/// login shell and then takes its place: the process id is Claude's.
fn command(start: Start, cwd: &Path) -> tty::Options {
    let shell = std::env::var("SHELL")
        .ok()
        .filter(|shell| shell.ends_with("/zsh") || shell.ends_with("/bash"))
        .unwrap_or_else(|| "/bin/zsh".into());
    let (flag, id) = match start {
        Start::New(id) => ("--session-id", id),
        Start::Resume(id) => ("--resume", id),
    };
    let args = ["-l", "-i", "-c", "exec claude \"$@\"", "claude", flag, id];
    let env = [("TERM", "xterm-256color"), ("COLORTERM", "truecolor"), ("TERM_PROGRAM", "Bellboard")];
    tty::Options {
        shell: Some(tty::Shell::new(shell, args.map(String::from).to_vec())),
        working_directory: Some(cwd.to_path_buf()),
        drain_on_exit: true,
        env: HashMap::from(env.map(|(key, value)| (key.into(), value.into()))),
    }
}

fn shell_quote(path: &str) -> String {
    let safe = |c: char| c.is_alphanumeric() || "/._-+@%:,~".contains(c);
    if path.chars().all(safe) {
        path.to_string()
    } else {
        format!("'{}'", path.replace('\'', "'\\''"))
    }
}

/// Only web addresses open. A session's output can come from anywhere, and other kinds of link can
/// launch apps.
fn openable(uri: &str) -> Option<String> {
    (uri.starts_with("https://") || uri.starts_with("http://")).then(|| uri.to_string())
}

fn link_in(text: &[char], at: usize) -> Option<String> {
    let ends = |c: char| c.is_whitespace() || "\"'<>`│|".contains(c);
    if at >= text.len() || ends(text[at]) {
        return None;
    }
    let start = text[..at].iter().rposition(|c| ends(*c)).map_or(0, |i| i + 1);
    let end = text[at..].iter().position(|c| ends(*c)).map_or(text.len(), |i| at + i);
    let word: String = text[start..end].iter().collect();
    let link = &word[word.find("http")?..];
    openable(link.trim_end_matches(['.', ',', ')', ']', ';', ':', '!', '?']))
}

#[derive(Clone, Copy, PartialEq, Default)]
struct Style {
    color: Hsla,
    bold: bool,
    italic: bool,
    underline: bool,
    strike: bool,
}

impl Style {
    fn decorated(&self) -> bool {
        self.underline || self.strike
    }

    fn text_run(&self, len: usize) -> TextRun {
        TextRun {
            len,
            font: Font {
                family: FONT.into(),
                features: FontFeatures::disable_ligatures(),
                fallbacks: Some(FontFallbacks::from_fonts(vec!["Menlo".into(), "Apple Symbols".into()])),
                weight: if self.bold { FontWeight::BOLD } else { FontWeight::NORMAL },
                style: if self.italic { FontStyle::Italic } else { FontStyle::Normal },
            },
            color: self.color,
            background_color: None,
            underline: self.underline.then_some(UnderlineStyle {
                thickness: px(1.0),
                color: Some(self.color),
                wavy: false,
            }),
            strikethrough: self
                .strike
                .then_some(StrikethroughStyle { thickness: px(1.0), color: Some(self.color) }),
        }
    }
}

#[derive(Default)]
struct Run {
    line: usize,
    column: usize,
    cells: usize,
    text: String,
    style: Style,
    grouped: bool,
}

#[derive(Default)]
pub struct Frame {
    columns: usize,
    fills: Vec<(usize, usize, usize, Hsla)>,
    texts: Vec<(usize, usize, ShapedLine)>,
    shapes: Vec<(usize, usize, char, Hsla)>,
    cursor: Option<(usize, usize, CursorShape)>,
}

impl Frame {
    fn fill(&mut self, line: usize, column: usize, width: usize, color: Hsla) {
        if let Some(last) = self.fills.last_mut()
            && last.0 == line
            && last.1 + last.2 == column
            && last.3 == color
        {
            last.2 += width;
            return;
        }
        self.fills.push((line, column, width, color));
    }
}

/// Draws a session's screen and gives it its size.
struct Screen(Entity<Terminal>);

impl Element for Screen {
    type RequestLayoutState = ();
    type PrepaintState = (Frame, f32);

    fn id(&self) -> Option<ElementId> {
        None
    }

    fn source_location(&self) -> Option<&'static std::panic::Location<'static>> {
        None
    }

    fn request_layout(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        window: &mut Window,
        cx: &mut App,
    ) -> (LayoutId, ()) {
        let mut style = gpui::Style::default();
        style.size.width = relative(1.0).into();
        style.size.height = relative(1.0).into();
        (window.request_layout(style, [], cx), ())
    }

    fn prepaint(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut (),
        window: &mut Window,
        cx: &mut App,
    ) -> Self::PrepaintState {
        self.0.update(cx, |terminal, _| {
            terminal.fit(bounds);
            (terminal.frame(terminal.cell_width, window), terminal.cell_width)
        })
    }

    fn paint(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut (),
        (frame, cell_width): &mut Self::PrepaintState,
        window: &mut Window,
        cx: &mut App,
    ) {
        let cell = cell_size(*cell_width);
        let at = |line: usize, column: usize| {
            bounds.origin + point(cell.width * column as f32, cell.height * line as f32)
        };
        let (focused, theme, composing, focus) = {
            let terminal = self.0.read(cx);
            (
                terminal.focus.is_focused(window) && window.is_window_active(),
                terminal.theme,
                terminal.composing.clone(),
                terminal.focus.clone(),
            )
        };

        window.with_content_mask(Some(ContentMask { bounds }), |window| {
            for (line, column, width, color) in &frame.fills {
                let area = Bounds::new(at(*line, *column), size(cell.width * *width as f32, cell.height));
                window.paint_quad(fill(area, *color));
            }
            for (line, column, ch, color) in &frame.shapes {
                paint_shape(*ch, Bounds::new(at(*line, *column), cell), *color, window);
            }
            for (line, column, text) in &frame.texts {
                if let Err(err) =
                    text.paint(at(*line, *column), cell.height, TextAlign::Left, None, window, cx)
                {
                    eprintln!("bellboard: drawing a line of text failed: {err}");
                }
            }
            let Some((line, column, shape)) = frame.cursor else { return };
            let area = Bounds::new(at(line, column.min(frame.columns.saturating_sub(1))), cell);
            let ink = theme.ink;
            if let Some(text) = &composing {
                let style = Style { color: ink, underline: true, ..Style::default() };
                let shaped = window.text_system().shape_line(
                    text.clone().into(),
                    font_size(*cell_width),
                    &[style.text_run(text.len())],
                    None,
                );
                window.paint_quad(fill(Bounds::new(area.origin, size(shaped.width(), cell.height)), theme.stage));
                if let Err(err) = shaped.paint(area.origin, cell.height, TextAlign::Left, None, window, cx) {
                    eprintln!("bellboard: drawing composed text failed: {err}");
                }
                return;
            }
            let quad = match shape {
                _ if !focused => outline(area, ink.opacity(0.45), BorderStyle::Solid),
                CursorShape::Beam => fill(Bounds::new(area.origin, size(px(2.0), cell.height)), ink),
                CursorShape::Underline => fill(
                    Bounds::new(area.origin + point(px(0.0), cell.height - px(2.0)), size(cell.width, px(2.0))),
                    ink,
                ),
                _ => fill(area, ink.opacity(0.55)),
            };
            window.paint_quad(quad);
        });

        window.handle_input(&focus, ElementInputHandler::new(bounds, self.0.clone()), cx);
    }
}

fn paint_shape(ch: char, area: Bounds<Pixels>, color: Hsla, window: &mut Window) {
    let (w, h) = (f32::from(area.size.width), f32::from(area.size.height));
    let part = |x0: f32, y0: f32, x1: f32, y1: f32| {
        Bounds::new(area.origin + point(px(x0), px(y0)), size(px(x1 - x0), px(y1 - y0)))
    };
    if let Some((parts, solid)) = boxes::blocks(ch) {
        for [x0, y0, x1, y1] in parts {
            window.paint_quad(fill(part(x0 * w, y0 * h, x1 * w, y1 * h), color.opacity(solid)));
        }
        return;
    }
    let light = (w / 8.0).round().max(1.0);
    let (x, y) = (((w - light) / 2.0).floor(), ((h - light) / 2.0).floor());
    if let Some([up, right, down, left]) = boxes::arms(ch) {
        let thick = |weight: u8| light * weight as f32;
        if left > 0 {
            window.paint_quad(fill(part(0.0, y, x + light, y + thick(left)), color));
        }
        if right > 0 {
            window.paint_quad(fill(part(x, y, w, y + thick(right)), color));
        }
        if up > 0 {
            window.paint_quad(fill(part(x, 0.0, x + thick(up), y + light), color));
        }
        if down > 0 {
            window.paint_quad(fill(part(x, y, x + thick(down), h), color));
        }
        return;
    }
    if let Some((down, right)) = boxes::corner(ch) {
        let middle = area.origin + point(px(x + light / 2.0), px(y + light / 2.0));
        let radius = px((w / 2.0).min(h / 2.0) * 0.95);
        let end_y = if down { area.origin.y + area.size.height } else { area.origin.y };
        let end_x = if right { area.origin.x + area.size.width } else { area.origin.x };
        let step_y = if down { radius } else { -radius };
        let step_x = if right { radius } else { -radius };
        let mut path = PathBuilder::stroke(px(light));
        path.move_to(point(middle.x, end_y));
        path.line_to(point(middle.x, middle.y + step_y));
        path.curve_to(point(middle.x + step_x, middle.y), middle);
        path.line_to(point(end_x, middle.y));
        match path.build() {
            Ok(path) => window.paint_path(path, color),
            Err(err) => eprintln!("bellboard: drawing a corner failed: {err}"),
        }
    }
}

impl Render for Terminal {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .id("terminal")
            .key_context("Terminal")
            .track_focus(&self.focus)
            .size_full()
            .cursor(CursorStyle::IBeam)
            .on_key_down(cx.listener(Self::on_key))
            .on_mouse_down(MouseButton::Left, cx.listener(Self::on_mouse_down))
            .on_mouse_up(MouseButton::Left, cx.listener(Self::on_mouse_up))
            .on_mouse_up_out(MouseButton::Left, cx.listener(Self::on_mouse_up))
            .on_mouse_move(cx.listener(Self::on_mouse_move))
            .on_scroll(cx.listener(Self::on_scroll))
            .on_drop(cx.listener(|this, paths: &ExternalPaths, window, cx| {
                this.insert_paths(paths, cx);
                window.focus(&this.focus, cx);
            }))
            .child(Screen(cx.entity()))
    }
}

impl EntityInputHandler for Terminal {
    fn text_for_range(
        &mut self,
        _: Range<usize>,
        _: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        None
    }

    fn selected_text_range(
        &mut self,
        _: bool,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<UTF16Selection> {
        Some(UTF16Selection { range: 0..0, reversed: false })
    }

    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        self.composing.as_ref().map(|text| 0..text.encode_utf16().count())
    }

    fn unmark_text(&mut self, _: &mut Window, cx: &mut Context<Self>) {
        self.composing = None;
        cx.notify();
    }

    fn replace_text_in_range(
        &mut self,
        _: Option<Range<usize>>,
        text: &str,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.composing = None;
        self.type_bytes(text.as_bytes().to_vec(), cx);
    }

    fn replace_and_mark_text_in_range(
        &mut self,
        _: Option<Range<usize>>,
        text: &str,
        _: Option<Range<usize>>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.composing = (!text.is_empty()).then(|| text.to_string());
        cx.notify();
    }

    fn bounds_for_range(
        &mut self,
        _: Range<usize>,
        bounds: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        let cell = cell_size(self.cell_width);
        let cursor = self.term.lock().grid().cursor.point;
        let offset = point(cell.width * cursor.column.0 as f32, cell.height * cursor.line.0 as f32);
        Some(Bounds::new(bounds.origin + offset, cell))
    }

    fn character_index_for_point(
        &mut self,
        _: Point<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<usize> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::{link_in, openable, shell_quote};

    fn link(text: &str, at: usize) -> Option<String> {
        link_in(&text.chars().collect::<Vec<_>>(), at)
    }

    #[test]
    fn finds_the_link_under_the_pointer() {
        let text = "see (https://claude.com/code). and more";
        assert_eq!(link(text, 12).as_deref(), Some("https://claude.com/code"));
        assert_eq!(link(text, 1), None);
        assert_eq!(link(text, 33), None);
    }

    #[test]
    fn only_web_links_open() {
        assert_eq!(openable("file:///etc/passwd"), None);
        assert_eq!(openable("https://a.b").as_deref(), Some("https://a.b"));
        assert_eq!(link("httpx-thing", 2), None);
    }

    #[test]
    fn dropped_paths_are_safe_to_paste() {
        assert_eq!(shell_quote("/a/b-c.png"), "/a/b-c.png");
        assert_eq!(shell_quote("/a/my file's.png"), "'/a/my file'\\''s.png'");
    }
}

//! The window: the board of sessions on the left, and the ones you are looking at on the right,
//! arranged however you like. This file is what the board knows and does; `draw.rs` is how it looks.

mod draw;
mod talk;
#[cfg(test)]
mod tests;

use crate::claude::{self, Activity, History, Live};
use crate::flow::{self, News, Pull};
use crate::guest::{self, Act, Guest};
use crate::layout::{Divider, Layout, Node, Rect, Side, Zone, zone_at};
use crate::mac::{self, Host};
use crate::opener::{OpenNow, Opener, OpenerEvent, Pick};
use crate::sprite::{self, Pose};
use crate::store::{self, Saved, State};
use crate::term::{DEFAULT_CELL, Exited, Launch, Start, Terminal};
use crate::theme::{Look, Theme};
use gpui::prelude::*;
use gpui::*;
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

actions!(
    bellboard,
    [
        NewSession, CloseSession, ReopenSession, NextWaiting, NextSession, PreviousSession, LayOutAll,
        SplitRight, SplitDown, LookLeft, LookRight, LookUp, LookDown, Enlarge, TakeOutOfView, Talk, SendSpoken,
        DropSpoken, ToggleLook, ToggleSound, ToggleBuddy, ZoomIn, ZoomOut, ZoomReset, Copy, Paste, Quit, Agree,
        Cancel, Minimize
    ]
);

#[derive(Clone, PartialEq, Debug, Action)]
#[action(namespace = bellboard, no_json)]
pub struct GoTo(pub usize);

struct Row {
    key: u64,
    saved: Saved,
    terminal: Option<Entity<Terminal>>,
    live: Option<Live>,
    activity: Option<Activity>,
    unseen: bool,
    rang: Option<Instant>,
    /// When it last finished, for a moment's celebration.
    cheered: Option<Instant>,
    ended: Option<Ended>,
    _exit: Option<Subscription>,
}

struct Ended {
    code: Option<i32>,
    /// Never started, because the same conversation is open somewhere else.
    elsewhere: bool,
    last_words: String,
}

/// A session running in some other window. The board can watch it but not draw it.
struct Outside {
    live: Live,
    guest: Guest,
    activity: Activity,
    unseen: bool,
    rang: Option<Instant>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Selected {
    Nothing,
    Row(u64),
    Outside(u32),
}

#[derive(Clone, Copy, PartialEq)]
enum Ask {
    Close(u64),
    Quit,
}

enum Sheet {
    Opener(Entity<Opener>, #[allow(dead_code)] Subscription),
    Ask(Ask),
}

/// A session being dragged, from the sidebar or by its header.
struct Dragged(u64);

/// A divider being dragged.
struct Dividing(Divider);

/// Where a dragged session would go if let go now.
#[derive(Clone, Copy, PartialEq, Debug)]
struct Landing {
    key: u64,
    target: u64,
    zone: Zone,
}

pub struct Board {
    rows: Vec<Row>,
    outside: Vec<Outside>,
    selected: Selected,
    layout: Layout,
    /// The pane last looked at, which the next session opened will take.
    pane: Option<u64>,
    /// The arrangement to go back to, while everything is laid out.
    before: Option<Layout>,
    /// One pane fills the stage for now; the others keep their places.
    enlarged: bool,
    /// Where the session about to be chosen will go.
    split: Option<(u64, Side)>,
    landing: Option<Landing>,
    voice: Option<talk::Voice>,
    sheet: Option<Sheet>,
    history: History,
    closed: Vec<(usize, Saved)>,
    next_key: u64,
    host: Option<(u32, Host)>,
    moving: Option<u32>,
    notice: Option<(String, Instant)>,
    /// One beat for every pixel person, so all of them move on the same redraw.
    tick: u64,
    bellhop: Pose,
    briefly: Option<(Pose, Instant)>,
    hide_buddy: bool,
    muted: bool,
    look: Look,
    theme: Theme,
    cell_width: f32,
    active: bool,
    focus: FocusHandle,
    window_bounds: Option<[f32; 4]>,
    _tasks: Vec<Task<()>>,
    _watching: Vec<Subscription>,
}

impl Board {
    pub fn new(state: State, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let theme = Theme::of(state.look, window.appearance());
        let watch = cx.spawn(async move |this, cx| {
            let folder = claude::config_dir().join("sessions");
            loop {
                let folder = folder.clone();
                let live = cx
                    .background_spawn(async move {
                        let mut live = claude::read_live(&folder);
                        live.retain(|session| claude::is_running(session.pid));
                        live
                    })
                    .await;
                if this.update(cx, |this: &mut Self, cx| this.look_at(live, cx)).is_err() {
                    break;
                }
                cx.background_executor().timer(Duration::from_millis(400)).await;
            }
        });
        // "Working for 4 min" has to become 5 without anything else happening.
        let minutes = cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_secs(30)).await;
                if this.update(cx, |_: &mut Self, cx| cx.notify()).is_err() {
                    break;
                }
            }
        });
        let beat = cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_millis(260)).await;
                if this.update(cx, |this: &mut Self, cx| this.beat(cx)).is_err() {
                    break;
                }
            }
        });
        let watching = vec![
            cx.observe_window_activation(window, |this, window, cx| {
                this.active = window.is_window_active();
                this.settle(cx);
            }),
            cx.observe_window_appearance(window, |this, window, cx| this.retheme(window, cx)),
            cx.observe_window_bounds(window, |this, window, _| {
                let bounds = window.bounds();
                this.window_bounds = Some([
                    bounds.origin.x.into(),
                    bounds.origin.y.into(),
                    bounds.size.width.into(),
                    bounds.size.height.into(),
                ]);
            }),
        ];
        let mut board = Self {
            rows: Vec::new(),
            outside: Vec::new(),
            selected: Selected::Nothing,
            layout: Layout::default(),
            pane: None,
            before: None,
            enlarged: false,
            split: None,
            landing: None,
            voice: None,
            sheet: None,
            history: History::default(),
            closed: Vec::new(),
            next_key: 0,
            host: None,
            moving: None,
            notice: None,
            tick: 0,
            bellhop: Pose::Sleep,
            briefly: None,
            hide_buddy: state.hide_buddy,
            muted: state.muted,
            look: state.look,
            theme,
            cell_width: state.cell_width.unwrap_or(DEFAULT_CELL).clamp(6.0, 14.0),
            active: window.is_window_active(),
            focus: cx.focus_handle(),
            window_bounds: state.window,
            _tasks: vec![watch, minutes, beat],
            _watching: watching,
        };
        for saved in state.sessions {
            board.add_row(saved);
        }
        board.refresh_history(cx);
        // Only the sessions left on show are started. The rest wake when opened: each one is a few
        // hundred megabytes.
        board.layout = state.layout.renamed(|index| board.rows.get(index as usize).map(|row| row.key));
        if let Some(key) = board.rows.get(state.selected).map(|row| row.key) {
            for key in board.layout.keys() {
                board.wake(key, cx);
            }
            board.select(Selected::Row(key), window, cx);
        }
        board.focus_stage(window, cx);
        board
    }

    fn staying(&self) -> Vec<Guest> {
        let ours = self.rows.iter().filter_map(|row| row.saved.guest);
        ours.chain(self.outside.iter().map(|outside| outside.guest)).collect()
    }

    fn add_row(&mut self, mut saved: Saved) -> u64 {
        saved.guest = saved.guest.or_else(|| Some(Guest::choose(&saved.cwd, &self.staying())));
        let key = self.next_key;
        self.next_key += 1;
        self.rows.push(Row {
            key,
            saved,
            terminal: None,
            live: None,
            activity: None,
            unseen: false,
            rang: None,
            cheered: None,
            ended: None,
            _exit: None,
        });
        key
    }

    fn row(&self, key: u64) -> Option<&Row> {
        self.rows.iter().find(|row| row.key == key)
    }

    fn row_mut(&mut self, key: u64) -> Option<&mut Row> {
        self.rows.iter_mut().find(|row| row.key == key)
    }

    fn selected_terminal(&self) -> Option<Entity<Terminal>> {
        match self.selected {
            Selected::Row(key) => self.row(key)?.terminal.clone(),
            _ => None,
        }
    }

    pub fn save(&self) {
        let selected = match self.selected {
            Selected::Row(key) => self.rows.iter().position(|row| row.key == key).unwrap_or(0),
            _ => 0,
        };
        let state = State {
            sessions: self.rows.iter().map(|row| row.saved.clone()).collect(),
            selected,
            window: self.window_bounds,
            cell_width: Some(self.cell_width),
            muted: self.muted,
            look: self.look,
            hide_buddy: self.hide_buddy,
            // Laying everything out is a glance, not an arrangement, and would start every session
            // on the next launch.
            layout: self
                .before
                .as_ref()
                .unwrap_or(&self.layout)
                .renamed(|key| self.rows.iter().position(|row| row.key == key).map(|index| index as u64)),
        };
        if let Err(err) = store::save(&store::dir(), &state) {
            eprintln!("bellboard: saving the board failed: {err}");
        }
    }

    fn refresh_history(&self, cx: &mut Context<Self>) {
        cx.spawn(async move |this, cx| {
            let history =
                cx.background_spawn(async { claude::load_history(&claude::config_dir()) }).await;
            this.update(cx, |this, cx| {
                this.history = history;
                if let Some(Sheet::Opener(opener, _)) = &this.sheet {
                    let history = this.offered_history();
                    opener.update(cx, |opener, cx| opener.set_history(history, cx));
                }
            })
            .ok();
        })
        .detach();
    }

    /// A conversation that is already running must not be offered again: two copies would write
    /// over each other.
    fn offered_history(&self) -> History {
        let mut history = self.history.clone();
        history.conversations.retain(|past| {
            !self.rows.iter().any(|row| row.saved.session_id == past.session_id)
                && !self.outside.iter().any(|outside| outside.live.session_id == past.session_id)
        });
        history
    }

    // Starting and ending

    fn wake(&mut self, key: u64, cx: &mut Context<Self>) {
        let (cell_width, theme) = (self.cell_width, self.theme);
        let Some(row) = self.rows.iter_mut().find(|row| row.key == key) else { return };
        if row.terminal.is_some() {
            return;
        }
        // Read afresh rather than trusting the last look: on launch there has not been one yet, and
        // two copies of one conversation would write over each other.
        let open_elsewhere = claude::read_live(&claude::config_dir().join("sessions"))
            .iter()
            .any(|live| live.session_id == row.saved.session_id && claude::is_running(live.pid));
        if open_elsewhere {
            row.ended = Some(Ended { code: None, elsewhere: true, last_words: String::new() });
            cx.notify();
            return;
        }
        let transcript =
            claude::transcript_path(&claude::config_dir(), &row.saved.cwd, &row.saved.session_id);
        // A session closed before its first message left nothing to resume, so it starts afresh.
        let start = if transcript.is_file() {
            Start::Resume(&row.saved.session_id)
        } else {
            Start::New(&row.saved.session_id)
        };
        match Launch::start(start, &row.saved.cwd, cell_width) {
            Ok(launch) => {
                let terminal = cx.new(|cx| Terminal::new(launch, cell_width, theme, cx));
                row._exit = Some(cx.subscribe(&terminal, move |this, terminal, _: &Exited, cx| {
                    let (code, last_words) = {
                        let terminal = terminal.read(cx);
                        (terminal.exit_code.flatten(), terminal.text())
                    };
                    if let Some(row) = this.row_mut(key) {
                        row.terminal = None;
                        row.live = None;
                        row.activity = None;
                        row.ended = Some(Ended { code, elsewhere: false, last_words });
                    }
                    this.settle(cx);
                }));
                row.terminal = Some(terminal);
                row.ended = None;
            }
            Err(err) => {
                eprintln!("bellboard: starting a session failed: {err}");
                row.ended = Some(Ended { code: None, elsewhere: false, last_words: err.to_string() });
            }
        }
        cx.notify();
    }

    fn open_folder(&mut self, cwd: PathBuf, window: &mut Window, cx: &mut Context<Self>) {
        let session_id = uuid::Uuid::new_v4().to_string();
        let key = self.add_row(Saved { session_id, cwd, name: None, guest: None });
        self.select(Selected::Row(key), window, cx);
    }

    fn open_saved(&mut self, saved: Saved, window: &mut Window, cx: &mut Context<Self>) {
        let existing = self.rows.iter().find(|row| row.saved.session_id == saved.session_id);
        let key = match existing.map(|row| row.key) {
            Some(key) => key,
            None => self.add_row(saved),
        };
        self.select(Selected::Row(key), window, cx);
    }

    fn close(&mut self, key: u64, window: &mut Window, cx: &mut Context<Self>) {
        let Some(at) = self.rows.iter().position(|row| row.key == key) else { return };
        let beside = self.beside(key);
        let row = self.rows.remove(at);
        self.layout.remove(key);
        if let Some(before) = &mut self.before {
            before.remove(key);
        }
        if self.voice.as_ref().is_some_and(|voice| voice.key == key) {
            self.voice = None;
        }
        let name = claude::folder_name(&row.saved.cwd);
        self.closed.push((at, row.saved));
        self.tell(format!("Closed {name}. ⇧⌘T brings it back."), cx);
        if self.selected == Selected::Row(key) {
            let next = self.rows.get(at).or(self.rows.last()).map(|row| row.key);
            // The neighbour is shown but not woken: closing one session should not start another.
            let next = next.filter(|key| self.row(*key).is_some_and(|row| row.terminal.is_some()));
            match beside.or(next) {
                Some(key) => self.select(Selected::Row(key), window, cx),
                None => {
                    self.selected = Selected::Nothing;
                    window.focus(&self.focus, cx);
                }
            }
        }
        self.save();
        self.settle(cx);
    }

    fn ask_close(&mut self, key: u64, window: &mut Window, cx: &mut Context<Self>) {
        let busy = self
            .row(key)
            .and_then(|row| row.activity)
            .is_some_and(|activity| activity != Activity::Ready);
        if busy {
            self.sheet = Some(Sheet::Ask(Ask::Close(key)));
            window.focus(&self.focus, cx);
            cx.notify();
        } else {
            self.close(key, window, cx);
        }
    }

    pub fn ask_quit(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.unfinished() == 0 {
            self.save();
            cx.quit();
            return;
        }
        self.sheet = Some(Sheet::Ask(Ask::Quit));
        window.focus(&self.focus, cx);
        cx.notify();
    }

    fn unfinished(&self) -> usize {
        self.rows
            .iter()
            .filter(|row| row.activity.is_some_and(|activity| activity != Activity::Ready))
            .count()
    }

    // Watching

    fn look_at(&mut self, live: Vec<Live>, cx: &mut Context<Self>) {
        let mut changed = false;
        let mut save = false;
        let mut heard = Vec::new();
        let mut ours = Vec::new();
        let focused = self.focused_row();
        let visible = self.on_show();
        for row in &mut self.rows {
            let Some(pid) = row.terminal.as_ref().map(|terminal| terminal.read(cx).pid) else { continue };
            ours.push(pid);
            let Some(found) = live.iter().find(|session| session.pid == pid) else {
                // Claude reports nothing until its first question, whether to trust the folder, is
                // answered. Reading the screen is the only way to know it is asking.
                let asking = row.activity.is_none()
                    && row.terminal.as_ref().is_some_and(|terminal| terminal.read(cx).asks_for_trust());
                if asking {
                    row.activity = Some(Activity::NeedsAnswer);
                    row.rang = Some(Instant::now());
                    changed = true;
                }
                continue;
            };
            if row.live.as_ref() == Some(found) {
                continue;
            }
            changed = true;
            let after = found.activity();
            if let Some(news) = flow::news(row.activity, after) {
                if news == News::NeedsYou {
                    row.rang = Some(Instant::now());
                }
                if news == News::Finished {
                    row.cheered = Some(Instant::now());
                }
                if !visible.contains(&row.key) {
                    row.unseen = true;
                }
                // One in view but not typed in still rings when it is stuck: eyes are elsewhere.
                if focused != Some(row.key) && (news == News::NeedsYou || !visible.contains(&row.key)) {
                    heard.push((row.key, news, claude::folder_name(&row.saved.cwd)));
                }
            }
            if after == Activity::Working {
                row.unseen = false;
            }
            row.activity = Some(after);
            // `/clear` and `/resume` change which conversation this is.
            let title = found.title().map(String::from);
            if row.saved.session_id != found.session_id {
                row.saved.session_id = found.session_id.clone();
                row.saved.name = title;
                save = true;
            } else if title.is_some() && row.saved.name != title {
                row.saved.name = title;
                save = true;
            }
            row.live = Some(found.clone());
        }

        let mut outside = Vec::new();
        for session in live {
            if ours.contains(&session.pid) || session.kind.as_deref().is_some_and(|kind| kind != "interactive") {
                continue;
            }
            let after = session.activity();
            let before = self.outside.iter().find(|outside| outside.live.pid == session.pid);
            let news = flow::news(before.map(|outside| outside.activity), after);
            changed |= before.is_none_or(|outside| outside.live != session);
            let mut rang = before.and_then(|outside| outside.rang);
            if news == Some(News::NeedsYou) {
                rang = Some(Instant::now());
            }
            let unseen = match news {
                Some(News::Finished) => true,
                _ => after == Activity::Ready && before.is_some_and(|outside| outside.unseen),
            };
            let guest = before.map(|outside| outside.guest).unwrap_or_else(|| {
                let mut staying: Vec<Guest> = self.staying();
                staying.extend(outside.iter().map(|outside: &Outside| outside.guest));
                Guest::choose(&session.cwd, &staying)
            });
            outside.push(Outside { activity: after, guest, unseen, rang, live: session });
        }
        changed |= outside.len() != self.outside.len();
        self.outside = outside;
        if let Selected::Outside(pid) = self.selected
            && !self.outside.iter().any(|outside| outside.live.pid == pid)
        {
            self.selected = Selected::Nothing;
            changed = true;
        }

        for (key, news, name) in heard {
            self.announce(key, news, name, cx);
        }
        if save {
            self.save();
        }
        if changed {
            self.settle(cx);
        }
    }

    /// The one being typed in.
    fn focused_row(&self) -> Option<u64> {
        match self.selected {
            Selected::Row(key) if self.active => Some(key),
            _ => None,
        }
    }

    /// Every session in view, whether or not it is the one being typed in.
    fn on_show(&self) -> Vec<u64> {
        match self.selected {
            Selected::Row(key) if self.active && self.enlarged => vec![key],
            Selected::Row(_) if self.active => self.layout.keys(),
            _ => Vec::new(),
        }
    }

    fn announce(&mut self, key: u64, news: News, name: String, cx: &mut Context<Self>) {
        if news == News::Finished {
            self.briefly = Some((Pose::Cheer, Instant::now()));
        } else if !self.muted {
            mac::ring();
        }
        if !self.active {
            let detail = self.row(key).and_then(|row| row.saved.name.clone()).unwrap_or_default();
            let title = match news {
                News::NeedsYou => format!("{name} needs you"),
                News::Finished => format!("{name} finished"),
            };
            cx.show_system_notification(SystemNotification {
                tag: format!("session-{key}").into(),
                title: title.into(),
                body: detail.into(),
                actions: Vec::new(),
            });
        }
    }

    pub fn answer_notification(&mut self, tag: &str, window: &mut Window, cx: &mut Context<Self>) {
        let key = tag.strip_prefix("session-").and_then(|key| key.parse().ok());
        if let Some(key) = key.filter(|key| self.row(*key).is_some()) {
            self.select(Selected::Row(key), window, cx);
        }
    }

    /// Brings everything that follows from the sessions' states into line with them.
    fn settle(&mut self, cx: &mut Context<Self>) {
        for key in self.on_show() {
            if self.row_mut(key).is_some_and(|row| std::mem::take(&mut row.unseen)) {
                cx.dismiss_system_notification(&format!("session-{key}")).detach();
            }
        }
        // Words still being spoken are kept if their session goes out of view.
        if self.voice.as_ref().is_some_and(|voice| !self.layout.contains(voice.key)) {
            self.finish_talking(false, cx);
        }
        let shown = self.selected_terminal();
        let watching = self.active && self.sheet.is_none();
        for row in &self.rows {
            if let Some(terminal) = &row.terminal {
                let focused = watching && shown.as_ref() == Some(terminal);
                terminal.update(cx, |terminal, _| terminal.tell_focus(focused));
            }
        }
        let pulls = self.pulls();
        let needing = pulls.iter().filter(|pull| **pull == Pull::NeedsYou).count();
        mac::dock_badge(needing);
        let activities: Vec<Activity> = self
            .rows
            .iter()
            .filter_map(|row| row.activity)
            .chain(self.outside.iter().map(|outside| outside.activity))
            .collect();
        self.bellhop = if needing > 0 {
            Pose::Ring
        } else if activities.contains(&Activity::Working) {
            Pose::Walk
        } else if activities.is_empty() {
            Pose::Sleep
        } else {
            Pose::Idle
        };
        cx.notify();
    }

    fn pose(&self) -> Pose {
        match self.briefly {
            Some((pose, since)) if since.elapsed() < Duration::from_secs(2) => pose,
            _ => self.bellhop,
        }
    }

    fn act(&self, row: &Row) -> Act {
        if self.voice.as_ref().is_some_and(|voice| voice.key == row.key) {
            return Act::Listen;
        }
        let cheering = row.cheered.is_some_and(|since| since.elapsed() < Duration::from_secs(3));
        act(row.activity, row.terminal.is_some(), row.unseen || cheering)
    }

    /// Moves every pixel person on by one step, redrawing only if one of them looks different.
    fn beat(&mut self, cx: &mut Context<Self>) {
        if self.hide_buddy || cx.reduce_motion() {
            return;
        }
        let guests: Vec<(Guest, Act)> = self
            .rows
            .iter()
            .filter_map(|row| Some((row.saved.guest?, self.act(row))))
            .chain(self.outside.iter().map(|one| (one.guest, act(Some(one.activity), true, one.unseen))))
            .collect();
        // In the background only someone who is busy or calling is worth the redraw.
        let quiet = |act: Act| matches!(act, Act::Rest | Act::Sleep);
        if !self.active && guests.iter().all(|(_, act)| quiet(*act)) {
            return;
        }
        let pose = self.pose();
        let (now, next) = (self.tick, self.tick + 1);
        let moved = sprite::draw(pose, now) != sprite::draw(pose, next)
            || guests.iter().any(|(one, act)| guest::draw(*one, *act, now) != guest::draw(*one, *act, next));
        self.tick = next;
        if moved {
            cx.notify();
        }
    }

    /// Every session in board order, with how strongly it calls for attention.
    fn pulls(&self) -> Vec<Pull> {
        let pull = |activity: Option<Activity>, unseen: bool| match activity {
            Some(activity) if activity.needs_you() => Pull::NeedsYou,
            Some(Activity::Ready) if unseen => Pull::Finished,
            _ => Pull::None,
        };
        self.rows
            .iter()
            .map(|row| pull(row.activity, row.unseen))
            .chain(self.outside.iter().map(|outside| pull(Some(outside.activity), outside.unseen)))
            .collect()
    }

    fn places(&self) -> Vec<Selected> {
        self.rows
            .iter()
            .map(|row| Selected::Row(row.key))
            .chain(self.outside.iter().map(|outside| Selected::Outside(outside.live.pid)))
            .collect()
    }

    // Moving around

    fn select(&mut self, selected: Selected, window: &mut Window, cx: &mut Context<Self>) {
        self.selected = selected;
        self.sheet = None;
        self.landing = None;
        let split = self.split.take();
        match selected {
            Selected::Row(key) => {
                if self.row(key).is_some_and(|row| row.ended.is_none()) {
                    self.wake(key, cx);
                }
                self.bring_into_view(key, split, window);
                self.pane = Some(key);
                self.save();
            }
            Selected::Outside(pid) => {
                if let Some(outside) = self.outside.iter_mut().find(|outside| outside.live.pid == pid) {
                    outside.unseen = false;
                }
                self.host = None;
                cx.spawn(async move |this, cx| {
                    let host = cx.background_spawn(async move { mac::host_of(pid) }).await;
                    this.update(cx, |this, cx| {
                        this.host = Some((pid, host));
                        cx.notify();
                    })
                    .ok();
                })
                .detach();
            }
            Selected::Nothing => {}
        }
        self.focus_stage(window, cx);
        self.settle(cx);
    }

    /// Finds a place for a session: where a split was asked for, or its own place if it has one, or
    /// the place of the pane last looked at.
    fn bring_into_view(&mut self, key: u64, split: Option<(u64, Side)>, window: &Window) {
        if let Some((target, side)) = split.filter(|(target, _)| *target != key && self.layout.contains(*target)) {
            self.enlarged = false;
            self.layout.place(target, side, key);
        } else if self.layout.contains(key) {
            // Already there: looking at it is enough.
        } else if self.before.is_some() {
            self.layout = self.everything(window);
        } else {
            let panes = self.layout.keys();
            match self.pane.filter(|pane| panes.contains(pane)).or(panes.first().copied()) {
                Some(pane) => self.layout.swap(pane, key),
                None => self.layout = Layout(Some(Node::Pane(key))),
            }
        }
    }

    fn focus_stage(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let focus = match self.selected_terminal() {
            Some(terminal) => terminal.read(cx).focus.clone(),
            None => self.focus.clone(),
        };
        window.focus(&focus, cx);
    }

    /// Another pane to look at when this one goes: the nearest, else any.
    fn beside(&self, key: u64) -> Option<u64> {
        if !self.layout.contains(key) {
            return None;
        }
        [Side::Left, Side::Above, Side::Right, Side::Below]
            .into_iter()
            .find_map(|side| self.layout.neighbour(key, side))
            .or_else(|| self.layout.keys().into_iter().find(|other| *other != key))
    }

    // Arranging

    fn everything(&self, window: &Window) -> Layout {
        let awake: Vec<u64> = self.rows.iter().filter(|row| row.terminal.is_some()).map(|row| row.key).collect();
        let stage = draw::stage_size(window);
        Layout::grid(&awake, stage.width.into(), stage.height.into())
    }

    fn lay_out_all(&mut self, _: &LayOutAll, window: &mut Window, cx: &mut Context<Self>) {
        self.enlarged = false;
        if let Some(before) = self.before.take() {
            self.layout = before;
            return self.select(self.selected, window, cx);
        }
        let all = self.everything(window);
        let keys = all.keys();
        if keys.len() < 2 {
            return self.tell("Open a second session and this puts them side by side.".into(), cx);
        }
        self.before = Some(std::mem::replace(&mut self.layout, all));
        let looking = self.pane.filter(|pane| keys.contains(pane)).unwrap_or(keys[0]);
        self.select(Selected::Row(looking), window, cx);
    }

    fn split(&mut self, side: Side, window: &mut Window, cx: &mut Context<Self>) {
        let Selected::Row(key) = self.selected else { return self.show_opener(window, cx) };
        self.sheet = None;
        self.show_opener(window, cx);
        self.split = Some((key, side));
    }

    fn look(&mut self, side: Side, window: &mut Window, cx: &mut Context<Self>) {
        if let Selected::Row(key) = self.selected
            && let Some(next) = self.layout.neighbour(key, side)
        {
            self.select(Selected::Row(next), window, cx);
        }
    }

    fn enlarge(&mut self, _: &Enlarge, _: &mut Window, cx: &mut Context<Self>) {
        self.enlarged = !self.enlarged && self.layout.keys().len() > 1;
        self.settle(cx);
    }

    /// The session keeps running; only its pane goes.
    fn take_out_of_view(&mut self, key: u64, window: &mut Window, cx: &mut Context<Self>) {
        let Some(next) = self.beside(key) else { return };
        self.layout.remove(key);
        self.enlarged = false;
        self.select(Selected::Row(next), window, cx);
    }

    fn drag_over(&mut self, event: &DragMoveEvent<Dragged>, cx: &mut Context<Self>) {
        let key = event.drag(cx).0;
        let landing = self.landing_at(key, event.event.position, event.bounds);
        if landing.is_some() {
            self.enlarged = false;
        }
        if landing != self.landing {
            self.landing = landing;
            cx.notify();
        }
    }

    fn landing_at(&self, key: u64, at: Point<Pixels>, stage: Bounds<Pixels>) -> Option<Landing> {
        if !stage.contains(&at) || !matches!(self.selected, Selected::Row(_)) {
            return None;
        }
        let (x, y): (f32, f32) = ((at.x - stage.origin.x).into(), (at.y - stage.origin.y).into());
        let (w, h): (f32, f32) = (stage.size.width.into(), stage.size.height.into());
        let (panes, _) = self.layout.measure(w, h);
        let within = |r: &Rect| x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h;
        let (target, rect) = panes.into_iter().find(|(own, rect)| *own != key && within(rect))?;
        let zone = zone_at((x - rect.x) / rect.w, (y - rect.y) / rect.h);
        let landing = Landing { key, target, zone };
        // A pane too small to read in is no use to anyone.
        let roomy = self.landing_rect(landing, w, h).is_some_and(|rect| rect.w >= 280.0 && rect.h >= 150.0);
        Some(if roomy { landing } else { Landing { zone: Zone::Swap, ..landing } })
    }

    /// Exactly where the session will be, found by trying it.
    fn landing_rect(&self, landing: Landing, w: f32, h: f32) -> Option<Rect> {
        let mut layout = self.layout.clone();
        let wanted = match landing.zone {
            Zone::Beside(side) => {
                layout.place(landing.target, side, landing.key);
                landing.key
            }
            Zone::Swap => landing.target,
        };
        layout.measure(w, h).0.into_iter().find(|(key, _)| *key == wanted).map(|(_, rect)| rect)
    }

    fn land(&mut self, key: u64, window: &mut Window, cx: &mut Context<Self>) {
        match self.landing.take() {
            Some(Landing { target, zone: Zone::Beside(side), .. }) => self.split = Some((target, side)),
            Some(Landing { target, zone: Zone::Swap, .. }) => self.layout.swap(target, key),
            None => {}
        }
        self.select(Selected::Row(key), window, cx);
    }

    fn drag_divider(&mut self, event: &DragMoveEvent<Dividing>, cx: &mut Context<Self>) {
        let Divider { path, index, across, start, length, .. } = &event.drag(cx).0;
        let (at, stage) = (event.event.position, event.bounds.origin);
        let along: f32 = if *across { (at.x - stage.x).into() } else { (at.y - stage.y).into() };
        self.layout.drag(path, *index, (along - start) / length);
        cx.notify();
    }

    /// Puts a session at another's place in the sidebar.
    fn reorder(&mut self, key: u64, onto: u64, cx: &mut Context<Self>) {
        let place = |rows: &[Row], key| rows.iter().position(|row| row.key == key);
        if let (Some(from), Some(to)) = (place(&self.rows, key), place(&self.rows, onto)) {
            let row = self.rows.remove(from);
            self.rows.insert(to, row);
            self.save();
            cx.notify();
        }
    }

    fn next_waiting(&mut self, _: &NextWaiting, window: &mut Window, cx: &mut Context<Self>) {
        let places = self.places();
        let current = places.iter().position(|place| *place == self.selected);
        match flow::next_to_visit(&self.pulls(), current) {
            Some(index) => self.select(places[index], window, cx),
            None => {
                self.briefly = Some((Pose::Hello, Instant::now()));
                self.tell("Nobody is waiting.".into(), cx);
            }
        }
    }

    fn step(&mut self, by: isize, window: &mut Window, cx: &mut Context<Self>) {
        let places = self.places();
        if places.is_empty() {
            return;
        }
        let next = match places.iter().position(|place| *place == self.selected) {
            Some(at) => (at as isize + by).rem_euclid(places.len() as isize) as usize,
            None => 0,
        };
        self.select(places[next], window, cx);
    }

    fn show_opener(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if matches!(self.sheet, Some(Sheet::Opener(..))) {
            return self.put_away(window, cx);
        }
        let open_now = self
            .rows
            .iter()
            .map(|row| OpenNow {
                key: row.key,
                name: claude::folder_name(&row.saved.cwd),
                detail: row.saved.name.clone().unwrap_or_default(),
            })
            .collect();
        let (history, theme) = (self.offered_history(), self.theme);
        let opener = cx.new(|cx| Opener::new(open_now, history, theme, cx));
        window.focus(&opener.read(cx).focus.clone(), cx);
        self.split = None;
        let picked = cx.subscribe_in(&opener, window, |this, _, event: &OpenerEvent, window, cx| match event {
            OpenerEvent::Dismissed => this.put_away(window, cx),
            OpenerEvent::Picked(pick) => this.pick(pick.clone(), window, cx),
        });
        self.sheet = Some(Sheet::Opener(opener, picked));
        self.refresh_history(cx);
        self.settle(cx);
    }

    fn put_away(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.sheet = None;
        self.split = None;
        self.focus_stage(window, cx);
        self.settle(cx);
    }

    fn pick(&mut self, pick: Pick, window: &mut Window, cx: &mut Context<Self>) {
        match pick {
            Pick::Go(key) => self.select(Selected::Row(key), window, cx),
            Pick::Folder(path) => self.open_folder(path, window, cx),
            Pick::Resume(past) => {
                let saved = Saved { session_id: past.session_id, cwd: past.cwd, name: Some(past.title), guest: None };
                self.open_saved(saved, window, cx);
            }
            Pick::Browse => {
                let split = self.split;
                self.put_away(window, cx);
                let chosen = cx.prompt_for_paths(PathPromptOptions {
                    files: false,
                    directories: true,
                    multiple: false,
                    prompt: Some("Start here".into()),
                });
                cx.spawn_in(window, async move |this, cx| {
                    let path = match chosen.await {
                        Ok(Ok(Some(paths))) => paths.into_iter().next(),
                        Ok(Err(err)) => {
                            eprintln!("bellboard: choosing a folder failed: {err}");
                            None
                        }
                        _ => None,
                    };
                    if let Some(path) = path {
                        this.update_in(cx, |this, window, cx| {
                            this.split = split;
                            this.open_folder(path, window, cx);
                        })
                        .ok();
                    }
                })
                .detach();
            }
        }
    }

    fn show_outside(&mut self, cx: &mut Context<Self>) {
        let Some((_, host)) = self.host.clone() else { return };
        cx.spawn(async move |this, cx| {
            let shown = cx.background_spawn(async move { mac::show(&host) }).await;
            if let Err(problem) = shown {
                this.update(cx, |this, cx| this.tell(problem, cx)).ok();
            }
        })
        .detach();
    }

    /// Ends the session in its own window, then carries the conversation on here. Only offered
    /// between turns, so no work is interrupted.
    fn move_here(&mut self, pid: u32, window: &mut Window, cx: &mut Context<Self>) {
        let Some(outside) = self.outside.iter().find(|outside| outside.live.pid == pid) else { return };
        if outside.activity != Activity::Ready || self.moving.is_some() {
            return;
        }
        let (live, guest) = (outside.live.clone(), outside.guest);
        self.moving = Some(pid);
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let ended = cx
                .background_spawn(async move {
                    if unsafe { libc::kill(pid as i32, libc::SIGTERM) } != 0 {
                        return !claude::is_running(pid);
                    }
                    for _ in 0..80 {
                        if !claude::is_running(pid) {
                            return true;
                        }
                        std::thread::sleep(Duration::from_millis(100));
                    }
                    false
                })
                .await;
            this.update_in(cx, |this, window, cx| {
                this.moving = None;
                if ended {
                    let saved = Saved {
                        cwd: live.cwd.clone(),
                        name: live.title().map(String::from),
                        session_id: live.session_id,
                        guest: Some(guest),
                    };
                    this.open_saved(saved, window, cx);
                } else {
                    this.tell("It did not close. Exit it in its own window, then press ⌘N.".into(), cx);
                }
            })
            .ok();
        })
        .detach();
    }

    // Preferences

    fn retheme(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.wear(Theme::of(self.look, window.appearance()), cx);
    }

    fn wear(&mut self, theme: Theme, cx: &mut Context<Self>) {
        self.theme = theme;
        for row in &self.rows {
            if let Some(terminal) = &row.terminal {
                terminal.update(cx, |terminal, cx| terminal.wear(theme, cx));
            }
        }
        if let Some(Sheet::Opener(opener, _)) = &self.sheet {
            opener.update(cx, |opener, cx| {
                opener.theme = theme;
                cx.notify();
            });
        }
        self.settle(cx);
    }

    fn zoom(&mut self, cell_width: f32, cx: &mut Context<Self>) {
        self.cell_width = cell_width.clamp(6.0, 14.0);
        let cell_width = self.cell_width;
        for row in &self.rows {
            if let Some(terminal) = &row.terminal {
                terminal.update(cx, |terminal, cx| {
                    terminal.cell_width = cell_width;
                    cx.notify();
                });
            }
        }
        self.save();
        cx.notify();
    }

    fn agree(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        match self.sheet.take() {
            Some(Sheet::Ask(Ask::Close(key))) => {
                self.close(key, window, cx);
                self.focus_stage(window, cx);
            }
            Some(Sheet::Ask(Ask::Quit)) => {
                self.save();
                cx.quit();
            }
            other => self.sheet = other,
        }
    }

    fn tell(&mut self, words: String, cx: &mut Context<Self>) {
        let until = Instant::now() + Duration::from_secs(4);
        self.notice = Some((words, until));
        cx.notify();
        cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_millis(4050)).await;
            this.update(cx, |this, cx| {
                if this.notice.as_ref().is_some_and(|(_, until)| Instant::now() >= *until) {
                    this.notice = None;
                    cx.notify();
                }
            })
            .ok();
        })
        .detach();
    }
}

fn act(activity: Option<Activity>, awake: bool, finished: bool) -> Act {
    match activity {
        Some(activity) if activity.needs_you() => Act::Wave,
        Some(Activity::Working) => Act::Work,
        Some(_) if finished => Act::Cheer,
        Some(_) => Act::Rest,
        None if awake => Act::Work,
        None => Act::Sleep,
    }
}

#[cfg(debug_assertions)]
impl Board {
    /// Lets a script drive the real app while it stays in the background, for checking it by eye.
    pub fn dev(&mut self, command: &str, rest: &str, window: &mut Window, cx: &mut Context<Self>) {
        match command {
            "new" => self.open_folder(rest.into(), window, cx),
            "type" => {
                if let Some(terminal) = self.selected_terminal() {
                    terminal.read(cx).write(rest.as_bytes().to_vec());
                }
            }
            "enter" => {
                if let Some(terminal) = self.selected_terminal() {
                    terminal.read(cx).write(b"\r".to_vec());
                }
            }
            "outside" => {
                if let Some(pid) = self.outside.first().map(|outside| outside.live.pid) {
                    self.select(Selected::Outside(pid), window, cx);
                }
            }
            "move" => {
                if let Ok(pid) = rest.parse() {
                    self.move_here(pid, window, cx);
                }
            }
            "query" => {
                if let Some(Sheet::Opener(opener, _)) = &self.sheet {
                    opener.update(cx, |opener, cx| opener.edit(|query| query.push_str(rest), cx));
                }
            }
            "dark" => self.wear(Theme::of(self.look, WindowAppearance::Dark), cx),
            // land <key> <target> <left|right|above|below|swap>, or hover to see where it would go
            "land" | "hover" => {
                let words: Vec<&str> = rest.split(' ').collect();
                let [key, target, zone] = words[..] else { return };
                let (Ok(key), Ok(target)) = (key.parse(), target.parse()) else { return };
                let zone = match zone {
                    "left" => Zone::Beside(Side::Left),
                    "right" => Zone::Beside(Side::Right),
                    "above" => Zone::Beside(Side::Above),
                    "below" => Zone::Beside(Side::Below),
                    _ => Zone::Swap,
                };
                self.landing = Some(Landing { key, target, zone });
                if command == "land" {
                    self.land(key, window, cx);
                }
                cx.notify();
            }
            // mouse <down|move|up> <x> <y> [clicks]
            "mouse" => {
                let words: Vec<&str> = rest.split(' ').collect();
                let number = |at: usize| words.get(at).and_then(|word| word.parse::<f32>().ok()).unwrap_or(1.0);
                let position = point(px(number(1)), px(number(2)));
                let (button, click_count) = (MouseButton::Left, number(3) as usize);
                let event = match words[0] {
                    "down" => MouseDownEvent { button, position, click_count, ..Default::default() }.to_platform_input(),
                    "up" => MouseUpEvent { button, position, click_count, ..Default::default() }.to_platform_input(),
                    _ => MouseMoveEvent { position, pressed_button: Some(button), ..Default::default() }
                        .to_platform_input(),
                };
                window.defer(cx, move |window, cx| {
                    window.dispatch_event(event, cx);
                });
            }
            "goto" => {
                if let Some(place) = rest.parse::<usize>().ok().and_then(|at| self.places().get(at).copied()) {
                    self.select(place, window, cx);
                }
            }
            "say" => {
                let states: Vec<String> = self
                    .rows
                    .iter()
                    .map(|row| format!("{}:{:?}/unseen={}", row.key, row.activity, row.unseen))
                    .collect();
                println!(
                    "say {rest}: selected={:?} rows={states:?} outside={} layout={:?}",
                    self.selected,
                    self.outside.len(),
                    self.layout
                );
            }
            "text" => {
                if let Some(terminal) = self.selected_terminal() {
                    println!("text {rest}:\n{}", terminal.read(cx).text());
                }
            }
            other => println!("unknown dev command {other}"),
        }
    }
}

//! The board: every session on it, and the one loop that owns them all.
//!
//! Processes, timers and slow work run on threads of their own and only send messages here, so
//! nothing below needs a lock.

use crate::chat::{Chat, Ending};
use crate::claude::{self, Mark, Past};
use crate::keys::Held;
use crate::protocol::{Ask, Buddy, Change, Command, Event, Folder, Id, Mode, Reply, Session, State};
use crate::shell::{self, Heard, Launch, Request, Tell};
use crate::store::{self, Saved};
use crate::talk::{self, Talk};
use crate::term::Term;
use crate::{Settings, ask, buddy, changes, git, host, words};
use std::collections::{HashMap, VecDeque};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub enum Msg {
    Do(Command),
    /// From process number so and so.
    Heard(u64, Heard),
    Read(Id, Transcript),
    Looked(Id, Look),
    Listed(Vec<Folder>),
    Compared(Id, Vec<Change>),
    Copied(Id, Result<PathBuf, String>),
    Trouble(Option<Id>, String),
    Stop,
}

/// What came of reading a conversation.
pub enum Transcript {
    /// With how the file was before it was read.
    There(Box<Chat>, Option<Mark>),
    Missing,
    Unreadable,
}

/// What can only be known from the disk once a turn is over.
#[derive(Default)]
pub struct Look {
    title: Option<String>,
    branch: Option<String>,
    counts: Vec<(String, usize, usize)>,
}

/// Which process a session should have.
#[derive(Debug, Clone, Copy, PartialEq)]
enum Want {
    Rest,
    Talk,
    Screen,
}

/// Why a session has no process although it was asked to do something.
#[derive(Debug, Clone, PartialEq)]
enum Halt {
    /// The folder was not to be trusted.
    Untrusted,
    Stopped,
    Failed(String),
}

struct Row {
    id: Id,
    folder: PathBuf,
    /// What the folder is a copy of.
    from: Option<PathBuf>,
    wants_copy: bool,
    number: usize,
    buddy: Buddy,
    branch: Option<String>,
    title: Option<String>,
    chat: Chat,
    /// `line` and `gist` from the last time, until the transcript says something newer.
    kept: (String, String),
    /// How the transcript was when we last had to do with it.
    mark: Option<Mark>,
    /// The transcript has been read, or there is none.
    read: bool,
    copying: bool,
    want: Want,
    /// Waiting to hear whether the folder is trusted.
    trust: bool,
    halt: Option<Halt>,
    asks: VecDeque<Request>,
    stopping: Option<Instant>,
    /// A turn has ended since the process started.
    turned: bool,
    /// Claude knows the conversation when we thought not, or the other way round.
    mistaken: bool,
    terminal: bool,
    /// The mode chosen for it, the one it starts in when none was, and the one it is in.
    chosen: Option<Mode>,
    usual: Option<Mode>,
    mode: Option<Mode>,
    size: (u16, u16),
    /// What Claude Code says it is doing on its own screen.
    status: State,
    status_line: &'static str,
    state: State,
    since: u64,
    touched: u64,
    unread: bool,
    seen: usize,
    unseen: usize,
    told: Option<Session>,
    shown: Option<Instant>,
    dirty: bool,
}

enum Process {
    Talk(Talk),
    Screen(Term),
}

struct Running {
    run: u64,
    process: Process,
    ready: bool,
    started: Instant,
    /// Since when nothing has happened.
    quiet: Instant,
    ending: Option<End>,
    /// The screen changed, and when it was last sent.
    changed: bool,
    drawn: Option<Instant>,
    looked: Option<Instant>,
    /// The mode it said last, the choice it agreed to last, and how many it has not answered yet.
    mode: Option<Mode>,
    agreed: Option<Mode>,
    modes: usize,
}

struct End {
    since: Instant,
    /// How it was asked: by closing its input, by hanging up, or not asked any more.
    step: u8,
    /// The person did not want to wait for the turn to end.
    forced: bool,
}

impl Running {
    fn pid(&self) -> u32 {
        match &self.process {
            Process::Talk(talk) => talk.pid,
            Process::Screen(term) => term.pid,
        }
    }

    /// Lets an idle one leave by itself.
    fn close(&mut self) {
        if self.ending.is_none() {
            match &mut self.process {
                Process::Talk(talk) => {
                    talk.close();
                    self.ending = Some(End { since: Instant::now(), step: 0, forced: false });
                }
                Process::Screen(_) => self.hang_up(),
            }
        }
    }

    fn hang_up(&mut self) {
        match &mut self.process {
            Process::Talk(talk) => {
                talk.close();
                shell::hang_up(talk.pid);
            }
            Process::Screen(term) => term.end(),
        }
        let forced = self.ending.as_ref().is_some_and(|end| end.forced);
        self.ending = Some(End { since: Instant::now(), step: 1, forced });
    }

    /// When to ask again, more firmly.
    fn patience(&self) -> Option<Instant> {
        let end = self.ending.as_ref()?;
        [Duration::from_secs(5), Duration::from_secs(3)].get(usize::from(end.step)).map(|wait| end.since + *wait)
    }
}

/// The most often a conversation or a session is told about.
const PACE: Duration = Duration::from_millis(33);
const FRAME: Duration = Duration::from_millis(16);
const LOOK: Duration = Duration::from_millis(500);
const SAVE: Duration = Duration::from_millis(500);
/// How long to wait before saving is tried again.
const RETRY: Duration = Duration::from_secs(5);
/// Closed sessions that the window hears about.
const REOPEN: usize = 20;
const TRUST: &str = "trust";

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|time| time.as_millis() as u64).unwrap_or_default()
}

pub struct Board {
    settings: Settings,
    messages: Sender<Msg>,
    heard: Box<dyn FnMut(Event) + Send>,
    rows: Vec<Row>,
    /// A process can outlive its place on the board by a moment, and until it is gone no other may
    /// take up its conversation.
    running: HashMap<Id, Running>,
    runs: u64,
    closed: Vec<Saved>,
    trusted: Vec<PathBuf>,
    ui: serde_json::Value,
    dark: bool,
    /// Folders as they were listed last, whether someone is waiting for them, and whether they are being listed.
    folders: Option<Vec<Folder>>,
    folders_wanted: bool,
    listing: bool,
    /// Someone asked while they were being listed. That list may miss what happened since, so another one is made.
    list_again: bool,
    /// When to save, if there is something to save.
    unsaved: Option<Instant>,
    /// False when the saved board could not be read and must not be written over.
    may_save: bool,
    /// The last time it could not be saved, which was said then.
    save_failed: bool,
    /// What to say about the saved board, once the window listens.
    words: Option<String>,
}

impl Board {
    pub fn new(settings: Settings, messages: Sender<Msg>, heard: Box<dyn FnMut(Event) + Send>) -> Self {
        let store::Loaded { state, words, locked } = store::load(&settings.home);
        let store::State { sessions, closed, trusted, ui } = state;
        let mut board = Self {
            settings,
            messages,
            heard,
            rows: Vec::new(),
            running: HashMap::new(),
            runs: 0,
            closed,
            trusted,
            ui,
            dark: false,
            folders: None,
            folders_wanted: false,
            listing: false,
            list_again: false,
            unsaved: None,
            may_save: !locked,
            save_failed: false,
            words,
        };
        for saved in sessions {
            if board.at(&saved.session_id).is_none() {
                board.add(saved, false);
            }
        }
        board
    }

    pub fn run(mut self, inbox: &Receiver<Msg>) {
        for at in 0..self.rows.len() {
            self.ask_again(at);
        }
        let there = |saved: &&Saved| saved.cwd.is_dir();
        let hello = Event::Hello {
            sessions: self.rows.iter().map(|row| self.session(row)).collect(),
            closed: self.closed.iter().filter(there).take(REOPEN).map(|saved| self.closed_session(saved)).collect(),
            ui: self.ui.clone(),
        };
        for at in 0..self.rows.len() {
            self.rows[at].told = Some(self.session(&self.rows[at]));
        }
        (self.heard)(hello);
        if let Some(words) = self.words.take() {
            self.trouble(None, &words);
        }
        for at in 0..self.rows.len() {
            if self.rows[at].want == Want::Rest {
                self.give_back(at);
            }
        }
        self.read_all();
        self.list_folders();
        loop {
            let first = match inbox.recv_timeout(self.wait()) {
                Ok(Msg::Stop) | Err(RecvTimeoutError::Disconnected) => break,
                Ok(message) => Some(message),
                Err(RecvTimeoutError::Timeout) => None,
            };
            // Whatever else has arrived is taken along, but not so much that nothing is shown.
            let mut stop = false;
            for message in first.into_iter().chain(inbox.try_iter()).take(200) {
                if matches!(message, Msg::Stop) {
                    stop = true;
                    break;
                }
                self.guarded(|board| board.take(message));
            }
            if stop {
                break;
            }
            self.guarded(Self::tick);
        }
        self.leave(inbox);
    }

    /// A fault in here costs one message, not the app.
    fn guarded(&mut self, work: impl FnOnce(&mut Self)) {
        if catch_unwind(AssertUnwindSafe(|| work(self))).is_err() {
            eprintln!("bellboard: handling a message failed");
            self.trouble(
                None,
                "Something went wrong in Bellboard. If a session looks stuck, close it and open it again.",
            );
        }
    }

    /// Ends every session and waits for them, so that nothing is left behind.
    fn leave(&mut self, inbox: &Receiver<Msg>) {
        self.save();
        self.running.values_mut().for_each(Running::hang_up);
        let start = Instant::now();
        let mut killed = false;
        while !self.running.is_empty() {
            let limit = if killed { Duration::from_secs(5) } else { Duration::from_secs(3) };
            let Some(left) = limit.checked_sub(start.elapsed()) else {
                if killed {
                    eprintln!("bellboard: {} sessions did not end", self.running.len());
                    return;
                }
                self.running.values().for_each(|running| shell::kill(running.pid()));
                killed = true;
                continue;
            };
            if let Ok(Msg::Heard(run, Heard::Ended { .. })) = inbox.recv_timeout(left) {
                self.running.retain(|_, running| running.run != run);
            }
        }
    }

    // Small things

    fn at(&self, id: &str) -> Option<usize> {
        self.rows.iter().position(|row| row.id == id)
    }

    fn trouble(&mut self, id: Option<&str>, words: &str) {
        (self.heard)(Event::Trouble { id: id.map(String::from), words: words.into() });
    }

    fn save_soon(&mut self) {
        self.unsaved.get_or_insert_with(|| Instant::now() + SAVE);
    }

    /// What never reached Claude goes back to the message box, where the person decides about it. Messages
    /// written since their process was given up stay when another one is coming. Says whether there were any.
    fn give_back(&mut self, at: usize) -> bool {
        let row = &mut self.rows[at];
        let Some((text, files)) = row.chat.take_back(row.want == Want::Talk) else { return false };
        row.dirty = true;
        (self.heard)(Event::Back { id: row.id.clone(), text, files });
        self.save_soon();
        true
    }

    /// Does something slow elsewhere. `otherwise` is sent when that fails altogether.
    fn work(&self, name: &str, otherwise: Msg, job: impl FnOnce() -> Msg + Send + 'static) {
        let messages = self.messages.clone();
        let what = name.to_string();
        let started = std::thread::Builder::new().name(name.into()).spawn(move || {
            let done = catch_unwind(AssertUnwindSafe(job)).unwrap_or_else(|_| {
                eprintln!("bellboard: {what} failed");
                otherwise
            });
            // Nobody is there to hear it once the board is gone.
            let _ = messages.send(done);
        });
        if let Err(err) = started {
            eprintln!("bellboard: starting work on {name} failed: {err}");
        }
    }

    // Rows

    fn add(&mut self, saved: Saved, read: bool) -> usize {
        let origin = saved.from.clone().unwrap_or_else(|| saved.cwd.clone());
        let here: Vec<Buddy> = self.rows.iter().map(|row| row.buddy).collect();
        let kept = saved.guest.map(|guest| buddy::ALL[usize::from(guest) % 8]);
        let buddy = match kept.filter(|buddy| here.len() >= 8 || !here.contains(buddy)) {
            Some(buddy) => buddy,
            None => buddy::choose(&origin, &here),
        };
        let used: Vec<usize> = self.rows.iter().filter(|row| *row.origin() == origin).map(|row| row.number).collect();
        let free = (1..).find(|number| !used.contains(number)).unwrap_or(1);
        let mut chat = Chat::default();
        for text in &saved.waiting {
            chat.say(text, &[], false);
        }
        self.rows.push(Row {
            branch: git::branch(&saved.cwd),
            id: saved.session_id,
            number: saved.number.filter(|number| !used.contains(number)).unwrap_or(free),
            folder: saved.cwd,
            from: saved.from,
            wants_copy: saved.wants_copy,
            buddy,
            title: saved.name,
            chat,
            kept: (saved.line, saved.gist),
            mark: None,
            read,
            copying: false,
            want: Want::Rest,
            trust: false,
            halt: None,
            asks: VecDeque::new(),
            stopping: None,
            turned: false,
            mistaken: false,
            terminal: false,
            chosen: saved.mode,
            usual: None,
            mode: saved.mode,
            size: (110, 36),
            status: State::Starting,
            status_line: "",
            state: State::Asleep,
            since: saved.touched,
            touched: saved.touched,
            unread: saved.unread,
            seen: 0,
            unseen: saved.unseen,
            told: None,
            shown: None,
            dirty: true,
        });
        self.rows.len() - 1
    }

    fn state_of(&self, row: &Row) -> (State, String) {
        let say = |state: State, line: &str| (state, line.to_string());
        let done = || row.headline();
        if row.trust {
            return say(State::Asking, "Needs your OK");
        }
        let running = self.running.get(&row.id).filter(|running| running.ending.is_none());
        match running {
            Some(Running { process: Process::Screen(_), .. }) => {
                let line = if row.status_line.is_empty() { done() } else { row.status_line.into() };
                (row.status, line)
            }
            Some(Running { ready: false, .. }) => say(
                State::Starting,
                if row.chat.len() > row.chat.undelivered().count() { "Waking up" } else { "Starting" },
            ),
            Some(_) => match row.asks.front().map(|request| &request.ask) {
                Some(Ask::Questions { .. }) => say(State::Asking, "Has a question"),
                Some(Ask::Plan { .. }) => say(State::Asking, "Has a plan"),
                Some(_) => say(State::Asking, "Needs your OK"),
                None if row.stopping.is_some() => say(State::Stopped, "Stopped"),
                None if row.chat.working() => {
                    say(State::Working, if row.chat.doing().is_empty() { "Working" } else { row.chat.doing() })
                }
                None if !row.turned => (State::Ready, done()),
                None => Self::ended(row),
            },
            None if row.copying => say(State::Starting, "Making a copy"),
            None if row.want != Want::Rest => say(State::Starting, "Starting"),
            None => match &row.halt {
                Some(Halt::Failed(words)) => (State::Failed, words::headline(words)),
                Some(Halt::Untrusted) => say(State::Stopped, "Not allowed to work here"),
                Some(Halt::Stopped) => say(State::Stopped, "Stopped"),
                None if row.read && row.chat.is_empty() => say(State::Asleep, "New"),
                None if row.read => (State::Asleep, Self::ended(row).1),
                None => (State::Asleep, done()),
            },
        }
    }

    fn ended(row: &Row) -> (State, String) {
        match row.chat.ending() {
            Ending::Fine => (State::Ready, row.headline()),
            Ending::Stopped => (State::Stopped, "Stopped".into()),
            Ending::Refused => (State::Stopped, "You said no".into()),
            Ending::CommandFailed => (State::Failed, "Last command failed".into()),
            Ending::Problem(words) => (State::Failed, words::headline(&words)),
        }
    }

    fn session(&self, row: &Row) -> Session {
        let (state, line) = self.state_of(row);
        let name = claude::folder_name(&self.settings, row.origin());
        let ask = match row.trust {
            true => Some(Ask::Trust { id: TRUST.into(), folder: row.origin().to_string_lossy().into_owned() }),
            false => row.asks.front().map(|request| request.ask.clone()),
        };
        Session {
            id: row.id.clone(),
            name: if row.number > 1 { format!("{name} {}", row.number) } else { name },
            folder: row.folder.to_string_lossy().into_owned(),
            branch: row.branch.clone(),
            copy: row.wants_copy || row.folder.starts_with(self.copies()),
            title: row.title.clone(),
            buddy: row.buddy,
            since: if state == row.state { row.since } else { now() },
            state,
            line,
            gist: row.gist(),
            touched: row.touched,
            unread: row.unread,
            seen: row.seen,
            background: row.chat.background(),
            work: row.chat.work(),
            ask,
            plan: row.chat.plan().to_vec(),
            files: row.chat.files(),
            terminal: row.terminal,
            mode: row.mode,
        }
    }

    /// One that was taken off the board, as it would look on it.
    fn closed_session(&self, saved: &Saved) -> Session {
        let origin = saved.from.as_ref().unwrap_or(&saved.cwd);
        let name = claude::folder_name(&self.settings, origin);
        Session {
            id: saved.session_id.clone(),
            name: saved.number.filter(|n| *n > 1).map_or(name.clone(), |n| format!("{name} {n}")),
            folder: saved.cwd.to_string_lossy().into_owned(),
            branch: git::branch(&saved.cwd),
            copy: saved.wants_copy || saved.cwd.starts_with(self.copies()),
            title: saved.name.clone(),
            buddy: saved.guest.map_or_else(|| buddy::choose(origin, &[]), |n| buddy::ALL[usize::from(n) % 8]),
            state: State::Asleep,
            line: saved.line.clone(),
            gist: saved.gist.clone(),
            since: saved.touched,
            touched: saved.touched,
            unread: false,
            seen: 0,
            background: None,
            work: Vec::new(),
            ask: None,
            plan: Vec::new(),
            files: Vec::new(),
            terminal: false,
            mode: saved.mode,
        }
    }

    fn copies(&self) -> PathBuf {
        self.settings.home.join("copies")
    }

    fn saved(&self, row: &Row) -> Saved {
        Saved {
            session_id: row.id.clone(),
            cwd: row.folder.clone(),
            name: row.title.clone(),
            guest: Some(buddy::number(row.buddy)),
            from: row.from.clone(),
            wants_copy: row.wants_copy,
            number: Some(row.number),
            line: if row.read { Self::ended(row).1 } else { row.kept.0.clone() },
            gist: row.gist(),
            touched: row.touched,
            unread: row.unread,
            unseen: if row.read { row.chat.len().saturating_sub(row.seen) } else { row.unseen },
            waiting: row.chat.undelivered().map(String::from).collect(),
            mode: row.chosen,
        }
    }

    fn save(&mut self) {
        self.unsaved = None;
        if !self.may_save {
            return;
        }
        let state = store::State {
            sessions: self.rows.iter().map(|row| self.saved(row)).collect(),
            closed: self.closed.clone(),
            trusted: self.trusted.clone(),
            ui: self.ui.clone(),
        };
        if let Err(err) = store::save(&self.settings.home, &state) {
            eprintln!("bellboard: saving the board failed: {err}");
            self.unsaved = Some(Instant::now() + RETRY);
            if !std::mem::replace(&mut self.save_failed, true) {
                let why = match err.kind() {
                    std::io::ErrorKind::StorageFull => {
                        "The disk is full, so your sessions cannot be saved. Make some room."
                    }
                    _ => "Your sessions cannot be saved right now.",
                };
                self.trouble(None, &format!("{why} Bellboard keeps trying."));
            }
        } else {
            self.save_failed = false;
        }
    }

    // Time

    fn wait(&self) -> Duration {
        let rows = self.rows.iter().filter(|row| row.dirty || row.chat.has_changed());
        let rows = rows.map(|row| row.shown.map_or_else(Instant::now, |shown| shown + PACE));
        let processes = self.running.iter().flat_map(|(id, running)| {
            let screen = matches!(running.process, Process::Screen(_)) && running.ending.is_none();
            [
                running.patience(),
                (screen && running.changed).then(|| running.drawn.map_or_else(Instant::now, |drawn| drawn + FRAME)),
                screen.then(|| running.looked.map_or_else(Instant::now, |looked| looked + LOOK)),
                self.is_idle(id, running).then(|| running.quiet + self.settings.quiet),
            ]
        });
        let next = rows.chain(processes.flatten()).chain(self.unsaved).min();
        next.map_or(Duration::from_secs(3600), |next| next.saturating_duration_since(Instant::now()))
    }

    /// It is awake for nothing.
    fn is_idle(&self, id: &str, running: &Running) -> bool {
        let idle = |row: &Row| row.asks.is_empty() && !row.chat.working() && !row.chat.runs_something();
        let talks = matches!(running.process, Process::Talk(_)) && running.ready && running.ending.is_none();
        talks && self.rows.iter().find(|row| row.id == id).is_some_and(idle)
    }

    fn tick(&mut self) {
        let time = Instant::now();
        // A session says that it shows its own screen before the first picture of it.
        for at in 0..self.rows.len() {
            self.show(at, time);
        }
        let ids: Vec<Id> = self.running.keys().cloned().collect();
        for id in ids {
            let Some(running) = self.running.get(&id) else { continue };
            if self.is_idle(&id, running) && time >= running.quiet + self.settings.quiet {
                self.rest(&id);
            }
            let at = self.at(&id);
            let Some(running) = self.running.get_mut(&id) else { continue };
            if running.patience().is_some_and(|until| time >= until) {
                match running.ending.as_mut() {
                    Some(end) if end.step > 0 => {
                        end.step = 2;
                        shell::kill(running.pid());
                    }
                    _ => running.hang_up(),
                }
            }
            if let (Process::Screen(term), None, Some(at)) = (&running.process, &running.ending, at) {
                if running.changed && running.drawn.is_none_or(|drawn| time >= drawn + FRAME) {
                    running.changed = false;
                    running.drawn = Some(time);
                    let screen = term.screen();
                    (self.heard)(Event::Screen { id: id.clone(), screen });
                }
                if running.looked.is_none_or(|looked| time >= looked + LOOK) {
                    running.looked = Some(time);
                    let live = claude::live(&self.settings.config, running.pid());
                    self.rows[at].watch(live.as_ref());
                }
            }
        }
        if self.unsaved.is_some_and(|due| time >= due) {
            self.save();
        }
    }

    /// Tells the window what is new about a session, if there is anything and it is time.
    fn show(&mut self, at: usize, time: Instant) {
        let row = &self.rows[at];
        let due = row.dirty || row.chat.has_changed();
        if !due || row.shown.is_some_and(|shown| time < shown + PACE) {
            return;
        }
        let session = self.session(row);
        let row = &mut self.rows[at];
        (row.dirty, row.shown) = (false, Some(time));
        let changed = row.chat.take_changed();
        (row.state, row.since) = (session.state, session.since);
        let first = row.told.is_none();
        let new = row.told.as_ref() != Some(&session);
        if new {
            row.told = Some(session.clone());
        }
        let id = row.id.clone();
        let items = changed.map(|(from, items)| Event::Items { id, from, items });
        let session = new.then_some(Event::Session { session });
        // A session is introduced before it speaks, and after that has its say before it is described.
        let events = if first { [session, items] } else { [items, session] };
        events.into_iter().flatten().for_each(|event| (self.heard)(event));
        if new {
            self.save_soon();
        }
    }

    // Messages

    fn take(&mut self, message: Msg) {
        match message {
            Msg::Do(command) => self.obey(command),
            Msg::Heard(run, heard) => self.hear(run, heard),
            Msg::Read(id, transcript) => self.has_read(&id, transcript),
            Msg::Looked(id, look) => {
                let Some(at) = self.at(&id) else { return };
                let row = &mut self.rows[at];
                row.title = look.title.or(row.title.take());
                row.branch = look.branch;
                for (path, added, removed) in look.counts {
                    row.chat.recount(&path, added, removed);
                }
                row.dirty = true;
            }
            Msg::Listed(folders) => {
                self.listing = false;
                self.folders = Some(folders);
                if std::mem::take(&mut self.list_again) {
                    self.show_folders(false);
                    self.list_folders();
                } else if std::mem::take(&mut self.folders_wanted) {
                    self.show_folders(true);
                }
            }
            Msg::Compared(id, files) => {
                if let Some(at) = self.at(&id) {
                    for file in &files {
                        self.rows[at].chat.recount(&file.path, file.added, file.removed);
                    }
                    self.rows[at].dirty = true;
                    (self.heard)(Event::Changes { id, files });
                }
            }
            Msg::Copied(id, copy) => self.has_copied(&id, copy),
            Msg::Trouble(id, words) => self.trouble(id.as_deref(), &words),
            Msg::Stop => {}
        }
    }

    fn obey(&mut self, command: Command) {
        match command {
            Command::Open { id, folder, resume, copy, say, mode } => self.open(id, &folder, resume, copy, say, mode),
            Command::Folders => {
                self.folders_wanted = true;
                if self.folders.is_some() {
                    self.show_folders(false);
                }
                self.list_again = self.listing;
                self.list_folders();
            }
            Command::Order { ids } => {
                let place = |row: &Row| ids.iter().position(|id| *id == row.id).unwrap_or(usize::MAX);
                self.rows.sort_by_key(place);
                self.save_soon();
            }
            Command::Dark { on } => {
                self.dark = on;
                for running in self.running.values_mut() {
                    if let Process::Screen(term) = &mut running.process {
                        term.wear(on);
                        running.changed = true;
                    }
                }
            }
            Command::Remember { ui } => {
                self.ui = ui;
                self.save_soon();
                // Another session may have come into view. It should show what was done in it elsewhere.
                for at in 0..self.rows.len() {
                    self.catch_up(at);
                }
            }
            Command::Warm { id } => self.with(&id, Self::warm),
            Command::Say { id, text, files } => self.with(&id, |board, at| board.say(at, &text, &files)),
            Command::Answer { id, ask, reply } => self.with(&id, |board, at| board.answer(at, &ask, reply)),
            Command::Stop { id } => self.with(&id, Self::stop),
            Command::StopJob { id, job } => self.with(&id, |board, at| board.stop_job(at, &job)),
            Command::Mode { id, mode } => self.with(&id, |board, at| board.change(at, mode)),
            Command::Seen { id } => self.with(&id, |board, at| {
                board.rows[at].look_at();
                board.save_soon();
                board.catch_up(at);
            }),
            Command::Close { id } => self.with(&id, Self::close),
            Command::Changes { id } => self.with(&id, Self::compare),
            Command::Terminal { id, on, dark, columns, lines } => {
                self.dark = dark;
                self.with(&id, |board, at| board.switch(at, on, columns, lines));
            }
            Command::Resize { id, columns, lines } => {
                self.with(&id, |board, at| board.rows[at].size = (columns, lines));
                self.on_screen(&id, |term| term.resize(columns, lines));
            }
            Command::Type { id, text, paste } => self.on_screen(&id, |term| term.type_text(&text, paste)),
            Command::Key { id, key, shift, control, option, command } => {
                self.on_screen(&id, |term| term.key(&key, Held { shift, control, option, command }));
            }
            Command::Mouse { id, act, column, line, clicks, shift, option, control } => {
                let held = Held { shift, control, option, command: false };
                self.on_screen(&id, |term| term.mouse(act, column, line, clicks, held));
            }
            Command::Scroll { id, lines, column, line } => {
                self.on_screen(&id, |term| term.scroll(lines, column, line));
            }
            Command::Copy { id } => {
                let mut copied = None;
                self.on_screen(&id, |term| copied = term.selected());
                if let Some(text) = copied {
                    (self.heard)(Event::Copied { text });
                }
            }
        }
    }

    fn with(&mut self, id: &str, act: impl FnOnce(&mut Self, usize)) {
        match self.at(id) {
            Some(at) => {
                self.rows[at].dirty = true;
                act(self, at);
            }
            // It was closed a moment ago.
            None => eprintln!("bellboard: a command was for a session that is not on the board"),
        }
    }

    fn on_screen(&mut self, id: &str, act: impl FnOnce(&mut Term)) {
        if let Some(Running { process: Process::Screen(term), ending: None, changed, .. }) = self.running.get_mut(id) {
            act(term);
            *changed = true;
        }
    }

    // Opening and closing

    fn open(&mut self, id: Id, folder: &str, resume: bool, copy: bool, say: Option<String>, mode: Option<Mode>) {
        if let Some(at) = self.at(&id) {
            self.rows[at].told = None;
            self.rows[at].dirty = true;
            if let Some(text) = say {
                self.say(at, &text, &[]);
            }
            return;
        }
        // A copy is listed with the folder it was made of, and goes on where it was.
        let place = self.closed.iter().find(|saved| resume && saved.session_id == id).map(|saved| saved.cwd.clone());
        let folder = match folder.strip_prefix('~') {
            _ if place.is_some() => place.unwrap_or_default(),
            Some(rest) => self.settings.person.join(rest.trim_start_matches('/')),
            None => PathBuf::from(folder),
        };
        // Claude goes by the real path, so everything here does too.
        let folder = match folder.canonicalize() {
            Ok(folder) if folder.is_dir() => folder,
            Ok(_) => return self.trouble(None, "That is a file. Choose the folder it is in."),
            Err(_) => return self.trouble(None, "That folder is not there any more. Choose another one."),
        };
        if resume && let Some(app) = self.elsewhere(&id) {
            return self.trouble(
                None,
                &format!("This conversation is open in {app}. Close it there first, then open it here."),
            );
        }
        let kept = self.closed.iter().position(|saved| saved.session_id == id).map(|at| self.closed.remove(at));
        let copy = copy && !resume;
        let saved = Saved {
            from: if copy { Some(folder.clone()) } else { kept.as_ref().and_then(|kept| kept.from.clone()) },
            cwd: folder,
            session_id: id.clone(),
            wants_copy: copy,
            touched: now(),
            mode: mode.or(kept.as_ref().and_then(|kept| kept.mode)),
            ..kept.unwrap_or_default()
        };
        let last = self.add(saved, !resume);
        // The newest stands first.
        self.rows[..=last].rotate_right(1);
        let at = 0;
        self.show(at, Instant::now());
        self.give_back(at);
        if resume {
            self.read(at);
        }
        if let Some(text) = say.filter(|text| !text.trim().is_empty()) {
            self.say(at, &text, &[]);
        } else if !resume {
            // Asked now, so that nobody writes a long message first and is stopped then.
            self.rows[at].trust = !self.is_trusted(at);
            self.drive(&id);
        }
        self.save_soon();
    }

    /// The app that has this conversation open, if another one does.
    fn elsewhere(&self, id: &str) -> Option<String> {
        let ours: Vec<u32> = self.running.values().map(Running::pid).collect();
        let live = claude::elsewhere(&self.settings.config, &ours).into_iter().find(|live| live.session_id == id)?;
        Some(host::Hosts::now().of(live.pid))
    }

    fn is_trusted(&self, at: usize) -> bool {
        claude::trusted(&self.settings, &self.trusted, self.rows[at].origin())
    }

    fn close(&mut self, at: usize) {
        let row = self.rows.remove(at);
        let id = row.id.clone();
        if let Some(running) = self.running.get_mut(&id) {
            running.hang_up();
        }
        let known = claude::transcript(&self.settings.config, &row.folder, &id).is_some();
        if known || !row.chat.is_empty() {
            let mut saved = self.saved(&row);
            // Without a conversation there is nothing to name.
            saved.name = saved.name.or_else(|| row.chat.first_words().filter(|_| known));
            self.closed.insert(0, saved);
            self.closed.truncate(claude::MOST_EARLIER);
        }
        (self.heard)(Event::Closed { id });
        self.save_soon();
    }

    // Transcripts and other slow reading

    fn read(&mut self, at: usize) {
        let row = &mut self.rows[at];
        if std::mem::replace(&mut row.read, false) {
            row.kept = (Self::ended(row).1, row.chat.gist());
        }
        let (config, folder, id) = (self.settings.config.clone(), row.folder.clone(), row.id.clone());
        let otherwise = Msg::Read(id.clone(), Transcript::Unreadable);
        self.work("reading a conversation", otherwise, move || read_one(&config, &folder, id));
    }

    /// Reads a sleeping conversation again when it went on somewhere else, such as in Terminal, or is gone.
    fn catch_up(&mut self, at: usize) -> bool {
        let row = &self.rows[at];
        let asleep = row.read && !row.terminal && !self.running.contains_key(&row.id);
        let changed = asleep && row.mark.as_ref().is_some_and(|mark| mark.now().as_ref() != Some(mark));
        if changed {
            self.read(at);
        }
        changed
    }

    /// At the start, one after the other, so that a small Mac can still do something else.
    fn read_all(&mut self) {
        let all: Vec<(PathBuf, Id)> = self.rows.iter().map(|row| (row.folder.clone(), row.id.clone())).collect();
        if all.is_empty() {
            return;
        }
        let (config, messages) = (self.settings.config.clone(), self.messages.clone());
        self.work(
            "reading conversations",
            Msg::Trouble(None, "Reading earlier conversations failed.".into()),
            move || {
                let mut last = None;
                for (folder, id) in all {
                    let read = catch_unwind(AssertUnwindSafe(|| read_one(&config, &folder, id.clone())));
                    let read = read.unwrap_or(Msg::Read(id, Transcript::Unreadable));
                    if let Some(before) = last.replace(read)
                        && messages.send(before).is_err()
                    {
                        break;
                    }
                }
                last.unwrap_or(Msg::Read(Id::new(), Transcript::Missing))
            },
        );
    }

    fn has_read(&mut self, id: &str, transcript: Transcript) {
        let Some(at) = self.at(id) else { return };
        let name = claude::folder_name(&self.settings, self.rows[at].origin());
        let row = &mut self.rows[at];
        if row.read {
            return;
        }
        row.mark = None;
        match transcript {
            Transcript::There(mut chat, mark) => {
                chat.take_waiting(&mut row.chat);
                (row.chat, row.mark, row.kept) = (*chat, mark, Default::default());
            }
            // Claude Code deletes conversations that nobody opened for a month. Claude said something in
            // this one, or named it; the old app named some after their folder.
            Transcript::Missing if !row.kept.1.is_empty() || row.title.as_ref().is_some_and(|title| *title != name) => {
                row.chat.note("Claude has deleted this conversation. Writing starts a new one.");
            }
            Transcript::Missing => {}
            Transcript::Unreadable => row.chat.note("Earlier messages could not be read"),
        }
        row.title = row.chat.title().map(String::from).or(row.title.take());
        row.seen = row.chat.len().saturating_sub(std::mem::take(&mut row.unseen));
        (row.read, row.dirty) = (true, true);
        self.look(at);
        self.drive(id);
    }

    /// Looks at what a turn may have changed on disk.
    fn look(&mut self, at: usize) {
        let row = &self.rows[at];
        let (config, folder, id) = (self.settings.config.clone(), row.folder.clone(), row.id.clone());
        let edited = row.chat.edited().to_vec();
        self.work("looking at a session's folder", Msg::Looked(id.clone(), Look::default()), move || {
            let count = |change: Change| (change.path, change.added, change.removed);
            let look = Look {
                title: claude::transcript(&config, &folder, &id).and_then(|path| claude::title(&path)),
                branch: git::branch(&folder),
                counts: edited.iter().map(changes::of).map(count).collect(),
            };
            Msg::Looked(id, look)
        });
    }

    fn compare(&mut self, at: usize) {
        let row = &self.rows[at];
        let (id, edited) = (row.id.clone(), row.chat.edited().to_vec());
        self.work("comparing files", Msg::Compared(id.clone(), Vec::new()), move || {
            Msg::Compared(id, edited.iter().map(changes::of).collect())
        });
    }

    fn list_folders(&mut self) {
        if std::mem::replace(&mut self.listing, true) {
            return;
        }
        let past = |id: &Id, folder: &Path, title: Option<String>, used: u64| Past {
            id: id.clone(),
            folder: folder.into(),
            title: title.unwrap_or_default(),
            said: String::new(),
            used,
        };
        let here = self.rows.iter().map(|row| past(&row.id, row.origin(), row.title.clone(), row.touched));
        let mut own: Vec<Past> = here.collect();
        let closed = self.closed.iter().map(|saved| {
            let folder = saved.from.as_deref().unwrap_or(&saved.cwd);
            (past(&saved.session_id, folder, saved.name.clone(), saved.touched), saved.cwd.clone())
        });
        let closed: Vec<(Past, PathBuf)> = closed.collect();
        let ours: Vec<u32> = self.running.values().map(Running::pid).collect();
        let settings = self.settings.clone();
        self.work("listing folders", Msg::Listed(Vec::new()), move || {
            // Without the copy it worked in, there is nowhere to go on.
            own.extend(closed.into_iter().filter(|(_, place)| place.is_dir()).map(|(past, _)| past));
            Msg::Listed(claude::folders(&settings, own, &ours))
        });
    }

    fn show_folders(&mut self, fresh: bool) {
        let mut folders = self.folders.clone().unwrap_or_default();
        for folder in &mut folders {
            let path = Path::new(&folder.path);
            folder.open = self.rows.iter().any(|row| row.origin() == path || row.folder == path);
            folder.earlier.retain(|earlier| self.at(&earlier.id).is_none());
        }
        (self.heard)(Event::Folders { folders, fresh });
    }

    fn has_copied(&mut self, id: &str, copy: Result<PathBuf, String>) {
        let Some(at) = self.at(id) else { return };
        let row = &mut self.rows[at];
        (row.copying, row.dirty) = (false, true);
        match copy {
            Ok(folder) => {
                row.branch = git::branch(&folder);
                row.folder = folder;
                row.wants_copy = false;
                self.save_soon();
                self.drive(id);
            }
            Err(words) => self.fail(at, &words),
        }
    }

    // What the person does to a session

    fn warm(&mut self, at: usize) {
        let row = &mut self.rows[at];
        // Someone who said no to the folder, or to a session in another app, is only asked again
        // when they send something.
        if row.want == Want::Rest && row.halt.is_none() && !row.terminal {
            row.want = Want::Talk;
            let id = row.id.clone();
            self.drive(&id);
        }
        if let Some(running) = self.running.get_mut(&self.rows[at].id) {
            running.quiet = Instant::now();
        }
    }

    fn say(&mut self, at: usize, text: &str, files: &[String]) {
        if text.trim().is_empty() && files.is_empty() {
            return;
        }
        let id = self.rows[at].id.clone();
        if self.rows[at].terminal {
            let sent = Chat::default().say(text, files, true);
            let mut said = false;
            self.on_screen(&id, |term| {
                term.say(&sent);
                said = true;
            });
            if !said {
                // The screen is not there yet, or not any more.
                (self.heard)(Event::Back { id, text: text.into(), files: files.to_vec() });
            }
            return;
        }
        let row = &mut self.rows[at];
        (row.touched, row.dirty) = (now(), true);
        if let Some(request) = row.asks.pop_front() {
            let words = row.chat.say_instead(&request.call, text, files);
            let answer = match request.ask {
                Ask::Questions { .. } => ask::respond(&request, &words),
                _ => ask::deny(Some(&words)),
            };
            self.reply(&id, &request.id, answer);
        } else {
            (row.halt, row.want, row.stopping) = (None, Want::Talk, None);
            match self.running.get_mut(&id) {
                Some(Running { process: Process::Talk(talk), ending: None, quiet, .. }) => {
                    talk.say(&row.chat.say(text, files, true));
                    *quiet = Instant::now();
                }
                _ => {
                    row.chat.say(text, files, false);
                    self.drive(&id);
                }
            }
        }
        self.rows[at].look_at();
        self.save_soon();
    }

    fn reply(&mut self, id: &str, request: &str, answer: serde_json::Value) {
        if let Some(Running { process: Process::Talk(talk), quiet, .. }) = self.running.get_mut(id) {
            talk.answer(request, answer);
            *quiet = Instant::now();
        }
    }

    fn answer(&mut self, at: usize, ask: &str, reply: Reply) {
        let id = self.rows[at].id.clone();
        let row = &mut self.rows[at];
        row.touched = now();
        if row.trust && ask == TRUST {
            row.trust = false;
            if matches!(reply, Reply::Allow | Reply::Always) {
                let folder = row.origin().to_path_buf();
                self.trusted.push(folder);
                self.save_soon();
                self.drive(&id);
            } else {
                (row.want, row.halt) = (Want::Rest, Some(Halt::Untrusted));
                self.give_back(at);
            }
            return;
        }
        let Some(place) = row.asks.iter().position(|request| request.id == ask) else {
            return eprintln!("bellboard: an answer came for a question that is not open any more");
        };
        let request = &row.asks[place];
        let question = matches!(request.ask, Ask::Questions { .. });
        let answer = match reply {
            Reply::Choose { answers } if question => ask::choose(request, &answers),
            Reply::Allow | Reply::Always if !question => ask::allow(request, reply == Reply::Always),
            Reply::Said { words } | Reply::Deny { words: Some(words) } if !words.trim().is_empty() => {
                let words = row.chat.say_instead(&request.call, &words, &[]);
                if question { ask::respond(request, &words) } else { ask::deny(Some(&words)) }
            }
            Reply::Said { .. } | Reply::Deny { .. } => ask::deny(None),
            _ => return eprintln!("bellboard: an answer does not fit its question"),
        };
        row.asks.remove(place);
        row.look_at();
        self.reply(&id, ask, answer);
    }

    fn stop(&mut self, at: usize) {
        let row = &mut self.rows[at];
        let halt = |row: &mut Row| (row.trust, row.want, row.halt) = (false, Want::Rest, Some(Halt::Stopped));
        match self.running.get_mut(&row.id) {
            Some(Running { process: Process::Screen(term), .. }) => term.key("escape", Held::default()),
            Some(Running { ending: Some(_), .. }) => {
                if row.want != Want::Rest {
                    halt(row);
                }
            }
            None => {
                if row.trust || row.want != Want::Rest {
                    halt(row);
                    self.give_back(at);
                }
            }
            // It has not read anything yet. What was written comes back once it is gone.
            Some(running @ Running { ready: false, .. }) => {
                halt(row);
                running.hang_up();
            }
            Some(running) => {
                if !row.chat.working() && row.asks.is_empty() {
                    return;
                }
                row.asks.clear();
                match row.stopping {
                    None => {
                        row.stopping = Some(Instant::now());
                        if let Process::Talk(talk) = &running.process {
                            talk.interrupt();
                        }
                    }
                    // Asked twice, some time apart: it is not listening.
                    Some(since) if since.elapsed() > Duration::from_secs(2) => {
                        row.want = Want::Rest;
                        running.hang_up();
                        if let Some(end) = &mut running.ending {
                            end.forced = true;
                        }
                    }
                    Some(_) => {}
                }
            }
        }
    }

    /// Claude takes this at once, also in the middle of a turn. A sleeping one starts in it.
    /// Its own turn, and whatever else it started, go on. That it ended is heard like any other ending.
    fn stop_job(&mut self, at: usize, job: &str) {
        if let Some(Running { ending: None, process: Process::Talk(talk), .. }) = self.running.get(&self.rows[at].id) {
            talk.stop(job);
        }
    }

    fn change(&mut self, at: usize, mode: Mode) {
        let row = &mut self.rows[at];
        let id = row.id.clone();
        if row.terminal {
            return self.trouble(Some(&id), "On Claude’s own screen, press Shift and Tab there to change its mode.");
        }
        (row.chosen, row.mode) = (Some(mode), Some(mode));
        if let Some(running @ Running { ending: None, .. }) = self.running.get_mut(&id)
            && let Process::Talk(talk) = &running.process
        {
            talk.change(mode);
            running.modes += 1;
            running.quiet = Instant::now();
        }
        self.save_soon();
    }

    fn switch(&mut self, at: usize, on: bool, columns: u16, lines: u16) {
        let id = self.rows[at].id.clone();
        self.rows[at].size = (columns, lines);
        if on == self.rows[at].terminal {
            return self.on_screen(&id, |term| term.resize(columns, lines));
        }
        if on {
            match self.state_of(&self.rows[at]).0 {
                State::Working | State::Starting => {
                    return self.trouble(
                        Some(&id),
                        "Claude is working. Wait until it is done, or stop it, then open its own screen.",
                    );
                }
                State::Asking => {
                    return self
                        .trouble(Some(&id), "Claude is waiting for you. Answer it first, then open its own screen.");
                }
                _ => {}
            }
        }
        let row = &mut self.rows[at];
        (row.status, row.status_line) = (State::Starting, "");
        (row.terminal, row.halt, row.shown) = (on, None, None);
        row.want = if on { Want::Screen } else { Want::Rest };
        self.drive(&id);
    }

    // Processes

    /// Brings a session one step closer to the process it should have. Called again after every step.
    fn drive(&mut self, id: &str) {
        let Some(at) = self.at(id) else { return };
        let row = &mut self.rows[at];
        row.dirty = true;
        if let Some(running) = self.running.get_mut(id) {
            let fits = match running.process {
                Process::Talk(_) => row.want == Want::Talk,
                Process::Screen(_) => row.want == Want::Screen,
            };
            if !fits {
                running.close();
            }
            return;
        }
        let to_do = row.want != Want::Rest || row.wants_copy;
        if !to_do || !row.read || row.copying || row.trust {
            return;
        }
        let folder = if row.wants_copy { row.origin().to_path_buf() } else { row.folder.clone() };
        if !folder.is_dir() {
            return self.fail(at, "Its folder is not there any more.");
        }
        if !self.is_trusted(at) {
            self.rows[at].trust = true;
            self.rows[at].touched = now();
            return;
        }
        if self.rows[at].wants_copy {
            self.rows[at].copying = true;
            let (copies, id) = (self.copies(), id.to_string());
            let sorry = Err("A copy of the folder could not be made.".into());
            return self.work("making a copy", Msg::Copied(id.clone(), sorry), move || {
                Msg::Copied(id, git::copy(&folder, &copies))
            });
        }
        if let Some(app) = self.elsewhere(id) {
            return self.fail(at, &format!("This conversation is open in {app}. Close it there first."));
        }
        // Nobody else has it now, so what is read here is how it stands. Then this comes round again.
        if self.catch_up(at) {
            return;
        }
        if let Err(err) = self.start(at) {
            eprintln!("bellboard: starting a session failed: {err}");
            self.fail(at, "Claude could not be started. Write to try once more.");
        }
    }

    fn start(&mut self, at: usize) -> std::io::Result<()> {
        self.runs += 1;
        let run = self.runs;
        let messages = self.messages.clone();
        // Nobody is there to hear it once the board is gone.
        let tell: Tell = Arc::new(move |heard| drop(messages.send(Msg::Heard(run, heard))));
        let row = &mut self.rows[at];
        let known = claude::transcript(&self.settings.config, &row.folder, &row.id).is_some();
        let flag = if known != row.mistaken { "--resume" } else { "--session-id" };
        let mut args = self.settings.args.clone();
        if let Some(mode) = row.chosen.filter(|_| row.want == Want::Screen) {
            args.extend(["--permission-mode".into(), talk::name(mode).into()]);
        }
        args.extend([flag.into(), row.id.clone()]);
        let launch = Launch {
            shell: self.settings.shell.clone(),
            folder: row.folder.clone(),
            env: self.settings.env.clone(),
            args,
        };
        let process = if row.want == Want::Screen {
            Process::Screen(Term::start(&launch, row.size.0, row.size.1, self.dark, tell)?)
        } else {
            let talk = Talk::start(launch, tell)?;
            // Before anything is said, so that nothing happens in another mode.
            if let Some(mode) = row.chosen {
                talk.change(mode);
            }
            row.chat.deliver().iter().for_each(|text| talk.say(text));
            Process::Talk(talk)
        };
        (row.turned, row.halt, row.stopping) = (false, None, None);
        let time = Instant::now();
        let running = Running {
            run,
            modes: usize::from(row.chosen.is_some() && matches!(process, Process::Talk(_))),
            mode: None,
            agreed: None,
            process,
            ready: false,
            started: time,
            quiet: time,
            ending: None,
            changed: true,
            drawn: None,
            looked: None,
        };
        self.running.insert(row.id.clone(), running);
        Ok(())
    }

    fn mark(&self, at: usize) -> Option<Mark> {
        let row = &self.rows[at];
        Mark::of(&claude::transcript(&self.settings.config, &row.folder, &row.id)?)
    }

    fn rest(&mut self, id: &str) {
        if let Some(at) = self.at(id) {
            self.rows[at].want = Want::Rest;
        }
        self.drive(id);
    }

    /// Asks about the folder again when the app was closed on that question with a message waiting for it.
    fn ask_again(&mut self, at: usize) {
        let waits = self.rows[at].chat.undelivered().next().is_some();
        if waits && self.rows[at].origin().is_dir() && !self.is_trusted(at) {
            (self.rows[at].want, self.rows[at].trust) = (Want::Talk, true);
        }
    }

    /// Says why a session could not go on. Writing starts it again.
    fn fail(&mut self, at: usize, words: &str) {
        let row = &mut self.rows[at];
        if std::mem::take(&mut row.terminal) {
            let id = row.id.clone();
            row.want = Want::Rest;
            row.dirty = true;
            return self.trouble(Some(&id), words);
        }
        row.asks.clear();
        (row.want, row.stopping, row.halt) = (Want::Rest, None, Some(Halt::Failed(words.into())));
        let unsent = self.give_back(at);
        let row = &mut self.rows[at];
        if unsent {
            row.chat.fail(&format!("{words} Your message is back in the box."), true);
        } else {
            row.chat.fail(words, false);
        }
        (row.unread, row.touched, row.dirty) = (true, now(), true);
        self.save_soon();
    }

    fn hear(&mut self, run: u64, heard: Heard) {
        let Some(id) = self.running.iter().find(|(_, running)| running.run == run).map(|(id, _)| id.clone()) else {
            return;
        };
        if let Heard::Ended { code, words } = heard {
            return self.has_ended(&id, code, &words);
        }
        let (Some(at), Some(running)) = (self.at(&id), self.running.get_mut(&id)) else { return };
        let row = &mut self.rows[at];
        running.quiet = Instant::now();
        match heard {
            Heard::Ready(mode) => {
                running.ready = true;
                (running.mode, row.usual) = (mode, mode);
                row.follow(running);
                row.mistaken = false;
                row.dirty = true;
            }
            Heard::Mode(answer) => {
                running.modes = running.modes.saturating_sub(1);
                let refused = answer.as_ref().err().cloned();
                if let Ok(mode) = answer {
                    (running.mode, running.agreed) = (mode, mode);
                } else if running.modes == 0 {
                    row.chosen = running.agreed;
                }
                row.follow(running);
                if let Some(why) = refused {
                    self.trouble(Some(&id), &format!("Claude cannot change to that mode here. It says: {why}"));
                }
            }
            Heard::NotStopped(why) => {
                self.trouble(Some(&id), &format!("Claude could not stop that. It says: {why}"));
            }
            Heard::Line(line) => {
                if line["type"] == "system" && line["permissionMode"].is_string() {
                    let mode = talk::mode(&line["permissionMode"]);
                    // Its plan was agreed to, and it goes on as it was before.
                    let planned = running.mode == Some(Mode::Plan) && matches!(row.chosen, None | Some(Mode::Plan));
                    if running.modes == 0 && planned && mode != Some(Mode::Plan) {
                        row.chosen = mode.filter(|_| mode != row.usual);
                        running.agreed = row.chosen;
                    }
                    running.mode = mode;
                    row.follow(running);
                }
                let turns = row.chat.turns();
                row.chat.hear(&line);
                row.chat.stamp(now());
                row.dirty = true;
                if line["type"] == "assistant" {
                    row.touched = now();
                }
                if row.chat.turns() != turns {
                    let stopped = row.stopping.take().is_some();
                    row.unread = !stopped && !row.chat.working();
                    (row.turned, row.touched) = (true, now());
                    self.look(at);
                    self.save_soon();
                }
            }
            Heard::Asked(request) => {
                row.asks.push_back(*request);
                (row.touched, row.dirty) = (now(), true);
            }
            Heard::Withdrawn(request) => {
                row.asks.retain(|asked| asked.id != request);
                row.dirty = true;
            }
            Heard::Strange(request) => {
                eprintln!("bellboard: a session asked for something this app does not know");
                if let Process::Talk(talk) = &running.process {
                    talk.cannot(&request);
                }
            }
            Heard::Screen(event) => {
                if let Process::Screen(term) = &mut running.process {
                    running.ready = true;
                    running.changed = true;
                    if let Some(text) = term.on_event(event) {
                        (self.heard)(Event::Copied { text });
                    }
                }
            }
            Heard::Ended { .. } => {}
        }
    }

    fn has_ended(&mut self, id: &str, code: Option<i32>, words: &str) {
        let Some(running) = self.running.remove(id) else { return };
        let Some(at) = self.at(id) else { return };
        let row = &mut self.rows[at];
        row.dirty = true;
        // What was allowed only until it sleeps is over.
        row.mode = row.chosen.or(row.usual);
        match &running.process {
            Process::Screen(term) => {
                if running.ending.is_none() {
                    row.want = Want::Rest;
                    // One that ends at once never was a screen, and what it showed says why.
                    if running.started.elapsed() < Duration::from_secs(3) {
                        let words = words::ended(None, &term.text());
                        self.trouble(Some(id), &words);
                    }
                }
                let row = &mut self.rows[at];
                row.terminal = row.want == Want::Screen;
                self.read(at);
            }
            Process::Talk(_) => {
                let busy = row.chat.working() || !row.asks.is_empty() || !running.ready;
                row.asks.clear();
                row.stopping = None;
                match &running.ending {
                    Some(End { forced: true, .. }) => {
                        row.chat.cut_off();
                        row.halt.get_or_insert(Halt::Stopped);
                    }
                    Some(_) => row.chat.end(),
                    None if !busy => {
                        if code != Some(0) {
                            eprintln!("bellboard: a quiet session ended by itself with {code:?}");
                        }
                        row.want = Want::Rest;
                        row.chat.end();
                    }
                    None => {
                        // The same messages go to the next one.
                        let wrong = ["No conversation found", "already in use"].iter().any(|text| words.contains(text));
                        if wrong && !running.ready && !row.mistaken {
                            row.mistaken = true;
                            return self.drive(id);
                        }
                        eprintln!("bellboard: a session ended in the middle of something with {code:?}");
                        self.fail(at, &words::ended(code, words));
                    }
                }
                self.rows[at].chat.stamp(now());
                self.rows[at].mark = self.mark(at);
                self.give_back(at);
                self.drive(id);
            }
        }
    }
}

fn read_one(config: &Path, folder: &Path, id: Id) -> Msg {
    let Some(path) = claude::transcript(config, folder, &id) else { return Msg::Read(id, Transcript::Missing) };
    let mark = Mark::of(&path);
    let transcript = match claude::read(&path) {
        Ok(chat) => Transcript::There(Box::new(chat), mark),
        Err(err) => {
            eprintln!("bellboard: reading a conversation failed: {err}");
            Transcript::Unreadable
        }
    };
    Msg::Read(id, transcript)
}

impl Row {
    /// The folder it is about, also when it works in a copy.
    fn origin(&self) -> &Path {
        self.from.as_deref().unwrap_or(&self.folder)
    }

    fn headline(&self) -> String {
        Some(self.chat.headline()).filter(|line| self.read && !line.is_empty()).unwrap_or_else(|| self.kept.0.clone())
    }

    fn gist(&self) -> String {
        Some(self.chat.gist()).filter(|gist| self.read && !gist.is_empty()).unwrap_or_else(|| self.kept.1.clone())
    }

    /// It is in the mode it says, unless it has not heard the latest choice yet.
    fn follow(&mut self, running: &Running) {
        if running.modes == 0 {
            self.mode = running.mode;
            self.dirty = true;
        }
    }

    fn look_at(&mut self) {
        self.unread = false;
        self.seen = self.chat.len();
    }

    /// Follows what Claude Code writes down about the session on its own screen.
    fn watch(&mut self, live: Option<&claude::Live>) {
        let (status, line) = match live.and_then(|live| Some((live.status.as_deref()?, live.waiting_for.as_deref()))) {
            Some(("busy", _)) => (State::Working, "Working"),
            Some(("waiting", Some(what))) if what.contains("permission") => (State::Asking, "Needs your OK"),
            Some(("waiting", _)) => (State::Asking, "Has a question"),
            Some(_) => (State::Ready, "On its own screen"),
            None => (self.status, "On its own screen"),
        };
        if status != self.status {
            if self.status == State::Working && status == State::Ready {
                self.unread = true;
            }
            self.touched = now();
        }
        self.dirty |= status != self.status || line != self.status_line;
        (self.status, self.status_line) = (status, line);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::channel;

    #[test]
    fn a_fault_costs_one_message_and_is_told() {
        let (messages, _inbox) = channel();
        let (sender, heard) = channel();
        let home = std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
        let mut board =
            Board::new(Settings::usual(Some(home)), messages, Box::new(move |event| drop(sender.send(event))));
        board.guarded(|_| panic!("on purpose"));
        board.guarded(|board| board.take(Msg::Do(Command::Dark { on: true })));
        assert!(board.dark);
        assert!(matches!(heard.try_recv(), Ok(Event::Trouble { id: None, .. })));
    }
}

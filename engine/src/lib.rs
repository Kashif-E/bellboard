//! Bellboard's engine: runs Claude Code sessions and turns what they send into conversations.
//!
//! The app talks to it through the three C functions at the end, which pass the messages in
//! `protocol.rs` as JSON. Rust talks to it through `Engine`.

// Events are sent one at a time and not kept, so their size does not matter.
#[allow(clippy::large_enum_variant)]
pub mod protocol;

mod ask;
mod board;
mod buddy;
mod changes;
mod chat;
mod claude;
mod git;
mod host;
mod keys;
mod notebook;
mod shell;
mod steps;
mod store;
mod talk;
mod term;
mod words;
mod work;

use board::{Board, Msg};
use protocol::{Command, Event};
use std::ffi::{CStr, OsStr, c_char, c_void};
use std::os::unix::ffi::OsStrExt;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Sender, channel};
use std::thread::JoinHandle;
use std::time::Duration;

/// Where things are, and what only tests change.
#[derive(Debug, Clone)]
pub struct Settings {
    /// Where the board is saved and copies are made.
    pub home: PathBuf,
    /// The person's home folder.
    pub person: PathBuf,
    /// Claude Code's own folder, `~/.claude`.
    pub config: PathBuf,
    /// The file that says which folders are trusted, `~/.claude.json`.
    pub trust: PathBuf,
    pub shell: PathBuf,
    /// Set for every session on top of the app's own environment.
    pub env: Vec<(String, String)>,
    /// Passed to Claude before everything else.
    pub args: Vec<String>,
    /// How long a session that has nothing to do keeps its process.
    pub quiet: Duration,
    /// Folders that are not worth offering again.
    pub skip: Vec<PathBuf>,
}

impl Settings {
    /// `home` is where the board is saved; None for the usual place.
    pub fn usual(home: Option<PathBuf>) -> Self {
        let path = |name: &str| std::env::var_os(name).filter(|value| !value.is_empty()).map(PathBuf::from);
        let person = path("HOME").unwrap_or_else(|| "/".into());
        let config = path("CLAUDE_CONFIG_DIR");
        let known = |shell: &PathBuf| ["zsh", "bash"].iter().any(|name| shell.ends_with(name));
        Self {
            home: home
                .or_else(|| path("BELLBOARD_HOME"))
                .unwrap_or_else(|| person.join("Library/Application Support/Bellboard")),
            trust: config.as_ref().unwrap_or(&person).join(".claude.json"),
            config: config.unwrap_or_else(|| person.join(".claude")),
            shell: path("SHELL").filter(known).unwrap_or_else(|| "/bin/zsh".into()),
            env: Vec::new(),
            args: Vec::new(),
            quiet: Duration::from_secs(30 * 60),
            skip: ["/private/tmp", "/private/var", "/tmp", "/var"].map(PathBuf::from).to_vec(),
            person,
        }
    }
}

pub struct Engine {
    messages: Sender<Msg>,
    thread: Option<JoinHandle<()>>,
}

impl Engine {
    /// `heard` is called on the engine's own thread, first with `Event::Hello`, or only with
    /// `Event::Busy` when another engine has this board.
    pub fn start(settings: Settings, mut heard: impl FnMut(Event) + Send + 'static) -> std::io::Result<Self> {
        let (messages, inbox) = channel();
        let own = messages.clone();
        let thread =
            std::thread::Builder::new().name("engine".into()).spawn(move || match store::hold(&settings.home) {
                // Kept until every session has ended and the board is saved.
                Ok(_hold) => Board::new(settings, own, Box::new(heard)).run(&inbox),
                Err(store::Busy) => heard(Event::Busy),
            })?;
        Ok(Self { messages, thread: Some(thread) })
    }

    /// Never blocks.
    pub fn send(&self, command: Command) {
        self.post(Msg::Do(command));
    }

    fn post(&self, message: Msg) {
        if self.messages.send(message).is_err() {
            eprintln!("bellboard: the engine has stopped and cannot be told anything");
        }
    }
}

impl Drop for Engine {
    /// Ends every session, saves, and waits until both are done.
    fn drop(&mut self) {
        self.post(Msg::Stop);
        if self.thread.take().is_some_and(|thread| thread.join().is_err()) {
            eprintln!("bellboard: the engine ended with a fault");
        }
    }
}

// ── The C side, as in app/Sources/CEngine/include/engine.h ───────────────────────────────────────

type HeardC = extern "C" fn(context: *mut c_void, json: *const u8, length: usize);

struct Context(*mut c_void);
// The app says that its context may be used from the engine's thread, by handing it over.
unsafe impl Send for Context {}

impl Context {
    fn tell(&self, heard: HeardC, event: &Event) {
        match serde_json::to_vec(event) {
            Ok(json) => heard(self.0, json.as_ptr(), json.len()),
            Err(err) => eprintln!("bellboard: writing an event down failed: {err}"),
        }
    }
}

/// # Safety
/// `home` is null or a C string, and `context` can be used from another thread until `bb_stop` returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bb_start(home: *const c_char, heard: Option<HeardC>, context: *mut c_void) -> *mut c_void {
    let Some(heard) = heard else { return std::ptr::null_mut() };
    let home = (!home.is_null()).then(|| unsafe { CStr::from_ptr(home) });
    let home = home.map(|home| Path::new(OsStr::from_bytes(home.to_bytes())).to_path_buf());
    let context = Context(context);
    let started = catch_unwind(AssertUnwindSafe(|| {
        Engine::start(Settings::usual(home), move |event| {
            let context = &context;
            context.tell(heard, &event);
        })
    }));
    match started {
        Ok(Ok(engine)) => Box::into_raw(Box::new(engine)).cast(),
        Ok(Err(err)) => {
            eprintln!("bellboard: starting the engine failed: {err}");
            std::ptr::null_mut()
        }
        Err(_) => std::ptr::null_mut(),
    }
}

/// # Safety
/// `engine` came from `bb_start` and was not stopped; `json` has `length` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bb_send(engine: *mut c_void, json: *const u8, length: usize) {
    if engine.is_null() || json.is_null() {
        return;
    }
    let (engine, json) = unsafe { (&*engine.cast::<Engine>(), std::slice::from_raw_parts(json, length)) };
    let sent = catch_unwind(AssertUnwindSafe(|| match serde_json::from_slice(json) {
        Ok(command) => engine.send(command),
        Err(err) => {
            eprintln!("bellboard: a command could not be read: {err}");
            engine.post(Msg::Trouble(None, "Bellboard did not understand itself. That did not happen.".into()));
        }
    }));
    if sent.is_err() {
        eprintln!("bellboard: passing a command on failed");
    }
}

/// # Safety
/// `engine` came from `bb_start` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bb_stop(engine: *mut c_void) {
    if engine.is_null() {
        return;
    }
    let engine = unsafe { Box::from_raw(engine.cast::<Engine>()) };
    if catch_unwind(AssertUnwindSafe(|| drop(engine))).is_err() {
        eprintln!("bellboard: stopping the engine failed");
    }
}

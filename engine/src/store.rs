//! What is remembered between launches: the sessions on the board, the folders that were allowed, and
//! whatever the window wants kept. The old app's file, `state.json`, is read once and never written, so
//! the two apps cannot harm each other.

use crate::protocol::Mode;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs::{self, File, TryLockError};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

const BOARD: &str = "board.json";
const OLD: &str = "state.json";

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Saved {
    pub session_id: String,
    pub cwd: PathBuf,
    /// Claude's title for the conversation.
    #[serde(default)]
    pub name: Option<String>,
    /// The buddy's number.
    #[serde(default)]
    pub guest: Option<u8>,
    /// The folder a copy was made of.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<PathBuf>,
    /// The copy is still to be made.
    #[serde(default, skip_serializing_if = "is_false")]
    pub wants_copy: bool,
    /// 2 for the second session in the folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub number: Option<usize>,
    #[serde(default)]
    pub line: String,
    #[serde(default)]
    pub gist: String,
    /// Milliseconds since 1970.
    #[serde(default)]
    pub touched: u64,
    #[serde(default)]
    pub unread: bool,
    /// Items at the end that had not been looked at. Counted from the end, because a long
    /// conversation is read back without its beginning.
    #[serde(default)]
    pub unseen: usize,
    /// Written, but the app was closed before Claude could take it up.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub waiting: Vec<String>,
    /// Chosen for this session. Otherwise Claude Code's settings decide.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<Mode>,
}

fn is_false(value: &bool) -> bool {
    !value
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    pub sessions: Vec<Saved>,
    /// Taken off the board, the last one first. Claude's own history leaves out what was not typed in a terminal.
    pub closed: Vec<Saved>,
    pub trusted: Vec<PathBuf>,
    pub ui: Value,
}

/// Says that this board is in use, for as long as it is kept.
pub struct Hold(File);

impl Drop for Hold {
    /// Not left to closing the file: a process that is just being started may still have it open too.
    fn drop(&mut self) {
        if let Err(err) = self.0.unlock() {
            eprintln!("bellboard: letting go of the board failed: {err}");
        }
    }
}

/// Another engine has the board.
pub struct Busy;

/// Takes the board for this engine alone. Without a hold it goes on all the same: a folder that no lock
/// can be had in must not keep anybody from working.
pub fn hold(dir: &Path) -> Result<Option<Hold>, Busy> {
    let file = fs::create_dir_all(dir)
        .and_then(|()| File::options().create(true).truncate(false).write(true).open(dir.join("board.lock")));
    let locked = file.map_err(TryLockError::Error).and_then(|file| file.try_lock().map(|()| file));
    match locked {
        Ok(file) => Ok(Some(Hold(file))),
        Err(TryLockError::WouldBlock) => Err(Busy),
        Err(TryLockError::Error(err)) => {
            eprintln!("bellboard: taking hold of the board failed: {err}");
            Ok(None)
        }
    }
}

/// What was saved, as far as it could be read.
#[derive(Debug, Default, PartialEq)]
pub struct Loaded {
    pub state: State,
    /// What the person should hear about it.
    pub words: Option<String>,
    /// There is a file that could not be read or put aside, and it must not be written over.
    pub locked: bool,
}

pub fn load(dir: &Path) -> Loaded {
    let read = |name: &str| match fs::read(dir.join(name)) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    };
    let found = read(BOARD).and_then(|ours| Ok((ours.is_some(), if ours.is_some() { ours } else { read(OLD)? })));
    let (ours, bytes) = match found {
        Ok((ours, Some(bytes))) => (ours, bytes),
        Ok((_, None)) => return Loaded::default(),
        Err(err) => {
            eprintln!("bellboard: reading saved sessions failed: {err}");
            return shut();
        }
    };
    let (state, whole) = parse(&bytes);
    if whole {
        return Loaded { state, ..Loaded::default() };
    }
    // The old app's file stays where it is. Ours is about to be written over.
    let kept = if ours { put_aside(dir) } else { Ok(dir.join(OLD)) };
    match kept {
        Ok(kept) => {
            let what = match state == State::default() {
                true => "Your saved sessions could not be read, so the board starts empty.",
                false => "Some of your saved sessions could not be read and are left out.",
            };
            let words = Some(format!("{what} The file is kept here: {}", kept.display()));
            Loaded { state, words, locked: false }
        }
        Err(err) => {
            eprintln!("bellboard: keeping a copy of the saved sessions failed: {err}");
            shut()
        }
    }
}

fn shut() -> Loaded {
    let words = "Your saved sessions could not be read. They are left as they are, and nothing new is saved until Bellboard is opened again.";
    Loaded { state: State::default(), words: Some(words.into()), locked: true }
}

/// One entry that makes no sense costs that entry only. The second value says whether all of it did.
fn parse(bytes: &[u8]) -> (State, bool) {
    let mut whole = true;
    let mut all: serde_json::Map<String, Value> = sound(serde_json::from_slice(bytes), &mut whole).unwrap_or_default();
    let state = State {
        sessions: list(all.remove("sessions"), &mut whole),
        closed: list(all.remove("closed"), &mut whole),
        trusted: list(all.remove("trusted"), &mut whole),
        ui: all.remove("ui").unwrap_or_default(),
    };
    (state, whole)
}

fn list<T: DeserializeOwned>(value: Option<Value>, whole: &mut bool) -> Vec<T> {
    let each: Vec<Value> = value.and_then(|value| sound(serde_json::from_value(value), whole)).unwrap_or_default();
    each.into_iter().filter_map(|one| sound(serde_json::from_value(one), whole)).collect()
}

fn sound<T>(read: serde_json::Result<T>, whole: &mut bool) -> Option<T> {
    if let Err(err) = &read {
        eprintln!("bellboard: something in the saved sessions is unreadable: {err}");
        *whole = false;
    }
    read.ok()
}

/// Keeps a damaged board under a name of its own, with the day and the time in it.
fn put_aside(dir: &Path) -> std::io::Result<PathBuf> {
    let time = when(SystemTime::now());
    let name = |n: usize| match n {
        1 => format!("board.unreadable.{time}.json"),
        n => format!("board.unreadable.{time}-{n}.json"),
    };
    let Some(kept) = (1..1000).map(|n| dir.join(name(n))).find(|path| !path.exists()) else {
        return Err(std::io::Error::other("there is no name left for it"));
    };
    fs::rename(dir.join(BOARD), &kept)?;
    Ok(kept)
}

/// "2026-12-25-180512", in the person's own time.
fn when(time: SystemTime) -> String {
    let seconds = time.duration_since(SystemTime::UNIX_EPOCH).map(|time| time.as_secs()).unwrap_or_default();
    let seconds = seconds as libc::time_t;
    let mut parts: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&seconds, &mut parts) }.is_null() {
        return seconds.to_string();
    }
    let (year, month) = (parts.tm_year + 1900, parts.tm_mon + 1);
    let (day, hour, minute, second) = (parts.tm_mday, parts.tm_hour, parts.tm_min, parts.tm_sec);
    format!("{year}-{month:02}-{day:02}-{hour:02}{minute:02}{second:02}")
}

/// Written beside the old file and swapped in, so a crash or a power cut mid-write cannot lose the board.
pub fn save(dir: &Path, state: &State) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    let bytes = serde_json::to_vec_pretty(state)?;
    let next = dir.join(format!("board.{}.next", uuid::Uuid::new_v4()));
    let written = File::create_new(&next).and_then(|mut file| {
        file.write_all(&bytes)?;
        file.sync_all()
    });
    let saved = written.and_then(|()| fs::rename(&next, dir.join(BOARD)));
    if saved.is_err()
        && let Err(err) = fs::remove_file(&next)
        && err.kind() != ErrorKind::NotFound
    {
        eprintln!("bellboard: tidying up after a failed save failed: {err}");
    }
    saved
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn temp() -> PathBuf {
        std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()))
    }

    #[test]
    fn round_trips() {
        let dir = temp();
        let session =
            Saved { session_id: "a".into(), cwd: "/x".into(), guest: Some(3), number: Some(2), ..Saved::default() };
        let state = State {
            sessions: vec![session.clone()],
            closed: vec![session],
            trusted: vec!["/x".into()],
            ui: json!({"size": 17}),
        };
        save(&dir, &state).unwrap();
        let loaded = load(&dir);
        let files: Vec<_> = fs::read_dir(&dir).unwrap().map(|file| file.unwrap().file_name()).collect();
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(loaded, Loaded { state, ..Loaded::default() });
        assert_eq!(files, [BOARD], "nothing else is left lying about");
    }

    #[test]
    fn the_old_apps_file_is_read_once_and_never_touched() {
        let dir = temp();
        fs::create_dir_all(&dir).unwrap();
        let old = json!({
            "sessions": [{"session_id": "a", "cwd": "/x", "name": "Fix it", "guest": 42}, {"session_id": "b", "cwd": "/y"}],
            "selected": 1, "window": [1.0, 2.0, 3.0, 4.0], "cell_width": 8.0, "muted": true, "look": "board",
            "hide_buddy": false, "layout": {"root": null, "focus": null}
        })
        .to_string();
        fs::write(dir.join(OLD), &old).unwrap();
        let Loaded { mut state, words: None, locked: false } = load(&dir) else { panic!() };
        assert_eq!((state.sessions[0].name.as_deref(), state.sessions[0].guest), (Some("Fix it"), Some(42)));
        assert_eq!(state.sessions[1].session_id, "b");
        state.sessions.truncate(1);
        save(&dir, &state).unwrap();
        assert_eq!(fs::read_to_string(dir.join(OLD)).unwrap(), old);
        assert_eq!(load(&dir).state, state, "from now on the new file counts");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_unreadable_board_is_kept_and_told_about() {
        let dir = temp();
        fs::create_dir_all(&dir).unwrap();
        let mut kept = Vec::new();
        for text in ["{ nope", "", "[]"] {
            fs::write(dir.join(BOARD), text).unwrap();
            let loaded = load(&dir);
            assert_eq!((loaded.state, loaded.locked), (State::default(), false));
            let words = loaded.words.unwrap();
            assert!(words.starts_with("Your saved sessions could not be read, so the board starts empty."), "{words}");
            let path = PathBuf::from(words.split_once("here: ").unwrap().1);
            assert_eq!(fs::read_to_string(&path).unwrap(), text);
            assert!(!kept.contains(&path) && !dir.join(BOARD).exists());
            kept.push(path);
        }
        fs::create_dir(dir.join(BOARD)).unwrap();
        assert!(load(&dir).locked, "something is there that cannot be read");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn one_bad_entry_costs_one_session() {
        let dir = temp();
        fs::create_dir_all(&dir).unwrap();
        let text = json!({
            "sessions": [{"session_id": "a", "cwd": "/x"}, {"session_id": "b"}, 7, {"session_id": "c", "cwd": "/x", "unseen": -1}],
            "closed": {"no": "list"}, "trusted": ["/x", null], "ui": {"size": 17}
        })
        .to_string();
        fs::write(dir.join(OLD), &text).unwrap();
        let loaded = load(&dir);
        let ids: Vec<&str> = loaded.state.sessions.iter().map(|saved| saved.session_id.as_str()).collect();
        assert_eq!(ids, ["a"]);
        assert_eq!((loaded.state.trusted, loaded.state.ui), (vec!["/x".into()], json!({"size": 17})));
        assert!(loaded.state.closed.is_empty() && !loaded.locked);
        let words = format!(
            "Some of your saved sessions could not be read and are left out. The file is kept here: {}",
            dir.join(OLD).display()
        );
        assert_eq!(loaded.words, Some(words));
        assert_eq!(fs::read_to_string(dir.join(OLD)).unwrap(), text);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_board_is_held_by_one_at_a_time() {
        let (dir, other) = (temp(), temp());
        let Ok(Some(first)) = hold(&dir) else { panic!() };
        assert!(hold(&dir).is_err());
        assert!(matches!(hold(&other), Ok(Some(_))), "each board has a lock of its own");
        drop(first);
        assert!(matches!(hold(&dir), Ok(Some(_))));
        fs::remove_dir_all(&dir).unwrap();
        fs::remove_dir_all(&other).unwrap();
    }

    #[test]
    fn a_first_launch_is_empty() {
        assert_eq!(load(&temp()), Loaded::default());
    }
}

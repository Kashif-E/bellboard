//! What the app remembers between launches: which sessions are on the board, and the window.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Saved {
    pub session_id: String,
    pub cwd: PathBuf,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub guest: Option<crate::guest::Guest>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    pub sessions: Vec<Saved>,
    pub selected: usize,
    /// x, y, width, height
    pub window: Option<[f32; 4]>,
    pub cell_width: Option<f32>,
    pub muted: bool,
    pub look: crate::theme::Look,
    pub hide_buddy: bool,
    /// The panes on show, naming sessions by their place in `sessions`.
    pub layout: crate::layout::Layout,
}

pub fn dir() -> PathBuf {
    if cfg!(test) {
        let own = format!("bellboard-tests/{:?}", std::thread::current().id());
        return std::env::temp_dir().join(own);
    }
    std::env::var_os("BELLBOARD_HOME").map(PathBuf::from).unwrap_or_else(|| {
        crate::claude::home().join("Library/Application Support/Bellboard")
    })
}

pub fn load(dir: &Path) -> State {
    let path = dir.join("state.json");
    let text = match fs::read_to_string(&path) {
        Ok(text) => text,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return State::default(),
        Err(err) => {
            eprintln!("bellboard: reading saved sessions failed: {err}");
            return State::default();
        }
    };
    serde_json::from_str(&text).unwrap_or_else(|err| {
        eprintln!("bellboard: saved sessions are unreadable, keeping a copy: {err}");
        if let Err(err) = fs::rename(&path, dir.join("state.unreadable.json")) {
            eprintln!("bellboard: keeping that copy failed: {err}");
        }
        State::default()
    })
}

/// Written beside the old file and swapped in, so a crash mid-write cannot lose the board.
pub fn save(dir: &Path, state: &State) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    let next = dir.join("state.json.next");
    fs::write(&next, serde_json::to_vec_pretty(state)?)?;
    fs::rename(next, dir.join("state.json"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp() -> PathBuf {
        std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()))
    }

    #[test]
    fn round_trips() {
        let dir = temp();
        let state = State {
            sessions: vec![Saved { session_id: "a".into(), cwd: "/x".into(), name: Some("n".into()), guest: None }],
            selected: 0,
            window: Some([1.0, 2.0, 3.0, 4.0]),
            cell_width: Some(8.0),
            muted: true,
            look: crate::theme::Look::Board,
            hide_buddy: true,
            layout: crate::layout::Layout::grid(&[0], 100.0, 100.0),
        };
        save(&dir, &state).unwrap();
        let loaded = load(&dir);
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(loaded, state);
    }

    #[test]
    fn unreadable_state_is_kept_not_overwritten() {
        let dir = temp();
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("state.json"), "{ nope").unwrap();
        assert_eq!(load(&dir), State::default());
        let copy = fs::read_to_string(dir.join("state.unreadable.json")).unwrap();
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(copy, "{ nope");
    }

    #[test]
    fn a_first_launch_is_empty() {
        assert_eq!(load(&temp()), State::default());
    }
}

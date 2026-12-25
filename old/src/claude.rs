//! What Claude Code already writes to disk about its sessions, read and never written.
//!
//! `~/.claude/sessions/<pid>.json` holds the live state of every running session, and
//! `~/.claude/history.jsonl` holds every prompt with its folder and session id.

use serde::Deserialize;
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

pub fn config_dir() -> PathBuf {
    // Tests never see, let alone touch, the real sessions.
    if cfg!(test) {
        return std::env::temp_dir().join("bellboard-tests/claude");
    }
    std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".claude"))
}

pub fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Live {
    pub pid: u32,
    pub session_id: String,
    pub cwd: PathBuf,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub name_source: Option<String>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub waiting_for: Option<String>,
    #[serde(default)]
    pub status_updated_at: Option<u64>,
    #[serde(default)]
    pub kind: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Activity {
    /// Claude is in the middle of a turn.
    Working,
    /// Claude has stopped and cannot go on without the person.
    NeedsOk,
    NeedsAnswer,
    /// The turn is over; it is the person's move but nothing is blocked.
    Ready,
}

impl Activity {
    pub fn needs_you(self) -> bool {
        matches!(self, Activity::NeedsOk | Activity::NeedsAnswer)
    }
}

impl Live {
    /// What the conversation is about. Until Claude or the person names it, the name is only the
    /// folder's with a number, which says nothing the row does not already say.
    pub fn title(&self) -> Option<&str> {
        self.name.as_deref().filter(|_| self.name_source.as_deref() != Some("derived"))
    }

    pub fn activity(&self) -> Activity {
        match self.status.as_deref() {
            Some("busy") => Activity::Working,
            Some("waiting") => match self.waiting_for.as_deref() {
                Some(reason) if reason.contains("permission") => Activity::NeedsOk,
                _ => Activity::NeedsAnswer,
            },
            _ => Activity::Ready,
        }
    }
}

/// Reads every session file. A file that is half written or in a shape this version does not know
/// is logged and skipped, so one bad file cannot hide the others.
pub fn read_live(dir: &Path) -> Vec<Live> {
    let entries = match fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotFound {
                eprintln!("bellboard: reading the sessions folder failed: {err}");
            }
            return Vec::new();
        }
    };
    let mut live: Vec<Live> = entries
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
        .filter_map(|path| {
            let text = fs::read_to_string(&path).ok()?;
            match serde_json::from_str(&text) {
                Ok(live) => Some(live),
                Err(err) => {
                    log_once(format!("bellboard: a session file could not be read: {err}"));
                    None
                }
            }
        })
        .collect();
    live.sort_by_key(|session| session.pid);
    live
}

/// The folder is read twice a second, so the same complaint is only worth making once in a row.
fn log_once(message: String) {
    static LAST: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());
    let mut last = LAST.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    if *last != message {
        eprintln!("{message}");
        *last = message;
    }
}

/// Session files outlive a crash, so a file only counts while its process does.
pub fn is_running(pid: u32) -> bool {
    unsafe { libc::kill(pid as i32, 0) == 0 }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Past {
    pub session_id: String,
    pub cwd: PathBuf,
    pub title: String,
    pub last_used: u64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Folder {
    pub path: PathBuf,
    pub last_used: u64,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct History {
    pub folders: Vec<Folder>,
    pub conversations: Vec<Past>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Prompt {
    #[serde(default)]
    display: String,
    #[serde(default)]
    timestamp: u64,
    project: Option<PathBuf>,
    session_id: Option<String>,
}

/// Folders and conversations, most recent first. The title is the first real prompt: slash
/// commands say nothing about what the conversation was for.
pub fn parse_history(text: &str) -> History {
    let mut folders: HashMap<PathBuf, u64> = HashMap::new();
    let mut conversations: HashMap<String, Past> = HashMap::new();
    for line in text.lines() {
        let Ok(prompt) = serde_json::from_str::<Prompt>(line) else { continue };
        let Some(project) = prompt.project else { continue };
        let used = folders.entry(project.clone()).or_default();
        *used = (*used).max(prompt.timestamp);
        let Some(id) = prompt.session_id else { continue };
        let past = conversations.entry(id.clone()).or_insert_with(|| Past {
            session_id: id,
            cwd: project,
            title: String::new(),
            last_used: 0,
        });
        past.last_used = past.last_used.max(prompt.timestamp);
        let first_line = prompt.display.trim().lines().next().unwrap_or("").trim();
        if past.title.is_empty() && !first_line.is_empty() && !first_line.starts_with('/') {
            past.title = first_line.chars().take(120).collect();
        }
    }
    let mut folders: Vec<Folder> =
        folders.into_iter().map(|(path, last_used)| Folder { path, last_used }).collect();
    folders.sort_by(|a, b| b.last_used.cmp(&a.last_used).then(a.path.cmp(&b.path)));
    let mut conversations: Vec<Past> =
        conversations.into_values().filter(|past| !past.title.is_empty()).collect();
    conversations
        .sort_by(|a, b| b.last_used.cmp(&a.last_used).then(a.session_id.cmp(&b.session_id)));
    History { folders, conversations }
}

/// Claude names a conversation's folder by replacing everything but letters and digits.
pub fn transcript_path(config: &Path, cwd: &Path, session_id: &str) -> PathBuf {
    let slug: String = cwd
        .to_string_lossy()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    config.join("projects").join(slug).join(format!("{session_id}.jsonl"))
}

/// The newest title Claude gave the conversation. Transcripts reach hundreds of megabytes and the
/// title is rewritten as they grow, so only the tail is read.
pub fn title_from_transcript(path: &Path) -> Option<String> {
    const TAIL: u64 = 256 * 1024;
    let mut file = fs::File::open(path).ok()?;
    let len = file.metadata().ok()?.len();
    file.seek(SeekFrom::Start(len.saturating_sub(TAIL))).ok()?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).ok()?;
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Title {
        ai_title: String,
    }
    String::from_utf8_lossy(&bytes)
        .lines()
        .rev()
        .filter(|line| line.contains("\"ai-title\""))
        .find_map(|line| serde_json::from_str::<Title>(line).ok())
        .map(|title| title.ai_title)
}

/// History as the opener shows it: only folders that still exist, only conversations that can
/// still be resumed, with Claude's own titles where it wrote one.
pub fn load_history(config: &Path) -> History {
    let text = match fs::read(config.join("history.jsonl")) {
        Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
        Err(err) => {
            eprintln!("bellboard: reading the prompt history failed: {err}");
            return History::default();
        }
    };
    let mut history = parse_history(&text);
    history.folders.retain(|folder| {
        !folder.path.starts_with("/private/tmp")
            && !folder.path.starts_with("/private/var")
            && folder.path.is_dir()
    });
    history.folders.truncate(60);
    let mut kept = Vec::new();
    for mut past in history.conversations {
        if kept.len() == 80 {
            break;
        }
        let transcript = transcript_path(config, &past.cwd, &past.session_id);
        if !past.cwd.is_dir() || !transcript.is_file() {
            continue;
        }
        if let Some(title) = title_from_transcript(&transcript) {
            past.title = title;
        }
        kept.push(past);
    }
    history.conversations = kept;
    history
}

/// `/Users/me/Desktop/Beacon` reads as `~/Desktop/Beacon`.
pub fn short_path(path: &Path) -> String {
    match path.strip_prefix(home()) {
        Ok(rest) if rest.as_os_str().is_empty() => "~".into(),
        Ok(rest) => format!("~/{}", rest.display()),
        Err(_) => path.display().to_string(),
    }
}

pub fn folder_name(path: &Path) -> String {
    if path == home() {
        return "Home".into();
    }
    path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_else(|| "/".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn live(json: &str) -> Live {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn a_permission_prompt_needs_an_ok() {
        let session = live(
            r#"{"pid":1780,"sessionId":"a","cwd":"/x","status":"waiting","waitingFor":"permission prompt","peerProtocol":1}"#,
        );
        assert_eq!(session.activity(), Activity::NeedsOk);
        assert!(session.activity().needs_you());
    }

    #[test]
    fn waiting_for_anything_else_needs_an_answer() {
        let numbered = r#"{"pid":1,"sessionId":"a","cwd":"/x","name":"x-47","nameSource":"derived"}"#;
        assert_eq!(live(numbered).title(), None);
        assert_eq!(live(&numbered.replace("derived", "auto")).title(), Some("x-47"));
        let named = live(r#"{"pid":1,"sessionId":"a","cwd":"/x","status":"waiting","waitingFor":"input needed"}"#);
        let bare = live(r#"{"pid":1,"sessionId":"a","cwd":"/x","status":"waiting"}"#);
        assert_eq!(named.activity(), Activity::NeedsAnswer);
        assert_eq!(bare.activity(), Activity::NeedsAnswer);
    }

    #[test]
    fn busy_works_and_everything_unknown_is_ready() {
        let busy = live(r#"{"pid":1,"sessionId":"a","cwd":"/x","status":"busy"}"#);
        let idle = live(r#"{"pid":1,"sessionId":"a","cwd":"/x","status":"idle"}"#);
        let new = live(r#"{"pid":1,"sessionId":"a","cwd":"/x"}"#);
        assert_eq!(busy.activity(), Activity::Working);
        assert_eq!(idle.activity(), Activity::Ready);
        assert_eq!(new.activity(), Activity::Ready);
        assert!(!idle.activity().needs_you());
    }

    #[test]
    fn a_broken_session_file_does_not_hide_the_others() {
        let dir = std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("1.json"), r#"{"pid":1,"sess"#).unwrap();
        fs::write(dir.join("2.json"), r#"{"pid":2,"sessionId":"b","cwd":"/x"}"#).unwrap();
        fs::write(dir.join("2.abc.key"), "secret").unwrap();
        let found = read_live(&dir);
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found.iter().map(|s| s.pid).collect::<Vec<_>>(), vec![2]);
    }

    #[test]
    fn history_groups_prompts_and_titles_by_the_first_real_one() {
        let text = concat!(
            r#"{"display":"/clear","timestamp":10,"project":"/a","sessionId":"s1"}"#, "\n",
            r#"{"display":"fix the login\nplease","timestamp":20,"project":"/a","sessionId":"s1"}"#, "\n",
            "not json\n",
            r#"{"display":"later prompt","timestamp":50,"project":"/a","sessionId":"s1"}"#, "\n",
            r#"{"display":"other work","timestamp":40,"project":"/b","sessionId":"s2"}"#, "\n",
            r#"{"display":"/model","timestamp":60,"project":"/b","sessionId":"s3"}"#, "\n",
        );
        let history = parse_history(text);
        let folders: Vec<_> = history.folders.iter().map(|f| f.path.to_str().unwrap()).collect();
        assert_eq!(folders, vec!["/b", "/a"]);
        let titles: Vec<_> = history.conversations.iter().map(|p| p.title.as_str()).collect();
        assert_eq!(titles, vec!["fix the login", "other work"]);
        assert_eq!(history.conversations[0].last_used, 50);
    }

    #[test]
    fn transcript_folder_matches_claudes_naming() {
        let path = transcript_path(Path::new("/c"), Path::new("/Users/me/Desktop/my.app_x"), "id");
        assert_eq!(path, Path::new("/c/projects/-Users-me-Desktop-my-app-x/id.jsonl"));
    }

    #[test]
    fn the_newest_title_wins() {
        let path = std::env::temp_dir().join(format!("bellboard-{}.jsonl", uuid::Uuid::new_v4()));
        let filler = "x".repeat(300 * 1024);
        fs::write(
            &path,
            format!(
                "{{\"type\":\"user\",\"text\":\"{filler}\"}}\n{{\"type\":\"ai-title\",\"aiTitle\":\"Old\",\"sessionId\":\"a\"}}\n{{\"type\":\"ai-title\",\"aiTitle\":\"New\",\"sessionId\":\"a\"}}\n"
            ),
        )
        .unwrap();
        let title = title_from_transcript(&path);
        fs::remove_file(&path).unwrap();
        assert_eq!(title.as_deref(), Some("New"));
    }
}

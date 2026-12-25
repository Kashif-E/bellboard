//! What Claude Code already writes to disk about its sessions, read and never written.
//!
//! `sessions/<pid>.json` holds the state of every running session, `history.jsonl` every prompt typed
//! in a terminal with its folder, `projects/` the conversations, and `.claude.json` the trusted folders.

use crate::chat::{self, Chat};
use crate::protocol::{Earlier, Folder};
use crate::{Settings, git, host};
use serde::Deserialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

// Running sessions

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Live {
    pub pid: u32,
    pub session_id: String,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub waiting_for: Option<String>,
}

fn read_one(path: &Path) -> Option<Live> {
    let text = fs::read_to_string(path).ok()?;
    // Claude Code writes over the old text, and a longer one leaves its tail behind.
    match serde_json::Deserializer::from_str(&text).into_iter().next()? {
        Ok(live) => Some(live),
        Err(err) => {
            eprintln!("bellboard: a session file could not be read: {err}");
            None
        }
    }
}

/// The session a process of ours has on its own screen.
pub fn live(config: &Path, pid: u32) -> Option<Live> {
    read_one(&config.join("sessions").join(format!("{pid}.json")))
}

/// Sessions that run in other apps. `ours` are the processes this app started.
pub fn elsewhere(config: &Path, ours: &[u32]) -> Vec<Live> {
    let entries = match fs::read_dir(config.join("sessions")) {
        Ok(entries) => entries,
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotFound {
                eprintln!("bellboard: reading the sessions folder failed: {err}");
            }
            return Vec::new();
        }
    };
    let paths = entries.flatten().map(|entry| entry.path());
    let files = paths.filter(|path| path.extension().is_some_and(|ext| ext == "json"));
    // Files outlive a crash, so one only counts while its process does.
    files
        .filter_map(|path| read_one(&path))
        .filter(|live| is_running(live.pid) && !started_by(live.pid, ours))
        .collect()
}

fn is_running(pid: u32) -> bool {
    unsafe { libc::kill(pid as i32, 0) == 0 }
}

/// Every process of ours leads a session of its own, and what it starts stays in it.
fn started_by(pid: u32, ours: &[u32]) -> bool {
    let leader = unsafe { libc::getsid(pid as i32) };
    ours.iter().any(|own| *own == pid || *own as i32 == leader)
}

// Trust

/// Whether the person has said that Claude may work in `folder`, to Claude Code or to this app
/// (`allowed`). A yes for a folder covers what is in it, but one for the whole home folder does not.
pub fn trusted(settings: &Settings, allowed: &[PathBuf], folder: &Path) -> bool {
    let above = folder.ancestors().skip(1);
    let near: Vec<&Path> = std::iter::once(folder)
        .chain(above.take_while(|dir| *dir != settings.person && dir.starts_with(&settings.person)))
        .collect();
    if allowed.iter().any(|dir| near.contains(&dir.as_path())) {
        return true;
    }
    let text = match fs::read_to_string(&settings.trust) {
        Ok(text) => text,
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotFound {
                eprintln!("bellboard: reading which folders are trusted failed: {err}");
            }
            return false;
        }
    };
    let all: Value = serde_json::from_str(&text).unwrap_or_else(|err| {
        eprintln!("bellboard: reading which folders are trusted failed: {err}");
        Value::Null
    });
    near.iter().any(|dir| all["projects"][dir.to_string_lossy().as_ref()]["hasTrustDialogAccepted"] == true)
}

// Conversations

/// Claude names a conversation's folder by replacing everything but letters and digits.
fn slug(folder: &Path) -> String {
    folder.to_string_lossy().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect()
}

pub fn transcript(config: &Path, folder: &Path, id: &str) -> Option<PathBuf> {
    let projects = config.join("projects");
    let name = format!("{id}.jsonl");
    let expected = projects.join(slug(folder)).join(&name);
    if expected.is_file() {
        return Some(expected);
    }
    // Very long paths are shortened in a way of Claude's own.
    let folders = fs::read_dir(projects).ok()?;
    folders.flatten().map(|entry| entry.path().join(&name)).find(|path| path.is_file())
}

/// The end of a file as whole lines, and whether something before it was left out.
fn end_of(path: &Path, most: u64) -> std::io::Result<(Vec<u8>, bool)> {
    let mut file = fs::File::open(path)?;
    let start = file.metadata()?.len().saturating_sub(most);
    file.seek(SeekFrom::Start(start))?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes)?;
    if start > 0 {
        let first = bytes.iter().position(|byte| *byte == b'\n').map_or(bytes.len(), |at| at + 1);
        bytes.drain(..first);
    }
    Ok((bytes, start > 0))
}

/// How a transcript was when it was last looked at. Another one means that the conversation went on.
#[derive(Debug, Clone, PartialEq)]
pub struct Mark {
    path: PathBuf,
    size: u64,
    changed: Option<SystemTime>,
}

impl Mark {
    /// None when there is no transcript any more.
    pub fn of(path: &Path) -> Option<Self> {
        match fs::metadata(path) {
            Ok(file) => Some(Self { path: path.into(), size: file.len(), changed: file.modified().ok() }),
            Err(err) => {
                if err.kind() != std::io::ErrorKind::NotFound {
                    eprintln!("bellboard: looking at a conversation failed: {err}");
                }
                None
            }
        }
    }

    pub fn now(&self) -> Option<Self> {
        Self::of(&self.path)
    }
}

/// The conversation so far. Transcripts reach hundreds of megabytes, so only the end is read, from the
/// first thing the person said in it.
pub fn read(path: &Path) -> std::io::Result<Chat> {
    const MOST: u64 = 4 * 1024 * 1024;
    let (bytes, cut) = end_of(path, MOST)?;
    let text = String::from_utf8_lossy(&bytes);
    let mut lines: Vec<Value> = text.lines().filter_map(|line| serde_json::from_str(line).ok()).collect();
    if cut && let Some(first) = lines.iter().position(chat::begins) {
        lines.drain(..first);
    }
    Ok(Chat::read(lines.into_iter(), cut))
}

/// The newest title Claude gave the conversation. It is written again as the file grows.
pub fn title(path: &Path) -> Option<String> {
    const TAIL: u64 = 256 * 1024;
    let (bytes, _) = end_of(path, TAIL).ok()?;
    let text = String::from_utf8_lossy(&bytes);
    let named = |kind: &str, key: &str| {
        let lines = text.lines().rev().filter(|line| line.contains(kind));
        let mut lines = lines.filter_map(|line| serde_json::from_str::<Value>(line).ok());
        lines.find_map(|line| Some(line[key].as_str().filter(|title| !title.is_empty())?.to_string()))
    };
    named("\"custom-title\"", "customTitle").or_else(|| named("\"ai-title\"", "aiTitle"))
}

// Folders and what was done in them

#[derive(Debug, Clone, PartialEq)]
pub struct Past {
    pub id: String,
    pub folder: PathBuf,
    pub title: String,
    /// The first thing the person wrote in it, where Claude's history has it.
    pub said: String,
    pub used: u64,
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

#[derive(Debug, Default)]
struct History {
    folders: HashMap<PathBuf, u64>,
    past: HashMap<String, Past>,
}

impl History {
    /// The title is the first real prompt: commands say nothing about what the conversation was for.
    fn parse(text: &str) -> Self {
        let mut history = Self::default();
        for prompt in text.lines().filter_map(|line| serde_json::from_str::<Prompt>(line).ok()) {
            let Some(folder) = prompt.project else { continue };
            let title = prompt.display.trim().lines().next().unwrap_or_default().trim();
            let title = if title.starts_with('/') { String::new() } else { title.chars().take(120).collect() };
            let id = prompt.session_id.unwrap_or_default();
            history.add(Past { id, folder, said: title.clone(), title, used: prompt.timestamp });
        }
        history
    }

    /// The app knows better than Claude's history where a session of its own belongs.
    fn add_own(&mut self, past: Past) {
        let (id, folder) = (past.id.clone(), past.folder.clone());
        self.add(past);
        if let Some(known) = self.past.get_mut(&id) {
            known.folder = folder;
        }
    }

    fn add(&mut self, past: Past) {
        let used = self.folders.entry(past.folder.clone()).or_default();
        *used = (*used).max(past.used);
        if past.id.is_empty() {
            return;
        }
        let known = self.past.entry(past.id.clone()).or_insert_with(|| Past {
            title: String::new(),
            said: String::new(),
            ..past.clone()
        });
        known.used = known.used.max(past.used);
        if known.title.is_empty() {
            known.title = past.title;
        }
        if known.said.is_empty() {
            known.said = past.said;
        }
    }
}

/// Every conversation there is a transcript of, looked up once: a folder's name says where one should be, but not
/// always, and there can be a thousand folders to look through.
fn transcripts(config: &Path) -> HashMap<String, PathBuf> {
    let projects = match fs::read_dir(config.join("projects")) {
        Ok(projects) => projects,
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotFound {
                eprintln!("bellboard: listing conversations failed: {err}");
            }
            return HashMap::new();
        }
    };
    let inside = |folder: fs::DirEntry| match fs::read_dir(folder.path()) {
        Ok(files) => Some(files),
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotADirectory {
                eprintln!("bellboard: listing the conversations of a folder failed: {err}");
            }
            None
        }
    };
    let files = projects.flatten().filter_map(inside).flatten().flatten();
    let files = files.map(|file| file.path()).filter(|path| path.extension().is_some_and(|kind| kind == "jsonl"));
    files.filter_map(|path| Some((path.file_stem()?.to_str()?.to_string(), path))).collect()
}

/// More than anyone looks through. The title of each is read from its transcript.
pub const MOST_EARLIER: usize = 500;
const MOST_FOLDERS: usize = 200;

/// Folders used lately with what was done in each, the latest first: only folders that still exist and
/// conversations that can still be opened, with Claude's own titles where it wrote one. `own` are the
/// sessions this app knows of, which Claude's history leaves out. Slow: not for the main loop.
pub fn folders(settings: &Settings, own: Vec<Past>, ours: &[u32]) -> Vec<Folder> {
    let text = match fs::read(settings.config.join("history.jsonl")) {
        Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
        Err(err) => {
            if err.kind() != std::io::ErrorKind::NotFound {
                eprintln!("bellboard: reading the prompt history failed: {err}");
            }
            String::new()
        }
    };
    let mut history = History::parse(&text);
    own.into_iter().for_each(|past| history.add_own(past));

    let mut folders: Vec<(PathBuf, u64)> = history.folders.into_iter().collect();
    folders.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    folders.retain(|(path, _)| !settings.skip.iter().any(|skip| path.starts_with(skip)));
    let folders: Vec<(PathBuf, u64)> =
        folders.into_iter().filter(|(path, _)| path.is_dir()).take(MOST_FOLDERS).collect();
    let shown: HashSet<&PathBuf> = folders.iter().map(|(path, _)| path).collect();

    let mut past: Vec<Past> = history.past.into_values().filter(|past| shown.contains(&past.folder)).collect();
    past.sort_by(|a, b| b.used.cmp(&a.used).then(a.id.cmp(&b.id)));
    let transcripts = transcripts(&settings.config);
    // Where it should be goes before a copy that lies somewhere else.
    let find = |past: &Past| {
        let expected = settings.config.join("projects").join(slug(&past.folder)).join(format!("{}.jsonl", past.id));
        if expected.is_file() { Some(expected) } else { transcripts.get(&past.id).cloned() }
    };
    past.retain(|past| transcripts.contains_key(&past.id));
    past.truncate(MOST_EARLIER);
    let running = elsewhere(&settings.config, ours);
    let hosts = if running.is_empty() { host::Hosts::default() } else { host::Hosts::now() };

    folders
        .into_iter()
        .map(|(path, used)| {
            let earlier = past.iter().filter(|past| past.folder == path).filter_map(|past| {
                let title = title(&find(past)?).unwrap_or_else(|| past.title.clone());
                // Only commands were typed, and Claude gave it no name: nothing happened there to go back to.
                (!title.is_empty()).then(|| Earlier {
                    id: past.id.clone(),
                    said: if past.said == title { String::new() } else { past.said.clone() },
                    title,
                    used: past.used,
                    elsewhere: running.iter().find(|live| live.session_id == past.id).map(|live| hosts.of(live.pid)),
                })
            });
            Folder {
                name: folder_name(settings, &path),
                used,
                open: false,
                git: git::has_commit(&path),
                earlier: earlier.collect(),
                path: path.to_string_lossy().into_owned(),
            }
        })
        .collect()
}

pub fn folder_name(settings: &Settings, path: &Path) -> String {
    if path == settings.person {
        return "Home".into();
    }
    path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_else(|| "/".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::Item;
    use serde_json::json;

    fn temp() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_broken_session_file_does_not_hide_the_others() {
        let config = temp();
        let dir = config.join("sessions");
        fs::create_dir_all(&dir).unwrap();
        let me = std::process::id();
        fs::write(dir.join("1.json"), r#"{"pid":1,"sess"#).unwrap();
        fs::write(dir.join("2.json"), json!({"pid": me, "sessionId": "b", "cwd": "/x"}).to_string()).unwrap();
        fs::write(dir.join("3.json"), r#"{"pid":99999999,"sessionId":"c","cwd":"/x"}"#).unwrap();
        fs::write(dir.join("2.abc.key"), "secret").unwrap();
        let found: Vec<String> = elsewhere(&config, &[]).into_iter().map(|live| live.session_id).collect();
        let none = elsewhere(&config, &[me]);
        fs::remove_dir_all(&config).unwrap();
        assert_eq!(found, ["b"]);
        assert_eq!(none, []);
    }

    #[test]
    fn a_session_file_with_an_old_tail_is_still_read() {
        let config = temp();
        fs::create_dir_all(config.join("sessions")).unwrap();
        fs::write(config.join("sessions/7.json"), r#"{"pid":7,"sessionId":"b","status":"busy"}"}"#).unwrap();
        let found = live(&config, 7);
        fs::remove_dir_all(&config).unwrap();
        assert_eq!(found.and_then(|live| live.status).as_deref(), Some("busy"));
    }

    #[test]
    fn trust_covers_what_is_inside_but_not_all_of_home() {
        let dir = temp();
        let mut settings = Settings::usual(None);
        settings.person = "/home/me".into();
        settings.trust = dir.join("claude.json");
        let yes = |settings: &Settings, path: &str| trusted(settings, &["/work/ours".into()], Path::new(path));
        assert!(!yes(&settings, "/home/me/a"), "without the file nothing is trusted");
        let projects = json!({"projects": {
            "/home/me": {"hasTrustDialogAccepted": true},
            "/home/me/a": {"hasTrustDialogAccepted": true},
            "/home/me/b": {"hasTrustDialogAccepted": false},
            "/work": {"hasTrustDialogAccepted": true}
        }});
        fs::write(&settings.trust, projects.to_string()).unwrap();
        for path in ["/home/me", "/home/me/a", "/home/me/a/deep/er", "/work", "/work/ours"] {
            assert!(yes(&settings, path), "{path}");
        }
        for path in ["/home/me/b", "/home/me/c", "/work/x", "/", "/home/me/ab"] {
            assert!(!yes(&settings, path), "{path}");
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn history_groups_prompts_and_titles_by_the_first_real_one() {
        let text = concat!(
            r#"{"display":"/clear","timestamp":10,"project":"/a","sessionId":"s1"}"#,
            "\n",
            r#"{"display":"fix the login\nplease","timestamp":20,"project":"/a","sessionId":"s1"}"#,
            "\n",
            "not json\n",
            r#"{"display":"later prompt","timestamp":50,"project":"/a","sessionId":"s1"}"#,
            "\n",
            r#"{"display":"/model","timestamp":60,"project":"/b","sessionId":"s3"}"#,
            "\n",
        );
        let history = History::parse(text);
        assert_eq!((history.folders[Path::new("/a")], history.folders[Path::new("/b")]), (50, 60));
        assert_eq!((history.past["s1"].title.as_str(), history.past["s1"].used), ("fix the login", 50));
        assert_eq!(history.past["s3"].title, "");
    }

    #[test]
    fn folders_come_with_conversations_that_can_be_opened() {
        let dir = temp();
        let mut settings = Settings::usual(None);
        settings.config = dir.join("claude");
        settings.skip = vec![dir.join("skipped")];
        let (one, skipped) = (dir.join("one"), dir.join("skipped"));
        fs::create_dir_all(&one).unwrap();
        fs::create_dir_all(&skipped).unwrap();
        let project = settings.config.join("projects").join(slug(&one));
        fs::create_dir_all(&project).unwrap();
        fs::write(project.join("s1.jsonl"), "{\"type\":\"ai-title\",\"aiTitle\":\"Round the times\"}\n").unwrap();
        fs::write(project.join("own.jsonl"), "\n").unwrap();
        let prompt = |folder: &Path, id: &str, at: u64| {
            json!({"display": "Hello", "timestamp": at, "project": folder, "sessionId": id}).to_string()
        };
        let lines = [
            prompt(&one, "s1", 5),
            prompt(&one, "gone", 6),
            prompt(&skipped, "s2", 9),
            prompt(&dir.join("no"), "s3", 9),
        ];
        fs::write(settings.config.join("history.jsonl"), lines.join("\n")).unwrap();
        let own = Past { id: "own".into(), folder: one.clone(), title: "Mine".into(), said: String::new(), used: 7 };
        let found = folders(&settings, vec![own], &[]);
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(found.len(), 1);
        assert_eq!((found[0].name.as_str(), found[0].used, found[0].git), ("one", 7, false));
        let titles: Vec<_> = found[0].earlier.iter().map(|past| past.title.as_str()).collect();
        assert_eq!(titles, ["Mine", "Round the times"]);
        let said: Vec<_> = found[0].earlier.iter().map(|past| past.said.as_str()).collect();
        assert_eq!(said, ["", "Hello"]);
    }

    /// A folder that is gone must not use up places, and a conversation of commands only counts once Claude gave it a name.
    #[test]
    fn only_what_can_be_shown_is_counted() {
        let dir = temp();
        let mut settings = Settings::usual(None);
        settings.config = dir.join("claude");
        settings.skip = Vec::new();
        let (one, gone) = (dir.join("one"), dir.join("gone"));
        fs::create_dir_all(&one).unwrap();
        let backup = settings.config.join("projects/backup");
        let project = settings.config.join("projects").join(slug(&one));
        fs::create_dir_all(&backup).unwrap();
        fs::create_dir_all(&project).unwrap();
        let mut lines = Vec::new();
        for at in 0..MOST_EARLIER {
            let id = format!("gone{at}");
            fs::write(backup.join(format!("{id}.jsonl")), "\n").unwrap();
            lines.push(json!({"display": "Hi", "timestamp": 1000 + at, "project": gone, "sessionId": id}).to_string());
        }
        for (id, display) in [("named", "/review 12"), ("bare", "/exit"), ("said", "Hello")] {
            lines.push(json!({"display": display, "timestamp": 5, "project": one, "sessionId": id}).to_string());
            fs::write(project.join(format!("{id}.jsonl")), "\n").unwrap();
        }
        let titled = |title: &str| json!({"type": "ai-title", "aiTitle": title}).to_string();
        fs::write(project.join("named.jsonl"), titled("Review the change")).unwrap();
        fs::write(backup.join("named.jsonl"), titled("An old copy")).unwrap();
        fs::write(settings.config.join("history.jsonl"), lines.join("\n")).unwrap();
        let found = folders(&settings, Vec::new(), &[]);
        fs::remove_dir_all(&dir).unwrap();
        let titles: Vec<_> = found[0].earlier.iter().map(|past| past.title.as_str()).collect();
        assert_eq!((found.len(), titles), (1, vec!["Review the change", "Hello"]));
    }

    /// Claude shortens very long folder names in a way of its own, and people have more than a handful of conversations.
    #[test]
    fn every_conversation_of_a_folder_is_listed_wherever_its_transcript_is() {
        let dir = temp();
        let mut settings = Settings::usual(None);
        settings.config = dir.join("claude");
        settings.skip = Vec::new();
        let one = dir.join("one");
        let shortened = settings.config.join("projects/shortened-1a2b");
        fs::create_dir_all(&one).unwrap();
        fs::create_dir_all(&shortened).unwrap();
        let ids: Vec<String> = (0..30).map(|at| format!("s{at}")).collect();
        let lines: Vec<String> = ids
            .iter()
            .enumerate()
            .map(|(at, id)| json!({"display": id, "timestamp": 100 - at, "project": one, "sessionId": id}).to_string())
            .collect();
        for id in &ids {
            fs::write(shortened.join(format!("{id}.jsonl")), "\n").unwrap();
        }
        fs::write(settings.config.join("history.jsonl"), lines.join("\n")).unwrap();
        let found = folders(&settings, Vec::new(), &[]);
        fs::remove_dir_all(&dir).unwrap();
        let listed: Vec<_> = found[0].earlier.iter().map(|past| past.id.clone()).collect();
        assert_eq!(listed, ids);
        assert!(found[0].earlier.iter().all(|past| past.said.is_empty()));
    }

    #[test]
    fn transcripts_are_found_by_claudes_naming_or_by_looking() {
        let config = temp();
        let folder = Path::new("/Users/me/Desktop/my.app_x");
        let named = config.join("projects/-Users-me-Desktop-my-app-x");
        let other = config.join("projects/shortened-1a2b");
        fs::create_dir_all(&named).unwrap();
        fs::create_dir_all(&other).unwrap();
        fs::write(named.join("a.jsonl"), "").unwrap();
        fs::write(other.join("b.jsonl"), "").unwrap();
        assert_eq!(transcript(&config, folder, "a"), Some(named.join("a.jsonl")));
        assert_eq!(transcript(&config, folder, "b"), Some(other.join("b.jsonl")));
        assert_eq!(transcript(&config, folder, "c"), None);
        fs::remove_dir_all(&config).unwrap();
    }

    #[test]
    fn a_long_transcript_is_read_from_its_end() {
        let dir = temp();
        let path = dir.join("long.jsonl");
        let person = |text: &str| json!({"type": "user", "message": {"content": text}}).to_string();
        let reply = |text: String| {
            json!({"type": "assistant", "message": {"id": "m", "content": [{"type": "text", "text": text}]}})
                .to_string()
        };
        let lines = [
            person("Old"),
            reply("x".repeat(3 << 20)),
            person("Middle"),
            reply("y".repeat(2 << 20)),
            person("New"),
            reply("Yes".into()),
        ];
        fs::write(&path, lines.join("\n")).unwrap();
        let mut chat = read(&path).unwrap();
        let (_, items) = chat.take_changed().unwrap();
        assert_eq!(items[0], Item::Note { text: "Earlier messages are not shown".into() });
        assert_eq!(items[1], Item::You { text: "Middle".into(), files: vec![] });
        assert_eq!((items.len(), chat.headline().as_str()), (5, "Yes"));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_newest_title_wins() {
        let dir = temp();
        let path = dir.join("t.jsonl");
        let ai = |title: &str| format!("{{\"type\":\"ai-title\",\"aiTitle\":\"{title}\"}}\n");
        fs::write(&path, format!("{{\"x\":\"{}\"}}\n{}{}", "x".repeat(300 * 1024), ai("Old"), ai("New"))).unwrap();
        assert_eq!(title(&path).as_deref(), Some("New"));
        fs::write(&path, format!("{{\"type\":\"custom-title\",\"customTitle\":\"Mine\"}}\n{}", ai("New"))).unwrap();
        assert_eq!(title(&path).as_deref(), Some("Mine"));
        fs::remove_dir_all(&dir).unwrap();
    }
}

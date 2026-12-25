//! A whole engine in folders of its own, with a pretend `claude`, and the window's side of the
//! conversation: what it would be showing now.

#![allow(dead_code)]

use bellboard_engine::protocol::*;
use bellboard_engine::{Engine, Settings};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command as Program;
use std::sync::mpsc::{Receiver, channel};
use std::time::{Duration, Instant};

pub struct World {
    pub root: PathBuf,
    pub settings: Settings,
    pub engine: Option<Engine>,
    heard: Option<Receiver<Event>>,
    pub hello: Option<Vec<Session>>,
    /// What hello said can be opened again.
    pub earlier: Vec<Session>,
    /// Another engine has this board.
    pub busy: bool,
    pub ui: Value,
    pub sessions: HashMap<String, Session>,
    /// Every state and line a session went through.
    pub history: HashMap<String, Vec<(State, String)>>,
    pub items: HashMap<String, Vec<Item>>,
    pub folders: Option<Vec<Folder>>,
    pub fresh: Vec<bool>,
    pub changes: Option<Vec<Change>>,
    pub screen: Option<Screen>,
    pub copied: Option<String>,
    pub troubles: Vec<String>,
    pub closed: Vec<String>,
    /// Messages that came back, with their session and their files.
    pub back: Vec<(String, String, Vec<String>)>,
}

impl World {
    pub fn new() -> Self {
        let root = std::env::temp_dir().canonicalize().unwrap().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
        for dir in ["bin", "zsh", "claude", "person"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        fs::write(root.join("bin/claude"), include_str!("../pretend/claude")).unwrap();
        fs::set_permissions(root.join("bin/claude"), fs::Permissions::from_mode(0o755)).unwrap();
        let text = |dir: &str| root.join(dir).to_string_lossy().into_owned();
        fs::write(root.join("zsh/.zshrc"), format!("export PATH='{}':/usr/bin:/bin\n", text("bin"))).unwrap();
        let settings = Settings {
            home: root.join("board"),
            person: root.join("person"),
            config: root.join("claude"),
            trust: root.join("claude.json"),
            shell: "/bin/zsh".into(),
            env: vec![
                ("ZDOTDIR".into(), text("zsh")),
                ("CLAUDE_CONFIG_DIR".into(), text("claude")),
                ("PRETEND".into(), root.to_string_lossy().into_owned()),
            ],
            args: Vec::new(),
            quiet: Duration::from_secs(60),
            skip: Vec::new(),
        };
        Self {
            root,
            settings,
            engine: None,
            heard: None,
            hello: None,
            earlier: Vec::new(),
            busy: false,
            ui: Value::Null,
            sessions: HashMap::new(),
            history: HashMap::new(),
            items: HashMap::new(),
            folders: None,
            fresh: Vec::new(),
            changes: None,
            screen: None,
            copied: None,
            troubles: Vec::new(),
            closed: Vec::new(),
            back: Vec::new(),
        }
    }

    /// With the engine running, and one folder that is trusted.
    pub fn ready(folder: &str) -> (Self, PathBuf) {
        let mut world = Self::new();
        let folder = world.folder(folder, true);
        world.start();
        (world, folder)
    }

    pub fn folder(&self, name: &str, trusted: bool) -> PathBuf {
        let folder = self.settings.person.join(name);
        fs::create_dir_all(&folder).unwrap();
        if trusted {
            let text = fs::read_to_string(&self.settings.trust).unwrap_or("{}".into());
            let mut all: Value = serde_json::from_str(&text).unwrap();
            all["projects"][folder.to_string_lossy().as_ref()]["hasTrustDialogAccepted"] = json!(true);
            fs::write(&self.settings.trust, all.to_string()).unwrap();
        }
        folder
    }

    /// What Claude does the next times it is started in this folder.
    pub fn play(&self, folder: &Path, scripts: &[&str]) {
        fs::create_dir_all(folder.join(".play")).unwrap();
        for (n, script) in scripts.iter().enumerate() {
            fs::write(folder.join(".play").join((n + 1).to_string()), script).unwrap();
        }
    }

    pub fn start(&mut self) {
        let (sender, heard) = channel();
        // The world may be gone by the time the last events come.
        let engine = Engine::start(self.settings.clone(), move |event| drop(sender.send(event))).unwrap();
        (self.engine, self.heard) = (Some(engine), Some(heard));
        (self.hello, self.items, self.sessions) = (None, HashMap::new(), HashMap::new());
        self.until("hello", |world| world.hello.is_some() || world.busy);
    }

    pub fn send(&self, command: Command) {
        self.engine.as_ref().unwrap().send(command);
    }

    pub fn open(&self, folder: &Path, say: Option<&str>) -> String {
        let id = uuid::Uuid::new_v4().to_string();
        let folder = folder.to_string_lossy().into_owned();
        self.send(Command::Open {
            id: id.clone(),
            folder,
            resume: false,
            copy: false,
            say: say.map(String::from),
            mode: None,
        });
        id
    }

    pub fn say(&self, id: &str, text: &str) {
        self.send(Command::Say { id: id.into(), text: text.into(), files: vec![] });
    }

    pub fn answer(&self, id: &str, reply: Reply) {
        let ask = match self.sessions[id].ask.clone().expect("a question") {
            Ask::Permission { id, .. } | Ask::Plan { id, .. } | Ask::Questions { id, .. } | Ask::Trust { id, .. } => id,
        };
        self.send(Command::Answer { id: id.into(), ask, reply });
    }

    fn take(&mut self, event: Event) {
        // Everything sent has to survive the trip to the window.
        let there: Event = serde_json::from_str(&serde_json::to_string(&event).unwrap()).unwrap();
        assert_eq!(there, event);
        assert!(!self.busy, "nothing comes after busy");
        match event {
            Event::Hello { sessions, closed, ui } => {
                assert!(self.hello.is_none(), "hello comes once");
                for session in &sessions {
                    self.sessions.insert(session.id.clone(), session.clone());
                }
                (self.hello, self.earlier, self.ui) = (Some(sessions), closed, ui);
            }
            Event::Busy => {
                assert!(self.hello.is_none(), "busy comes alone");
                self.busy = true;
            }
            _ if self.hello.is_none() => panic!("hello comes first"),
            Event::Session { session } => {
                let history = self.history.entry(session.id.clone()).or_default();
                let now = (session.state, session.line.clone());
                if history.last() != Some(&now) {
                    history.push(now);
                }
                self.sessions.insert(session.id.clone(), session);
            }
            Event::Closed { id } => {
                self.sessions.remove(&id);
                self.closed.push(id);
            }
            Event::Back { id, text, files } => {
                assert!(self.sessions.contains_key(&id), "a message comes back to a session that is there");
                self.back.push((id, text, files));
            }
            Event::Items { id, from, items } => {
                assert!(self.sessions.contains_key(&id), "a session is introduced before it speaks");
                let all = self.items.entry(id).or_default();
                assert!(from <= all.len(), "items leave no gap");
                all.truncate(from);
                all.extend(items);
            }
            Event::Folders { folders, fresh } => {
                self.folders = Some(folders);
                self.fresh.push(fresh);
            }
            Event::Changes { files, .. } => self.changes = Some(files),
            Event::Screen { id, screen } => {
                assert!(self.sessions[&id].terminal, "a screen comes only after the session says so");
                self.screen = Some(screen);
            }
            Event::Copied { text } => self.copied = Some(text),
            Event::Trouble { words, .. } => self.troubles.push(words),
        }
    }

    pub fn until(&mut self, what: &str, done: impl Fn(&Self) -> bool) {
        let start = Instant::now();
        while !done(self) {
            let next = self.heard.as_ref().unwrap().recv_timeout(Duration::from_millis(50));
            if let Ok(event) = next {
                self.take(event);
            }
            if start.elapsed() > Duration::from_secs(30) {
                panic!(
                    "never saw {what}\nsessions {:#?}\nitems {:#?}\nhistory {:#?}\ntroubles {:?}\ntold {:#?}",
                    self.sessions,
                    self.items,
                    self.history,
                    self.troubles,
                    self.told()
                );
            }
        }
    }

    pub fn until_state(&mut self, id: &str, state: State) {
        self.until(&format!("{state:?}"), |world| world.sessions.get(id).is_some_and(|session| session.state == state));
    }

    /// Lets time pass and takes in what happens.
    pub fn wait(&mut self, time: Duration) {
        let end = Instant::now() + time;
        while let Some(left) = end.checked_duration_since(Instant::now()) {
            if let Ok(event) = self.heard.as_ref().unwrap().recv_timeout(left) {
                self.take(event);
            }
        }
    }

    pub fn stop(&mut self) {
        self.engine = None;
        while let Ok(event) = self.heard.as_ref().unwrap().recv_timeout(Duration::from_millis(10)) {
            self.take(event);
        }
    }

    pub fn session(&self, id: &str) -> &Session {
        &self.sessions[id]
    }

    pub fn items(&self, id: &str) -> &[Item] {
        self.items.get(id).map(Vec::as_slice).unwrap_or_default()
    }

    /// What the pretend Claude wrote down.
    pub fn told(&self) -> Vec<Value> {
        let text = fs::read_to_string(self.root.join("told")).unwrap_or_default();
        text.lines().map(|line| serde_json::from_str(line).unwrap()).collect()
    }

    /// What the person said, as Claude got it.
    pub fn words(&self) -> Vec<String> {
        let text = |told: &Value| told["heard"]["message"]["content"][0]["text"].as_str().map(String::from);
        self.told().iter().filter_map(text).collect()
    }

    pub fn answers(&self) -> Vec<Value> {
        let answers = self.told().into_iter().filter(|told| told["heard"]["type"] == "control_response");
        answers.map(|told| told["heard"]["response"]["response"].clone()).collect()
    }

    /// What came back to the message box, without its files.
    pub fn came_back(&self) -> Vec<&str> {
        self.back.iter().map(|(_, text, _)| text.as_str()).collect()
    }

    /// Where Claude Code keeps this conversation.
    pub fn transcript(&self, folder: &Path, id: &str) -> PathBuf {
        let path = folder.to_string_lossy();
        let slug: String = path.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
        self.settings.config.join("projects").join(slug).join(format!("{id}.jsonl"))
    }

    /// How it was started each time: `--resume` or `--session-id`.
    pub fn starts(&self) -> Vec<String> {
        let flag = |told: &Value| {
            let args = told["start"].as_array()?;
            Some(args[args.len() - 2].as_str()?.to_string())
        };
        self.told().iter().filter_map(flag).collect()
    }

    /// Processes of this world that are still there, seen by the system.
    pub fn left(&self) -> Vec<String> {
        let output = Program::new("/bin/ps").args(["-axo", "pid=,command="]).output().unwrap();
        let root = self.root.to_string_lossy().into_owned();
        let all = String::from_utf8_lossy(&output.stdout).into_owned();
        all.lines().filter(|line| line.contains(&root)).map(String::from).collect()
    }
}

impl Drop for World {
    fn drop(&mut self) {
        self.engine = None;
        let left = self.left();
        let wrong: Vec<Value> = self.told().into_iter().filter(|told| told.get("wrong").is_some()).collect();
        if let Err(err) = fs::remove_dir_all(&self.root) {
            eprintln!("the test's folder stays: {err}");
        }
        if !std::thread::panicking() {
            assert!(left.is_empty(), "left behind: {left:?}");
            assert!(wrong.is_empty(), "Claude was told something wrong: {wrong:#?}");
        }
    }
}

pub fn you(text: &str) -> Item {
    Item::You { text: text.into(), files: vec![] }
}

pub fn said(text: &str) -> Item {
    Item::Say { text: text.into(), live: false }
}

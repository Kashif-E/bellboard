//! Talking to one Claude: its process, what is written to it and what it answers, line by line.

use crate::ask;
use crate::protocol::Mode;
use crate::shell::{self, Heard, Launch, Tell};
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::process::CommandExt;
use std::process::Stdio;
use std::sync::mpsc::{Sender, channel};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::Duration;

/// What turns `claude` into something to talk to.
const ARGS: [&str; 10] = [
    "-p",
    "--input-format",
    "stream-json",
    "--output-format",
    "stream-json",
    "--verbose",
    "--include-partial-messages",
    "--replay-user-messages",
    "--permission-prompt-tool",
    "stdio",
];

/// What Claude Code calls them.
const MODES: [(Mode, &str); 6] = [
    (Mode::Ask, "default"),
    (Mode::Edits, "acceptEdits"),
    (Mode::Plan, "plan"),
    (Mode::Auto, "auto"),
    (Mode::Never, "dontAsk"),
    (Mode::Unchecked, "bypassPermissions"),
];
/// Tells the answers about modes from the others.
const MODE: &str = "mode-";
const JOB: &str = "job-";

pub fn name(mode: Mode) -> &'static str {
    MODES.iter().find(|(known, _)| *known == mode).map_or("default", |(_, name)| name)
}

/// None for one this app does not know yet.
pub fn mode(name: &Value) -> Option<Mode> {
    MODES.iter().find(|(_, known)| name == known).map(|(mode, _)| *mode)
}

pub struct Talk {
    pub pid: u32,
    /// Letting go of it closes Claude's input, which is how it is asked to end.
    input: Option<Sender<Value>>,
}

fn background(name: &str, work: impl FnOnce() + Send + 'static) -> std::io::Result<()> {
    thread::Builder::new().name(name.into()).spawn(work).map(drop)
}

impl Talk {
    pub fn start(mut launch: Launch, tell: Tell) -> std::io::Result<Self> {
        launch.args.splice(0..0, ARGS.map(String::from));
        let mut command = launch.in_the_dark();
        command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        // A session of its own: a shell that is started from a terminal would otherwise wait for that
        // terminal, and everything Claude starts can be found again.
        unsafe {
            command.pre_exec(|| if libc::setsid() == -1 { Err(std::io::Error::last_os_error()) } else { Ok(()) })
        };
        let mut child = command.spawn()?;
        let pid = child.id();
        let (Some(mut stdin), Some(stdout), Some(stderr)) =
            (child.stdin.take(), child.stdout.take(), child.stderr.take())
        else {
            return Err(std::io::Error::other("the process came without its pipes"));
        };

        // A process that does not read must not hold up the board, so writing has a thread of its own.
        let (input, to_write) = channel::<Value>();
        background("talk's input", move || {
            for line in to_write {
                if let Err(err) = writeln!(stdin, "{line}") {
                    // What was in it is sent again after a restart.
                    eprintln!("bellboard: writing to a session failed: {err}");
                    return;
                }
            }
        })?;

        let first = uuid::Uuid::new_v4().to_string();
        let (done, read) = channel::<()>();
        {
            let (tell, first) = (tell.clone(), first.clone());
            background("talk's output", move || {
                listen(BufReader::new(stdout), &first, &tell);
                // Nobody waits for this any more when the process ended first.
                let _ = done.send(());
            })?;
        }
        let last_words = Arc::new(Mutex::new(Vec::new()));
        {
            let last_words = last_words.clone();
            background("talk's errors", move || keep_end(stderr, &last_words))?;
        }
        background("talk's end", move || {
            let code = match child.wait() {
                Ok(status) => status.code(),
                Err(err) => {
                    eprintln!("bellboard: waiting for a session failed: {err}");
                    None
                }
            };
            shell::end_group(pid);
            // Something Claude started may still hold its output open, so this does not wait for ever.
            let _ = read.recv_timeout(Duration::from_secs(1));
            let words = last_words.lock().unwrap_or_else(PoisonError::into_inner);
            tell(Heard::Ended { code, words: String::from_utf8_lossy(&words).into_owned() });
        })?;

        let talk = Self { pid, input: Some(input) };
        talk.write(json!({
            "type": "control_request",
            "request_id": first,
            "request": {"subtype": "initialize", "hooks": null}
        }));
        Ok(talk)
    }

    fn write(&self, line: Value) {
        if self.input.as_ref().is_none_or(|input| input.send(line).is_err()) {
            eprintln!("bellboard: a session that has ended was written to");
        }
    }

    pub fn say(&self, text: &str) {
        self.write(json!({
            "type": "user",
            "message": {"role": "user", "content": [{"type": "text", "text": text}]},
            "parent_tool_use_id": null,
            "session_id": ""
        }));
    }

    pub fn answer(&self, request: &str, response: Value) {
        self.write(json!({
            "type": "control_response",
            "response": {"subtype": "success", "request_id": request, "response": response}
        }));
    }

    /// For a request this app does not know, so that Claude does not wait for an answer.
    pub fn cannot(&self, request: &str) {
        self.write(json!({
            "type": "control_response",
            "response": {"subtype": "error", "request_id": request, "error": "Bellboard cannot do this"}
        }));
    }

    pub fn interrupt(&self) {
        self.write(json!({
            "type": "control_request",
            "request_id": uuid::Uuid::new_v4().to_string(),
            "request": {"subtype": "interrupt"}
        }));
    }

    /// Ends one agent, workflow or command, and lets the rest go on.
    pub fn stop(&self, job: &str) {
        self.write(json!({
            "type": "control_request",
            "request_id": format!("{JOB}{}", uuid::Uuid::new_v4()),
            "request": {"subtype": "stop_task", "task_id": job}
        }));
    }

    pub fn change(&self, mode: Mode) {
        self.write(json!({
            "type": "control_request",
            "request_id": format!("{MODE}{}", uuid::Uuid::new_v4()),
            "request": {"subtype": "set_permission_mode", "mode": name(mode)}
        }));
    }

    /// Claude ends when there is nothing more to read.
    pub fn close(&mut self) {
        self.input = None;
    }
}

fn listen(mut output: impl BufRead, first: &str, tell: &Tell) {
    let mut bytes = Vec::new();
    loop {
        bytes.clear();
        match output.read_until(b'\n', &mut bytes) {
            Ok(0) => return,
            Ok(_) => {}
            Err(err) => return eprintln!("bellboard: reading from a session failed: {err}"),
        }
        // Whatever else a start-up file or a tool may have printed is not for us.
        let Ok(line) = serde_json::from_slice::<Value>(&bytes) else { continue };
        let id = line["request_id"].as_str().unwrap_or_default();
        match line["type"].as_str().unwrap_or_default() {
            "control_request" if line["request"]["subtype"] == "can_use_tool" => {
                tell(Heard::Asked(Box::new(ask::read(id, &line["request"]))));
            }
            "control_request" => tell(Heard::Strange(id.into())),
            "control_cancel_request" => tell(Heard::Withdrawn(id.into())),
            "control_response" => {
                let (answer, body) = (&line["response"], &line["response"]["response"]);
                let to = answer["request_id"].as_str().unwrap_or_default();
                let why = || answer["error"].as_str().unwrap_or_default().to_string();
                if to == first {
                    tell(Heard::Ready(mode(&body["current_permission_mode"])));
                } else if to.starts_with(MODE) {
                    tell(Heard::Mode(if answer["subtype"] == "error" { Err(why()) } else { Ok(mode(&body["mode"])) }));
                } else if to.starts_with(JOB) && answer["subtype"] == "error" {
                    tell(Heard::NotStopped(why()));
                }
            }
            "stream_event" if !shown(&line["event"]) => {}
            "" => {}
            _ => tell(Heard::Line(line)),
        }
    }
}

/// Most of what streams by is the inside of tool calls and of thinking.
fn shown(event: &Value) -> bool {
    match event["type"].as_str() {
        Some("content_block_delta") => event["delta"]["type"] == "text_delta",
        Some("message_start" | "content_block_start") => true,
        _ => false,
    }
}

/// Reads a stream to its end, so that the process never waits for us, and keeps the last of it.
fn keep_end(mut errors: impl Read, last: &Mutex<Vec<u8>>) {
    const KEPT: usize = 4096;
    let mut piece = [0; 4096];
    while let Ok(n @ 1..) = errors.read(&mut piece) {
        let mut last = last.lock().unwrap_or_else(PoisonError::into_inner);
        last.extend_from_slice(&piece[..n]);
        let extra = last.len().saturating_sub(KEPT);
        last.drain(..extra);
    }
}

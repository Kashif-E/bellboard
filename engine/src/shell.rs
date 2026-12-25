//! Starting Claude the way the person would, and making sure that nothing of it is left behind.

use crate::protocol::{Ask, Mode};
use serde_json::Value;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

/// What a session's process tells the board, from threads of its own.
pub enum Heard {
    /// It is ready to be spoken to, and starts in this mode.
    Ready(Option<Mode>),
    /// It is in the mode that was asked for, or says why not.
    Mode(Result<Option<Mode>, String>),
    /// It could not stop one of the things it started, and says why.
    NotStopped(String),
    Line(Value),
    Asked(Box<Request>),
    /// Claude does not need the answer to this request any more.
    Withdrawn(String),
    /// A request this app does not know.
    Strange(String),
    Screen(alacritty_terminal::event::Event),
    /// The last thing heard, once the process is gone.
    Ended {
        code: Option<i32>,
        words: String,
    },
}

/// Something Claude may not do without the person, or wants to know.
#[derive(Debug, Clone)]
pub struct Request {
    pub id: String,
    /// The tool call it is about.
    pub call: String,
    pub ask: Ask,
    pub input: Value,
    /// What to send along for "always".
    pub always: Vec<Value>,
}

pub type Tell = Arc<dyn Fn(Heard) + Send + Sync>;

pub struct Launch {
    /// The person's login shell. Apps opened from the Dock get almost no PATH, so Claude is started
    /// through it and then takes its place: the process id is Claude's.
    pub shell: PathBuf,
    pub folder: PathBuf,
    /// Set for the session on top of what this app was given.
    pub env: Vec<(String, String)>,
    pub args: Vec<String>,
}

impl Launch {
    fn shell_args(&self, script: &str) -> Vec<String> {
        let start = ["-l", "-i", "-c", script, "claude"].map(String::from);
        start.into_iter().chain(self.args.iter().cloned()).collect()
    }

    /// Whatever the person's own start-up files read or print goes nowhere: Claude's input and output
    /// wait on numbers 3 and 4 until Claude takes the shell's place.
    pub fn in_the_dark(&self) -> std::process::Command {
        let mut command = std::process::Command::new("/bin/sh");
        command
            .args(["-c", "exec \"$0\" \"$@\" 3<&0 4>&1 </dev/null >/dev/null"])
            .arg(&self.shell)
            .args(self.shell_args("exec claude \"$@\" <&3 >&4 3<&- 4>&-"))
            .current_dir(&self.folder);
        for name in not_for_sessions() {
            command.env_remove(name);
        }
        command.env("TERM_PROGRAM", "Bellboard").envs(self.env.iter().map(|(name, value)| (name, value)));
        command
    }

    pub fn on_a_screen(&self) -> (String, Vec<String>) {
        let mut args: Vec<String> = not_for_sessions().into_iter().flat_map(|name| ["-u".into(), name]).collect();
        args.push(self.shell.to_string_lossy().into_owned());
        args.extend(self.shell_args("exec claude \"$@\""));
        ("/usr/bin/env".into(), args)
    }
}

/// Started from inside a Claude Code session, the app would pass that session's identity on.
fn not_for_sessions() -> Vec<String> {
    let names = std::env::vars_os().filter_map(|(name, _)| name.into_string().ok());
    names.filter(|name| is_a_sessions_own(name)).collect()
}

fn is_a_sessions_own(name: &str) -> bool {
    name != "CLAUDE_CONFIG_DIR" && (name.starts_with("CLAUDE") || name == "AI_AGENT")
}

/// Hangs up on a session and everything in its group, the way closing a window does.
pub fn hang_up(pid: u32) {
    signal(pid, libc::SIGHUP);
}

/// For one that does not listen.
pub fn kill(pid: u32) {
    signal(pid, libc::SIGKILL);
}

fn signal(pid: u32, signal: i32) -> bool {
    pid > 1 && unsafe { libc::killpg(pid as i32, signal) == 0 }
}

/// Claude is gone. What it left running in its own group, such as a server for its tools, goes too.
pub fn end_group(pid: u32) {
    if !signal(pid, libc::SIGHUP) {
        return;
    }
    for _ in 0..10 {
        std::thread::sleep(Duration::from_millis(30));
        if !signal(pid, 0) {
            return;
        }
    }
    kill(pid);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_session_does_not_inherit_another_ones_identity() {
        let own = |name: &&str| is_a_sessions_own(name);
        let names =
            ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "AI_AGENT", "CLAUDE_CONFIG_DIR", "PATH", "ANTHROPIC_API_KEY"];
        let taken: Vec<&str> = names.into_iter().filter(own).collect();
        assert_eq!(taken, ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "AI_AGENT"]);
    }
}

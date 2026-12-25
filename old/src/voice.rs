//! Speech to text, by way of the small helper in `ear/`: Apple's on-device model has no way in from
//! Rust. Sound stays on the Mac.

use futures::channel::mpsc::{UnboundedReceiver, unbounded};
use serde::Deserialize;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};

#[derive(Debug, PartialEq)]
pub enum Heard {
    Listening,
    /// Apple's model is fetched once, the first time a language is used.
    Downloading(f32),
    Level(f32),
    Words { settled: String, guess: String },
    Done(String),
    Failed(String),
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct Line {
    state: Option<String>,
    progress: f32,
    level: Option<f32>,
    settled: Option<String>,
    guess: String,
    done: Option<String>,
    error: Option<String>,
}

fn parse(line: &str) -> Option<Heard> {
    let line: Line = serde_json::from_str(line)
        .map_err(|err| eprintln!("bellboard: the speech helper said something unreadable: {err}"))
        .ok()?;
    if let Some(error) = line.error {
        return Some(Heard::Failed(error));
    }
    if let Some(done) = line.done {
        return Some(Heard::Done(done));
    }
    if let Some(settled) = line.settled {
        return Some(Heard::Words { settled, guess: line.guess });
    }
    if let Some(level) = line.level {
        return Some(Heard::Level(level));
    }
    match line.state?.as_str() {
        "listening" => Some(Heard::Listening),
        "downloading" => Some(Heard::Downloading(line.progress)),
        _ => None,
    }
}

/// The open microphone. Dropping it closes the microphone at once.
pub struct Ear {
    child: Child,
    orders: ChildStdin,
}

impl Ear {
    /// `names` are words likely to be said that a general model would not expect.
    pub fn open(names: &[String]) -> std::io::Result<(Self, UnboundedReceiver<Heard>)> {
        let mut command = Command::new(helper()?);
        #[cfg(debug_assertions)]
        if let Some(sound) = std::env::var_os("BELLBOARD_EAR_FILE") {
            command.arg("--file").arg(sound);
        }
        let mut child = command.args(names).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn()?;
        let (Some(orders), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
            return Err(std::io::Error::other("the speech helper has no pipes"));
        };
        let (heard, incoming) = unbounded();
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines() {
                let line = match line {
                    Ok(line) => line,
                    Err(err) => {
                        eprintln!("bellboard: reading the speech helper failed: {err}");
                        break;
                    }
                };
                if let Some(news) = parse(&line)
                    && heard.unbounded_send(news).is_err()
                {
                    break;
                }
            }
        });
        Ok((Self { child, orders }, incoming))
    }

    /// An ear that hears nothing, for drawing the board in tests.
    #[cfg(test)]
    pub fn pretend() -> std::io::Result<Self> {
        let mut child = Command::new("/bin/cat").stdin(Stdio::piped()).stdout(Stdio::null()).spawn()?;
        let orders = child.stdin.take().ok_or(std::io::ErrorKind::BrokenPipe)?;
        Ok(Self { child, orders })
    }

    /// Closes the microphone and asks for the last words.
    pub fn finish(&mut self) {
        if let Err(err) = self.orders.write_all(b"stop\n") {
            eprintln!("bellboard: closing the microphone failed: {err}");
        }
    }
}

impl Drop for Ear {
    fn drop(&mut self) {
        // An error here means it has already gone.
        self.child.kill().ok();
        if let Err(err) = self.child.wait() {
            eprintln!("bellboard: waiting for the speech helper failed: {err}");
        }
    }
}

fn helper() -> std::io::Result<PathBuf> {
    let beside = std::env::current_exe()?.with_file_name("bellboard-ear");
    if beside.is_file() || !cfg!(debug_assertions) {
        return Ok(beside);
    }
    Ok(concat!(env!("CARGO_MANIFEST_DIR"), "/target/ear/bellboard-ear").into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn understands_the_helper() {
        assert_eq!(parse(r#"{"state":"listening"}"#), Some(Heard::Listening));
        assert_eq!(parse(r#"{"state":"downloading","progress":0.5}"#), Some(Heard::Downloading(0.5)));
        assert_eq!(parse(r#"{"level":0.25}"#), Some(Heard::Level(0.25)));
        let words = Heard::Words { settled: "Hello.".into(), guess: " how".into() };
        assert_eq!(parse(r#"{"guess":" how","settled":"Hello."}"#), Some(words));
        assert_eq!(parse(r#"{"done":""}"#), Some(Heard::Done(String::new())));
        assert_eq!(parse(r#"{"error":"microphone"}"#), Some(Heard::Failed("microphone".into())));
        assert_eq!(parse("not json"), None);
    }
}

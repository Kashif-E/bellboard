//! The engine by hand: commands as JSON lines on standard input, events as JSON lines on standard output.
//!
//!     BELLBOARD_HOME=/tmp/board BELLBOARD_CLAUDE_ARGS="--model haiku" cargo run --example drive
//!     {"do":"open","id":"<a new uuid>","folder":"/tmp/somewhere","resume":false,"copy":false,"say":"Hello"}
//!
//! It ends every session and itself when the input ends.

use bellboard_engine::{Engine, Settings};
use std::io::{BufRead, Write};
use std::path::PathBuf;

fn main() -> std::io::Result<()> {
    // Without this it would use the board of the app itself.
    let Some(home) = std::env::var_os("BELLBOARD_HOME").map(PathBuf::from) else {
        return Err(std::io::Error::other("set BELLBOARD_HOME to a folder for this board"));
    };
    let mut settings = Settings::usual(Some(home));
    let args = std::env::var("BELLBOARD_CLAUDE_ARGS").unwrap_or_default();
    settings.args = args.split_whitespace().map(String::from).collect();

    let engine = Engine::start(settings, |event| match serde_json::to_string(&event) {
        Ok(line) => {
            let mut out = std::io::stdout().lock();
            if let Err(err) = writeln!(out, "{line}").and_then(|()| out.flush()) {
                eprintln!("writing an event failed: {err}");
            }
        }
        Err(err) => eprintln!("an event could not be written down: {err}"),
    })?;
    for line in std::io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        match serde_json::from_str(&line) {
            Ok(command) => engine.send(command),
            Err(err) => eprintln!("that is not a command: {err}"),
        }
    }
    Ok(())
}

//! The few things only macOS itself can do.

use std::process::Command;

/// Without this, holding a letter opens the accent popup instead of repeating.
pub fn repeat_held_keys() {
    use objc2_foundation::{NSUserDefaults, ns_string};
    NSUserDefaults::standardUserDefaults()
        .setBool_forKey(false, ns_string!("ApplePressAndHoldEnabled"));
}

pub fn dock_badge(count: usize) {
    use objc2::MainThreadMarker;
    use objc2_app_kit::NSApplication;
    use objc2_foundation::NSString;
    let Some(main) = MainThreadMarker::new() else { return };
    let label = (count > 0).then(|| NSString::from_str(&count.to_string()));
    NSApplication::sharedApplication(main).dockTile().setBadgeLabel(label.as_deref());
}

pub fn ring() {
    std::thread::spawn(|| {
        let played =
            Command::new("/usr/bin/afplay").args(["-v", "0.35", "/System/Library/Sounds/Glass.aiff"]).status();
        if let Err(err) = played {
            eprintln!("bellboard: playing the bell failed: {err}");
        }
    });
}

#[derive(Debug, Clone, PartialEq)]
pub struct Host {
    /// The app whose window the session is in, when one could be found.
    pub app: Option<String>,
    pub tty: String,
}

fn ps(field: &str, pid: u32) -> Option<String> {
    let output = Command::new("/bin/ps").args(["-o", field, "-p", &pid.to_string()]).output().ok()?;
    let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
    (!text.is_empty()).then_some(text)
}

/// Walks up from the session to the app that owns its window.
pub fn host_of(pid: u32) -> Host {
    let tty = ps("tty=", pid).unwrap_or_default();
    let mut at = pid;
    let mut app = None;
    for _ in 0..12 {
        let Some(parent) = ps("ppid=", at).and_then(|text| text.parse::<u32>().ok()) else { break };
        if parent <= 1 {
            break;
        }
        if let Some(name) = ps("comm=", parent).as_deref().and_then(app_name) {
            app = Some(name);
            break;
        }
        at = parent;
    }
    Host { app, tty }
}

fn app_name(command: &str) -> Option<String> {
    let bundle = command.split(".app/").next().filter(|_| command.contains(".app/"))?;
    bundle.rsplit('/').next().map(String::from)
}

/// Brings the exact Terminal or iTerm tab forward; for other apps, the app.
pub fn show(host: &Host) -> Result<(), String> {
    let Some(app) = &host.app else { return Err("Its window could not be found.".into()) };
    // The tty goes into a script, so only the shape ps prints is allowed through.
    if !host.tty.chars().all(|c| c.is_ascii_alphanumeric()) || app.contains(['"', '\\']) {
        return Err("Its window could not be found.".into());
    }
    let device = format!("/dev/{}", host.tty);
    let script = match app.as_str() {
        "Terminal" => format!(
            "tell application \"Terminal\"\nrepeat with w in windows\nrepeat with t in tabs of w\nif tty of t is \"{device}\" then\nset selected of t to true\nset index of w to 1\nend if\nend repeat\nend repeat\nactivate\nend tell"
        ),
        "iTerm" | "iTerm2" => format!(
            "tell application \"iTerm2\"\nrepeat with w in windows\nrepeat with t in tabs of w\nrepeat with s in sessions of t\nif tty of s is \"{device}\" then\nselect w\nselect t\nselect s\nend if\nend repeat\nend repeat\nend repeat\nactivate\nend tell"
        ),
        other => format!("tell application \"{other}\" to activate"),
    };
    let output = Command::new("/usr/bin/osascript")
        .args(["-e", &script])
        .output()
        .map_err(|err| format!("Showing it failed: {err}"))?;
    if output.status.success() {
        return Ok(());
    }
    eprintln!("bellboard: showing a window failed: {}", String::from_utf8_lossy(&output.stderr).trim());
    Err(format!(
        "macOS did not allow that. Turn on {app} for Bellboard in System Settings, under Privacy & Security, Automation."
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_names_come_from_the_bundle() {
        let path = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal";
        assert_eq!(app_name(path).as_deref(), Some("Terminal"));
        assert_eq!(app_name("/Applications/Visual Studio Code.app/Contents/MacOS/Electron").as_deref(), Some("Visual Studio Code"));
        assert_eq!(app_name("-zsh"), None);
    }

    #[test]
    fn a_strange_tty_never_reaches_the_script() {
        let host = Host { app: Some("Terminal".into()), tty: "x\" then do shell script \"".into() };
        assert!(show(&host).is_err());
    }
}

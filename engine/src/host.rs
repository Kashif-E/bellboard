//! Which app a session runs in, found by walking up from its process.

use std::collections::HashMap;
use std::process::Command;

/// Every process with its parent and its program, as they were a moment ago.
#[derive(Default)]
pub struct Hosts(HashMap<u32, (u32, String)>);

impl Hosts {
    pub fn now() -> Self {
        match Command::new("/bin/ps").args(["-axo", "pid=,ppid=,comm="]).output() {
            Ok(output) => Self::parse(&String::from_utf8_lossy(&output.stdout)),
            Err(err) => {
                eprintln!("bellboard: listing processes failed: {err}");
                Self::default()
            }
        }
    }

    fn parse(text: &str) -> Self {
        let row = |line: &str| {
            let (pid, rest) = line.trim_start().split_once(' ')?;
            let (parent, command) = rest.trim_start().split_once(' ')?;
            Some((pid.parse().ok()?, (parent.parse().ok()?, command.trim().to_string())))
        };
        Self(text.lines().filter_map(row).collect())
    }

    /// "Terminal", or "another app" when no window can be found for it.
    pub fn of(&self, pid: u32) -> String {
        let mut at = pid;
        for _ in 0..20 {
            let Some((parent, command)) = self.0.get(&at) else { break };
            if at != pid
                && let Some(name) = app_name(command)
            {
                return name;
            }
            at = *parent;
        }
        "another app".into()
    }
}

fn app_name(command: &str) -> Option<String> {
    let (bundle, _) = command.split_once(".app/")?;
    bundle.rsplit('/').next().map(String::from)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_names_come_from_the_bundle() {
        let table = "\
    1     0 /sbin/launchd
  500     1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
  501   500 login
  502   501 -zsh
  503   502 claude
  600     1 /Applications/Visual Studio Code.app/Contents/MacOS/Electron
  601   600 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper
  602   601 claude
  700     1 claude";
        let hosts = Hosts::parse(table);
        assert_eq!(hosts.of(503), "Terminal");
        assert_eq!(hosts.of(602), "Visual Studio Code");
        assert_eq!(hosts.of(700), "another app");
        assert_eq!(hosts.of(9), "another app");
    }

    #[test]
    fn this_process_is_in_the_list() {
        assert!(Hosts::now().0.contains_key(&std::process::id()));
    }
}

//! The little that is needed of git. Looking only reads files, so it is safe in a folder that has not
//! been trusted yet; making a copy runs git.

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

/// The repository's own folder, for a folder anywhere inside it.
fn git_dir(folder: &Path) -> Option<PathBuf> {
    let dot = folder.ancestors().map(|dir| dir.join(".git")).find(|dot| dot.exists())?;
    if dot.is_dir() {
        return Some(dot);
    }
    // A worktree has a file here that says where its folder is.
    let text = fs::read_to_string(&dot).ok()?;
    let to = Path::new(text.trim().strip_prefix("gitdir:")?.trim());
    Some(dot.parent()?.join(to))
}

fn head(git: &Path) -> Option<String> {
    let text = fs::read_to_string(git.join("HEAD")).ok()?;
    Some(text.trim().strip_prefix("ref: ")?.to_string())
}

pub fn branch(folder: &Path) -> Option<String> {
    head(&git_dir(folder)?)?.strip_prefix("refs/heads/").map(String::from)
}

/// A copy can only be made of a repository that has a commit.
pub fn has_commit(folder: &Path) -> bool {
    let Some(git) = git_dir(folder) else { return false };
    // Without a branch the head is a commit itself.
    let Some(branch) = head(&git) else { return git.join("HEAD").is_file() };
    let shared = fs::read_to_string(git.join("commondir")).map_or(git.clone(), |common| git.join(common.trim()));
    let packed = || fs::read_to_string(shared.join("packed-refs")).unwrap_or_default();
    shared.join(&branch).is_file()
        || shared.join("reftable").is_dir()
        || packed().lines().any(|line| line.split_once(' ').is_some_and(|(_, name)| name == branch))
}

fn git(folder: &Path, args: &[&str]) -> std::io::Result<Output> {
    Command::new("/usr/bin/git")
        // The repository's own hooks do not get to run because someone wanted a copy.
        .args(["-c", "core.hooksPath=/dev/null", "-C"])
        .arg(folder)
        .args(args)
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .stdin(Stdio::null())
        .output()
}

/// Makes a worktree in `copies` on a new branch, and gives the folder in it that `folder` is in the original.
pub fn copy(folder: &Path, copies: &Path) -> Result<PathBuf, String> {
    let sorry = |what: &str| {
        eprintln!("bellboard: making a copy failed: {what}");
        "A copy of the folder could not be made. Write to try once more.".to_string()
    };
    fs::create_dir_all(copies).map_err(|err| sorry(&err.to_string()))?;
    let inside = git(folder, &["rev-parse", "--show-prefix"]).map_err(|err| sorry(&err.to_string()))?;
    if !inside.status.success() {
        return Err(sorry("the folder is not in a repository"));
    }
    let inside = String::from_utf8_lossy(&inside.stdout).trim_end_matches('\n').to_string();
    let name: String = folder
        .file_name()
        .map(|name| name.to_string_lossy())
        .unwrap_or("copy".into())
        .chars()
        .map(|c| if c.is_alphanumeric() || c == '-' || c == '_' { c } else { '-' })
        .collect();
    let mut told = String::new();
    // The first number that is free as a folder and as a branch.
    for n in 2..200 {
        let (at, branch) = (copies.join(format!("{name}-{n}")), format!("bellboard/{name}-{n}"));
        let taken = at.exists()
            || git(folder, &["rev-parse", "--verify", "--quiet", &format!("refs/heads/{branch}")])
                .is_ok_and(|output| output.status.success());
        if taken {
            continue;
        }
        let path = at.to_string_lossy();
        let made =
            git(folder, &["worktree", "add", "-b", &branch, "--", &path]).map_err(|err| sorry(&err.to_string()))?;
        if made.status.success() {
            return Ok(if inside.is_empty() { at } else { at.join(inside) });
        }
        told = format!("git ended with {:?}", made.status.code());
        // Another session may have taken the number in the meantime.
        if !at.exists() {
            break;
        }
    }
    Err(sorry(&told))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(folder: &Path, args: &[&str]) {
        let who = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main"];
        let output = git(folder, &[&who[..], args].concat()).unwrap();
        assert!(output.status.success(), "{args:?}: {}", String::from_utf8_lossy(&output.stderr));
    }

    #[test]
    fn copies_are_worktrees_on_branches_of_their_own() {
        let root = std::env::temp_dir().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
        let folder = root.join("tide tables");
        fs::create_dir_all(folder.join("deep")).unwrap();
        assert_eq!((branch(&folder), has_commit(&folder)), (None, false));
        run(&folder, &["init"]);
        assert_eq!((branch(&folder).as_deref(), has_commit(&folder)), (Some("main"), false));
        fs::write(folder.join("deep/a"), "a").unwrap();
        // A hook of the repository's would leave a mark.
        let hook = folder.join(".git/hooks/post-checkout");
        fs::write(&hook, format!("#!/bin/sh\ntouch '{}'\n", root.join("hooked").display())).unwrap();
        fs::set_permissions(&hook, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        run(&folder, &["add", "."]);
        run(&folder, &["commit", "-m", "one"]);
        assert!(has_commit(&folder));
        run(&folder, &["pack-refs", "--all"]);
        assert!(has_commit(&folder.join("deep")));

        let copies = root.join("copies");
        let first = copy(&folder, &copies).unwrap();
        assert_eq!(first, copies.join("tide-tables-2"));
        assert!(first.join("deep/a").is_file());
        assert_eq!(branch(&first).as_deref(), Some("bellboard/tide-tables-2"));
        assert!(has_commit(&first));
        assert_eq!(copy(&folder.join("deep"), &copies).unwrap(), copies.join("deep-2/deep"));
        assert_eq!(copy(&folder, &copies).unwrap(), copies.join("tide-tables-3"));
        assert!(!root.join("hooked").exists());
        assert!(copy(&root, &copies).is_err());
        fs::remove_dir_all(&root).unwrap();
    }
}

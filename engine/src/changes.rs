//! What Claude changed in each file: what it was before the first edit against what it is now.

use crate::protocol::{Change, Line, Mark};
use crate::steps;
use serde_json::Value;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::Arc;

/// More than this in one file is not read by anybody.
const MOST_LINES: usize = 4000;

#[derive(Debug, Clone, PartialEq)]
pub enum Before {
    /// Claude did not say what was there.
    Unknown,
    /// There was no such file.
    Nothing,
    Was(Arc<str>),
}

/// One file, over the whole conversation.
#[derive(Debug, Clone, PartialEq)]
pub struct Edited {
    pub path: String,
    pub before: Before,
    /// The edits' own hunks in the order they were made.
    pub hunks: Vec<Vec<Line>>,
    pub added: usize,
    pub removed: usize,
    /// What Claude said just before the last change that it said something about.
    pub why: String,
}

/// The hunks of one edit, as Claude reports them.
pub fn hunks(patch: &Value) -> Vec<Vec<Line>> {
    let hunks = patch.as_array().map(Vec::as_slice).unwrap_or_default();
    hunks
        .iter()
        .map(|hunk| {
            let start = |key: &str| hunk[key].as_u64().unwrap_or(1) as usize;
            let lines = hunk["lines"].as_array().map(Vec::as_slice).unwrap_or_default();
            numbered(start("oldStart"), start("newStart"), lines.iter().filter_map(Value::as_str))
        })
        .filter(|lines| !lines.is_empty())
        .collect()
}

/// A new file: every line is added.
pub fn whole(content: &str) -> Vec<Line> {
    let line = |(at, text): (usize, &str)| Line { mark: Mark::Added, number: at + 1, text: text.into() };
    content.lines().enumerate().map(line).collect()
}

pub fn count(lines: &[Line]) -> (usize, usize) {
    let of = |mark: Mark| lines.iter().filter(|line| line.mark == mark).count();
    (of(Mark::Added), of(Mark::Removed))
}

fn numbered<'a>(mut old: usize, mut new: usize, lines: impl Iterator<Item = &'a str>) -> Vec<Line> {
    let mut told = Vec::new();
    for line in lines {
        let (mark, number) = match line.as_bytes().first() {
            Some(b'+') => (Mark::Added, new),
            Some(b'-') => (Mark::Removed, old),
            // "\ No newline at end of file"
            Some(b'\\') => continue,
            _ => (Mark::Same, new),
        };
        old += usize::from(mark != Mark::Added);
        new += usize::from(mark != Mark::Removed);
        let text = if line.is_empty() { "" } else { &line[1..] };
        told.push(Line { mark, number, text: text.trim_end_matches('\r').into() });
    }
    told
}

fn joined(hunks: impl IntoIterator<Item = Vec<Line>>) -> Vec<Line> {
    let mut lines = Vec::new();
    for hunk in hunks {
        if !lines.is_empty() {
            lines.push(gap());
        }
        lines.extend(hunk);
    }
    lines
}

fn gap() -> Line {
    Line { mark: Mark::Gap, number: 0, text: String::new() }
}

pub fn of(edited: &Edited) -> Change {
    let compared = match &edited.before {
        Before::Unknown => None,
        Before::Nothing => compare("", Path::new(&edited.path)),
        Before::Was(text) => compare(text, Path::new(&edited.path)),
    };
    let mut lines = compared.unwrap_or_else(|| joined(edited.hunks.iter().cloned()));
    let (added, removed) = count(&lines);
    if lines.len() > MOST_LINES {
        lines.truncate(MOST_LINES);
        lines.push(gap());
    }
    Change {
        path: edited.path.clone(),
        name: steps::name(&edited.path).into(),
        added,
        removed,
        why: edited.why.clone(),
        lines,
    }
}

/// `old` against the file as it is now, or against nothing when it is gone.
fn compare(old: &str, now: &Path) -> Option<Vec<Line>> {
    let there = match now.try_exists() {
        Ok(there) => there,
        Err(err) => {
            eprintln!("bellboard: looking at a changed file failed: {err}");
            return None;
        }
    };
    diff(Path::new("-"), if there { now } else { Path::new("/dev/null") }, old)
}

/// One side is a file. The other is `-`, which stands for `text`.
fn diff(old: &Path, new: &Path, text: &str) -> Option<Vec<Line>> {
    let started = Command::new("/usr/bin/diff")
        .arg("-U3")
        .args([old, new])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn();
    let output = started.and_then(|mut child| {
        let input = child.stdin.take();
        std::thread::scope(|scope| {
            scope.spawn(move || {
                // It stops listening early when the other file is not text, which its answer says.
                if let Some(mut input) = input
                    && let Err(err) = input.write_all(text.as_bytes())
                    && err.kind() != std::io::ErrorKind::BrokenPipe
                {
                    eprintln!("bellboard: giving diff its text failed: {err}");
                }
            });
            child.wait_with_output()
        })
    });
    match output {
        // 1 only means that there are differences.
        Ok(output) if matches!(output.status.code(), Some(0 | 1)) => {
            Some(parse(&String::from_utf8_lossy(&output.stdout)))
        }
        Ok(output) => {
            eprintln!("bellboard: comparing a file failed: diff ended with {:?}", output.status.code());
            None
        }
        Err(err) => {
            eprintln!("bellboard: comparing a file failed: {err}");
            None
        }
    }
}

/// Reads what `diff -U3` prints.
fn parse(text: &str) -> Vec<Line> {
    let mut hunks: Vec<((usize, usize), Vec<&str>)> = Vec::new();
    for line in text.lines() {
        if let Some(place) = line.strip_prefix("@@ -") {
            let start = |part: &str| part.split([',', ' ']).next().and_then(|n| n.parse().ok()).unwrap_or(1);
            let (old, new) = place.split_once(" +").unwrap_or((place, "1"));
            hunks.push(((start(old), start(new)), Vec::new()));
        } else if let Some((_, lines)) = hunks.last_mut() {
            lines.push(line);
        }
    }
    joined(hunks.into_iter().map(|((old, new), lines)| numbered(old, new, lines.into_iter())))
}

/// What an edit that has not happened yet would do, for the question about it.
pub fn planned(tool: &str, input: &Value) -> Vec<Line> {
    let word = |value: &Value, key: &str| value[key].as_str().unwrap_or_default().to_string();
    let path = word(input, "file_path");
    let replaced = |text: &str, edit: &Value| {
        let (old, new) = (word(edit, "old_string"), word(edit, "new_string"));
        if old.is_empty() {
            Some(format!("{new}{text}"))
        } else if !text.contains(&old) {
            None
        } else if edit["replace_all"].as_bool() == Some(true) {
            Some(text.replace(&old, &new))
        } else {
            Some(text.replacen(&old, &new, 1))
        }
    };
    let one = std::slice::from_ref(input);
    let edits = match tool {
        "Edit" => one,
        "MultiEdit" => input["edits"].as_array().map(Vec::as_slice).unwrap_or_default(),
        "Write" => return cut(planned_text(Path::new(&path), &word(input, "content"))),
        _ => return Vec::new(),
    };
    // A new file, or one that cannot be read, starts from nothing.
    let old = std::fs::read_to_string(&path).unwrap_or_default();
    let new = edits.iter().try_fold(old, |text, edit| replaced(&text, edit));
    cut(match new {
        Some(new) => planned_text(Path::new(&path), &new),
        // The text to replace is not there any more, so there is no place to show it at.
        None => joined(edits.iter().map(|edit| {
            let mark = |sign: char, key: &str| -> Vec<String> {
                word(edit, key).lines().map(|line| format!("{sign}{line}")).collect()
            };
            let lines = [mark('-', "old_string"), mark('+', "new_string")].concat();
            numbered(1, 1, lines.iter().map(String::as_str))
        })),
    })
}

fn planned_text(path: &Path, new: &str) -> Vec<Line> {
    if !path.exists() {
        return whole(new);
    }
    diff(path, Path::new("-"), new).unwrap_or_default()
}

pub fn cut(mut lines: Vec<Line>) -> Vec<Line> {
    if lines.len() > MOST_LINES {
        lines.truncate(MOST_LINES);
        lines.push(gap());
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn file(content: &str) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!("bellboard-{}.txt", uuid::Uuid::new_v4()));
        std::fs::write(&path, content).unwrap();
        path
    }

    fn told(lines: &[Line]) -> String {
        let sign = |mark: Mark| match mark {
            Mark::Same => ' ',
            Mark::Added => '+',
            Mark::Removed => '-',
            Mark::Gap => '~',
        };
        lines.iter().map(|line| format!("{}{}{}\n", sign(line.mark), line.number, line.text)).collect()
    }

    fn edited(path: &Path, before: Before) -> Edited {
        let path = path.to_string_lossy().into_owned();
        Edited { path, before, hunks: Vec::new(), added: 0, removed: 0, why: "Because.".into() }
    }

    const TWENTY: &str = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n15\n16\n17\n18\n19\n20\n";

    #[test]
    fn a_file_is_compared_with_what_it_was_before_the_first_edit() {
        let path = file(&TWENTY.replace("\n3\n", "\nthree\nmore\n").replace("18\n", ""));
        let change = of(&edited(&path, Before::Was(TWENTY.into())));
        std::fs::remove_file(&path).unwrap();
        assert_eq!((change.added, change.removed, change.why.as_str()), (2, 2, "Because."));
        assert_eq!(
            told(&change.lines),
            " 11\n 22\n-33\n+3three\n+4more\n 54\n 65\n 76\n~0\n 1615\n 1716\n 1817\n-1818\n 1919\n 2020\n"
        );
    }

    #[test]
    fn new_and_deleted_files_show_every_line() {
        let path = file("a\n\nb");
        let change = of(&edited(&path, Before::Nothing));
        std::fs::remove_file(&path).unwrap();
        assert_eq!(told(&change.lines), "+1a\n+2\n+3b\n");
        assert_eq!(told(&of(&edited(&path, Before::Was("gone\n".into()))).lines), "-1gone\n");
    }

    #[test]
    fn without_the_old_file_the_edits_themselves_are_shown() {
        let patch =
            json!([{"oldStart": 7, "newStart": 9, "lines": [" x", "-hi", "\\ No newline at end of file", "+bye"]}]);
        let mut edited = edited(Path::new("/nowhere/x"), Before::Unknown);
        edited.hunks = [hunks(&patch), hunks(&patch)].concat();
        let change = of(&edited);
        assert_eq!(told(&change.lines), " 9x\n-8hi\n+10bye\n~0\n 9x\n-8hi\n+10bye\n");
        assert_eq!((change.added, change.removed), (2, 2));
    }

    #[test]
    fn endless_files_are_cut() {
        let path = file(&"line\n".repeat(5000));
        let change = of(&edited(&path, Before::Nothing));
        std::fs::remove_file(&path).unwrap();
        assert_eq!((change.added, change.lines.len()), (5000, 4001));
        assert_eq!(change.lines[4000].mark, Mark::Gap);
    }

    #[test]
    fn pictures_have_no_lines() {
        let path = file("");
        std::fs::write(&path, [0u8, 159, 146, 150, 0, 1]).unwrap();
        let change = of(&edited(&path, Before::Was("\0a".repeat(100_000).into())));
        std::fs::remove_file(&path).unwrap();
        assert_eq!(change.lines, []);
    }

    #[test]
    fn a_planned_edit_is_shown_where_it_would_happen() {
        let path = file(TWENTY);
        let edit = json!({"file_path": path, "old_string": "10\n", "new_string": "ten\n", "replace_all": false});
        let lines = planned("Edit", &edit);
        assert_eq!(told(&lines), " 77\n 88\n 99\n-1010\n+10ten\n 1111\n 1212\n 1313\n");
        let gone = json!({"file_path": path, "old_string": "nope", "new_string": "x"});
        assert_eq!(told(&planned("Edit", &gone)), "-1nope\n+1x\n");
        let both = json!({"file_path": path, "content": "1\n"});
        assert_eq!(count(&planned("Write", &both)), (0, 19));
        std::fs::remove_file(&path).unwrap();
        assert_eq!(told(&planned("Write", &both)), "+11\n");
        assert_eq!(planned("Bash", &json!({"command": "ls"})), []);
    }
}

//! What a change to a notebook would do: which cell it is about, and what happens to it.

use crate::changes;
use crate::protocol::{Line, Mark};
use crate::steps;
use serde_json::Value;

/// The question about it, and its lines. Looks at the notebook, which may say less than expected: then
/// the question does too, but it always says whether a cell is changed, added or deleted.
pub fn planned(input: &Value) -> (String, Vec<Line>) {
    let text = |key: &str| input[key].as_str().unwrap_or_default();
    let path = text("notebook_path");
    let file = steps::name(path);
    let cells = cells(path);
    let at = place(&cells, text("cell_id"));
    let cell = at.map_or("a cell".into(), |at| format!("cell {}", at + 1));
    let old = at.map(|at| source(&cells[at])).unwrap_or_default();
    let new = text("new_source");
    let kind = text("cell_type");
    match text("edit_mode") {
        "delete" => (format!("Delete {cell} in {file}?"), all(&old, Mark::Removed)),
        "insert" => {
            let kind = if kind.is_empty() { "cell".into() } else { format!("{kind} cell") };
            let place = match (at, text("cell_id")) {
                (Some(_), _) => format!("after {cell} in {file}"),
                (None, "") => format!("at the start of {file}"),
                (None, _) => format!("to {file}"),
            };
            (format!("Add a {kind} {place}?"), all(new, Mark::Added))
        }
        _ => {
            let becomes = at.is_some_and(|at| !kind.is_empty() && cells[at]["cell_type"] != kind);
            let becomes = if becomes { format!(" to {kind}") } else { String::new() };
            (format!("Change {cell} in {file}{becomes}?"), changed(&old, new))
        }
    }
}

fn cells(path: &str) -> Vec<Value> {
    let read = std::fs::read(path).and_then(|bytes| Ok(serde_json::from_slice::<Value>(&bytes)?));
    match read {
        Ok(mut notebook) => match notebook["cells"].take() {
            Value::Array(cells) => cells,
            _ => Vec::new(),
        },
        Err(err) => {
            eprintln!("bellboard: reading a notebook for a question failed: {err}");
            Vec::new()
        }
    }
}

/// Cells without an id of their own are called `cell-0`, `cell-1` and so on by Claude Code.
fn place(cells: &[Value], id: &str) -> Option<usize> {
    let numbered = || id.strip_prefix("cell-")?.parse().ok().filter(|at| *at < cells.len());
    cells.iter().position(|cell| cell["id"] == id).or_else(numbered)
}

fn source(cell: &Value) -> String {
    match &cell["source"] {
        Value::Array(lines) => lines.iter().filter_map(Value::as_str).collect(),
        text => text.as_str().unwrap_or_default().into(),
    }
}

fn all(text: &str, mark: Mark) -> Vec<Line> {
    changes::cut(changes::whole(text).into_iter().map(|line| Line { mark, ..line }).collect())
}

/// Cells are short, so what lies between the first and the last difference is shown as one change.
fn changed(old: &str, new: &str) -> Vec<Line> {
    const AROUND: usize = 3;
    let (old, new): (Vec<&str>, Vec<&str>) = (old.lines().collect(), new.lines().collect());
    let start = old.iter().zip(&new).take_while(|(old, new)| old == new).count();
    let end = old[start..].iter().rev().zip(new[start..].iter().rev()).take_while(|(old, new)| old == new).count();
    let line = |mark: Mark, at: usize, text: &str| Line { mark, number: at + 1, text: text.into() };
    let some = |mark: Mark, lines: &[&str], from: usize, to: usize| -> Vec<Line> {
        (from..to).map(|at| line(mark, at, lines[at])).collect()
    };
    let (old_end, new_end) = (old.len() - end, new.len() - end);
    changes::cut(
        [
            some(Mark::Same, &new, start.saturating_sub(AROUND), start),
            some(Mark::Removed, &old, start, old_end),
            some(Mark::Added, &new, start, new_end),
            some(Mark::Same, &new, new_end, (new_end + AROUND).min(new.len())),
        ]
        .concat(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn asked(input: Value) -> (String, Vec<(Mark, usize, String)>) {
        let path = std::env::temp_dir().join(format!("bellboard-{}.ipynb", uuid::Uuid::new_v4()));
        let notebook = json!({"cells": [
            {"cell_type": "markdown", "id": "intro", "source": ["# Tides\n", "By hand"]},
            {"cell_type": "code", "source": "a = 1\nb = 2\nc = 3\nd = 4\ne = 5\nprint(a)"}
        ]});
        std::fs::write(&path, notebook.to_string()).unwrap();
        let mut input = input;
        input["notebook_path"] = json!(path);
        let (title, lines) = planned(&input);
        std::fs::remove_file(&path).unwrap();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        let lines = lines.into_iter().map(|line| (line.mark, line.number, line.text)).collect();
        (title.replace(&name, "tides.ipynb"), lines)
    }

    #[test]
    fn a_change_is_shown_inside_its_cell() {
        let input = json!({"cell_id": "cell-1", "new_source": "a = 1\nb = 2\nc = 3\nd = 4\ne = 6\nf = 7\nprint(a)"});
        let (title, lines) = asked(input);
        assert_eq!(title, "Change cell 2 in tides.ipynb?");
        let line = |mark: Mark, number: usize, text: &str| (mark, number, text.to_string());
        let expected = [
            line(Mark::Same, 2, "b = 2"),
            line(Mark::Same, 3, "c = 3"),
            line(Mark::Same, 4, "d = 4"),
            line(Mark::Removed, 5, "e = 5"),
            line(Mark::Added, 5, "e = 6"),
            line(Mark::Added, 6, "f = 7"),
            line(Mark::Same, 7, "print(a)"),
        ];
        assert_eq!(lines, expected);
        let input =
            json!({"cell_id": "intro", "new_source": "# Tides\nBy hand", "cell_type": "code", "edit_mode": "replace"});
        assert_eq!(
            asked(input),
            (
                "Change cell 1 in tides.ipynb to code?".into(),
                vec![(Mark::Same, 1, "# Tides".into()), (Mark::Same, 2, "By hand".into())]
            )
        );
    }

    #[test]
    fn deleting_and_adding_are_said_plainly() {
        let (title, lines) = asked(json!({"cell_id": "intro", "new_source": "", "edit_mode": "delete"}));
        assert_eq!(title, "Delete cell 1 in tides.ipynb?");
        assert_eq!(lines, [(Mark::Removed, 1, "# Tides".into()), (Mark::Removed, 2, "By hand".into())]);
        let add = |cell: Value| {
            asked(json!({"cell_id": cell, "new_source": "x", "cell_type": "code", "edit_mode": "insert"}))
        };
        let line = vec![(Mark::Added, 1, "x".to_string())];
        assert_eq!(add(json!("intro")), ("Add a code cell after cell 1 in tides.ipynb?".into(), line.clone()));
        assert_eq!(add(Value::Null), ("Add a code cell at the start of tides.ipynb?".into(), line.clone()));
        assert_eq!(add(json!("no such")), ("Add a code cell to tides.ipynb?".into(), line));
    }

    #[test]
    fn a_notebook_that_cannot_be_read_still_gets_an_honest_question() {
        let gone = |mode: &str| {
            planned(
                &json!({"notebook_path": "/nowhere/x.ipynb", "cell_id": "a", "new_source": "new", "edit_mode": mode}),
            )
        };
        assert_eq!((gone("replace").0.as_str(), gone("replace").1.len()), ("Change a cell in x.ipynb?", 1));
        assert_eq!(gone("delete"), ("Delete a cell in x.ipynb?".into(), vec![]));
    }
}

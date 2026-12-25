//! What Claude does, told in steps: "Read 6 files", "Edited 2 files +20 −3", "Run every test".

use crate::protocol::{Step, StepIcon};
use crate::words;
use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Read,
    Edit,
    Web,
    Run,
    Helper,
    /// A question to the person.
    Asked,
    Other,
}

/// None for what belongs in the plan or is only Claude finding its way around its own tools.
pub fn kind(tool: &str) -> Option<Kind> {
    Some(match tool {
        "TodoWrite" | "TaskCreate" | "TaskUpdate" | "TaskList" | "TaskGet" | "ToolSearch" | "EnterPlanMode"
        | "ExitPlanMode" => return None,
        "Read" | "Grep" | "Glob" | "LSP" | "LS" | "NotebookRead" => Kind::Read,
        "Edit" | "Write" | "MultiEdit" | "NotebookEdit" => Kind::Edit,
        "WebFetch" | "WebSearch" | "web_search" | "web_fetch" => Kind::Web,
        "Bash" | "PowerShell" | "Monitor" => Kind::Run,
        "Task" | "Agent" | "Workflow" => Kind::Helper,
        "AskUserQuestion" => Kind::Asked,
        _ => Kind::Other,
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum End {
    Running,
    Fine,
    Failed,
    /// The person, or a rule of theirs, said no.
    Refused,
    /// The person stopped it.
    Stopped,
    /// Still going, but Claude does not wait for it.
    Background,
}

/// One tool call.
#[derive(Debug, Clone)]
pub struct Call {
    pub tool: String,
    /// The file, address, command or question.
    pub subject: String,
    /// What it is for, in Claude's words.
    pub purpose: String,
    pub lines: Vec<String>,
    /// How many things a search found.
    pub found: Option<usize>,
    pub created: bool,
    pub added: usize,
    pub removed: usize,
    pub end: End,
}

fn text(input: &Value, key: &str) -> String {
    input[key].as_str().unwrap_or_default().to_string()
}

/// What a workflow is for, from the first lines of its script, or the name it is saved under.
fn workflow(input: &Value) -> String {
    let script = input["script"].as_str().unwrap_or_default();
    let said = |key: &str| {
        let rest = script.split_once("meta")?.1.split_once(key)?.1.trim_start().strip_prefix(':')?.trim_start();
        let quote = rest.chars().next().filter(|c| "'\"`".contains(*c))?;
        let mut words = String::new();
        let mut chars = rest[1..].chars();
        loop {
            match chars.next()? {
                '\\' => words.extend(chars.next()),
                c if c == quote => return Some(words),
                c => words.push(c),
            }
        }
    };
    let saved = || {
        let own = input["name"].as_str().or(input["scriptPath"].as_str().map(name))?;
        Some(words::tool_name(own.trim_end_matches(".js")))
    };
    said("description").or_else(|| said("name")).or_else(saved).unwrap_or_default()
}

impl Call {
    pub fn new(tool: &str, input: &Value) -> Self {
        let subject = match tool {
            "Read" | "Edit" | "Write" | "MultiEdit" => text(input, "file_path"),
            "NotebookEdit" | "NotebookRead" => text(input, "notebook_path"),
            "Grep" | "Glob" => text(input, "pattern"),
            "WebFetch" | "web_fetch" => text(input, "url"),
            "WebSearch" | "web_search" => text(input, "query"),
            "Bash" | "PowerShell" | "Monitor" => text(input, "command"),
            "Skill" => text(input, "skill"),
            "AskUserQuestion" => {
                let asked = input["questions"].as_array().map(Vec::as_slice).unwrap_or_default();
                asked.iter().map(|question| text(question, "question")).collect::<Vec<_>>().join("\n")
            }
            // Whatever it was given first is what it is about.
            _ => input.as_object().and_then(|all| all.values().find_map(Value::as_str)).unwrap_or_default().to_string(),
        };
        Self {
            tool: tool.into(),
            subject,
            purpose: if tool == "Workflow" { workflow(input) } else { text(input, "description") },
            lines: Vec::new(),
            found: None,
            created: false,
            added: 0,
            removed: 0,
            end: End::Running,
        }
    }

    fn reads_a_file(&self) -> bool {
        matches!(self.tool.as_str(), "Read" | "NotebookRead")
    }

    fn fetches(&self) -> bool {
        matches!(self.tool.as_str(), "WebFetch" | "web_fetch")
    }

    /// What it was started for: Claude's words for it, or else the command itself.
    pub fn errand(&self) -> Option<String> {
        let words = match kind(&self.tool) {
            _ if !self.purpose.is_empty() => words::capital(&self.purpose),
            Some(Kind::Run) => self.subject.lines().next().unwrap_or_default().to_string(),
            _ => String::new(),
        };
        Some(words).filter(|words| !words.is_empty())
    }

    /// What Claude is doing while this runs.
    pub fn doing(&self) -> String {
        let line = match kind(&self.tool) {
            Some(Kind::Read) if self.reads_a_file() && self.subject.is_empty() => "Reading a file".into(),
            Some(Kind::Read) if self.reads_a_file() => format!("Reading {}", name(&self.subject)),
            Some(Kind::Read) => "Searching the files".into(),
            Some(Kind::Edit) if self.subject.is_empty() => "Editing a file".into(),
            Some(Kind::Edit) => format!("Editing {}", name(&self.subject)),
            Some(Kind::Web) if self.fetches() => format!("Reading {}", site(&self.subject)),
            Some(Kind::Web) => "Searching the web".into(),
            Some(Kind::Asked) => "Asking you".into(),
            Some(Kind::Run) if self.purpose.is_empty() => "Running a command".into(),
            Some(Kind::Helper) if self.purpose.is_empty() => "Asking a helper".into(),
            Some(Kind::Run | Kind::Helper) => words::doing(&self.purpose),
            Some(Kind::Other) if self.tool == "Skill" => format!("Using {}", self.subject),
            Some(Kind::Other) => words::doing(&words::tool_name(&self.tool)),
            None => "Planning".into(),
        };
        words::cut(&line, 80)
    }
}

/// The last part of a path.
pub fn name(path: &str) -> &str {
    path.trim_end_matches('/').rsplit('/').next().filter(|name| !name.is_empty()).unwrap_or(path)
}

/// `https://docs.rs/serde` is "docs.rs".
pub fn site(address: &str) -> &str {
    let rest = address.split_once("://").map_or(address, |(_, rest)| rest);
    let host = rest.split(['/', '?', '#']).next().unwrap_or(rest);
    host.strip_prefix("www.").unwrap_or(host)
}

/// Neighbouring calls of the same kind, told as one step.
#[derive(Debug, Clone)]
pub struct Group {
    pub id: String,
    pub kind: Kind,
    pub calls: Vec<Call>,
}

impl Group {
    pub fn takes(&self, call: &Call) -> bool {
        match kind(&call.tool) {
            Some(kind) if kind != self.kind => false,
            Some(Kind::Read | Kind::Edit | Kind::Web) => true,
            Some(Kind::Other) => call.tool != "Skill" && self.calls.iter().all(|other| other.tool == call.tool),
            _ => false,
        }
    }

    pub fn step(&self) -> Step {
        let calls = &self.calls;
        let all = |end: End| calls.iter().all(|call| call.end == end);
        let any = |end: End| calls.iter().any(|call| call.end == end);
        let (label, note, lines) = self.told();
        let note = if any(End::Running) {
            note
        } else if all(End::Failed) {
            "Failed".into()
        } else if all(End::Refused) {
            "Not allowed".into()
        } else if all(End::Stopped) {
            "Stopped".into()
        } else if all(End::Background) {
            "In the background".into()
        } else {
            note
        };
        Step {
            id: self.id.clone(),
            icon: match self.kind {
                _ if calls.iter().all(|call| matches!(call.end, End::Stopped | End::Refused)) => StepIcon::Halted,
                Kind::Read => StepIcon::Read,
                Kind::Edit => StepIcon::Edit,
                Kind::Web => StepIcon::Web,
                Kind::Run => StepIcon::Run,
                Kind::Helper => StepIcon::Helper,
                Kind::Asked | Kind::Other => StepIcon::Tool,
            },
            label: words::cut(&label, 120),
            note,
            running: any(End::Running),
            failed: all(End::Failed),
            lines,
            paths: match self.kind {
                Kind::Edit => distinct(self.changed().map(|call| call.subject.as_str())),
                _ => Vec::new(),
            },
        }
    }

    /// Edits that happened, are happening, or, when none did, were tried.
    fn changed(&self) -> impl Iterator<Item = &Call> {
        let happened = |call: &&Call| matches!(call.end, End::Fine | End::Running);
        let none = !self.calls.iter().any(|call| happened(&call));
        self.calls.iter().filter(move |call| none || happened(call))
    }

    fn told(&self) -> (String, String, Vec<String>) {
        let calls = &self.calls;
        let Some(first) = calls.first() else { return Default::default() };
        match self.kind {
            Kind::Read => {
                let files = distinct(calls.iter().filter(|call| call.reads_a_file()).map(|call| call.subject.as_str()));
                let searches = calls.iter().filter(|call| !call.reads_a_file()).count();
                let label = match (files.as_slice(), searches) {
                    ([], _) => "Searched the files".into(),
                    ([one], _) => format!("Read {}", name(one)),
                    (many, _) => format!("Read {} files", many.len()),
                };
                let note = match (calls.as_slice(), first.found) {
                    ([_], Some(0)) => "Nothing found".into(),
                    ([_], Some(found)) => words::count(found, "result", "results"),
                    _ => String::new(),
                };
                let told = |call: &Call| match call.tool.as_str() {
                    "Read" | "NotebookRead" => name(&call.subject).to_string(),
                    "Grep" | "Glob" => format!("Searched for {}", call.subject),
                    _ => words::tool_name(&call.tool),
                };
                (label, note, some(calls.iter().map(told)))
            }
            Kind::Edit => {
                let files = distinct(self.changed().map(|call| call.subject.as_str()));
                let writes = calls.iter().all(|call| call.tool == "Write");
                // Told as done only once it is: until then it may still be refused.
                let done = match calls.iter().any(|call| call.end == End::Fine) && !calls.iter().any(|call| call.end == End::Running) {
                    true if self.changed().all(|call| call.created) => "Wrote",
                    true => "Edited",
                    false if writes => "Write",
                    false => "Edit",
                };
                let label = match files.as_slice() {
                    [one] => format!("{done} {}", name(one)),
                    many => format!("{done} {} files", many.len()),
                };
                let (added, removed) =
                    calls.iter().fold((0, 0), |(added, removed), call| (added + call.added, removed + call.removed));
                (label, tally(added, removed), files.iter().map(|path| name(path).to_string()).collect())
            }
            Kind::Web => {
                let pages = calls.iter().filter(|call| call.fetches()).count();
                let label = match (pages, calls.len() - pages) {
                    (1, 0) => format!("Read {}", site(&first.subject)),
                    (0, _) => "Searched the web".into(),
                    (pages, 0) => format!("Read {pages} pages"),
                    _ => "Looked on the web".into(),
                };
                (label, String::new(), some(calls.iter().map(|call| call.subject.clone())))
            }
            Kind::Run | Kind::Helper => {
                let label = match (first.purpose.is_empty(), self.kind) {
                    (false, _) => words::capital(&first.purpose),
                    (true, Kind::Run) => "Run a command".into(),
                    _ if first.tool == "Workflow" => "Run a workflow".into(),
                    _ => "Ask a helper".into(),
                };
                let mut lines: Vec<String> = match self.kind {
                    Kind::Run => first.subject.trim_end().lines().map(String::from).collect(),
                    _ => Vec::new(),
                };
                lines.extend(first.lines.iter().cloned());
                (label, String::new(), lines)
            }
            Kind::Asked => {
                let label = match first.subject.lines().count() {
                    0 | 1 => format!("Asked: {}", first.subject),
                    many => format!("Asked {many} questions"),
                };
                let note = match first.lines.as_slice() {
                    [one] => one.clone(),
                    _ => String::new(),
                };
                let several = first.subject.lines().count() > 1;
                let pairs = first.subject.lines().zip(&first.lines).map(|(asked, said)| format!("{asked} {said}"));
                (label, note, if several { pairs.collect() } else { Vec::new() })
            }
            Kind::Other if first.tool == "Skill" => (format!("Use {}", first.subject), String::new(), Vec::new()),
            Kind::Other => {
                let note = if calls.len() > 1 { format!("{} times", calls.len()) } else { String::new() };
                let about = calls.iter().map(|call| words::cut(call.subject.lines().next().unwrap_or(""), 160));
                (words::tool_name(&first.tool), note, some(about.filter(|line| !line.is_empty())))
            }
        }
    }
}

/// "+20 −3", with a real minus sign, leaving out what is nothing.
pub fn tally(added: usize, removed: usize) -> String {
    let parts = [(added, '+'), (removed, '−')];
    let parts: Vec<String> = parts.iter().filter(|(n, _)| *n > 0).map(|(n, sign)| format!("{sign}{n}")).collect();
    parts.join(" ")
}

fn distinct<'a>(all: impl Iterator<Item = &'a str>) -> Vec<String> {
    let mut kept: Vec<String> = Vec::new();
    for one in all {
        if !kept.iter().any(|other| other == one) {
            kept.push(one.into());
        }
    }
    kept
}

/// A list short enough to open in the page.
fn some(all: impl Iterator<Item = String>) -> Vec<String> {
    const MOST: usize = 30;
    let mut lines: Vec<String> = Vec::new();
    for line in all {
        if !lines.contains(&line) {
            lines.push(line);
        }
    }
    if lines.len() > MOST {
        let more = lines.len() - MOST;
        lines.truncate(MOST);
        lines.push(format!("and {more} more"));
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn group(calls: &[(&str, Value)]) -> Group {
        let calls: Vec<Call> =
            calls.iter().map(|(tool, input)| Call { end: End::Fine, ..Call::new(tool, input) }).collect();
        let mut group = Group { id: "t".into(), kind: kind(&calls[0].tool).unwrap(), calls: vec![calls[0].clone()] };
        for call in &calls[1..] {
            assert!(group.takes(call), "{} does not join", call.tool);
            group.calls.push(call.clone());
        }
        group
    }

    #[test]
    fn reading_is_counted_in_files() {
        let read = |path: &str| ("Read", json!({ "file_path": path }));
        let grep = ("Grep", json!({"pattern": "total"}));
        let step = group(&[read("/a/views.py"), grep.clone(), read("/a/views.py"), read("/a/models.py")]).step();
        assert_eq!((step.label.as_str(), step.note.as_str()), ("Read 2 files", ""));
        assert_eq!(step.lines, ["views.py", "Searched for total", "models.py"]);
        assert_eq!(group(&[read("/a/views.py")]).step().label, "Read views.py");
        let mut one = group(&[grep]);
        one.calls[0].found = Some(3);
        assert_eq!((one.step().label.as_str(), one.step().note.as_str()), ("Searched the files", "3 results"));
        one.calls[0].found = Some(0);
        assert_eq!(one.step().note, "Nothing found");
    }

    #[test]
    fn edits_are_added_up_and_failed_tries_left_out() {
        let edit = |path: &str| ("Edit", json!({ "file_path": path }));
        let mut edits = group(&[edit("/a/A.swift"), edit("/a/B.swift"), edit("/a/C.swift")]);
        (edits.calls[0].added, edits.calls[0].removed) = (17, 3);
        edits.calls[1].added = 3;
        edits.calls[2].end = End::Failed;
        let step = edits.step();
        assert_eq!((step.label.as_str(), step.note.as_str(), step.failed), ("Edited 2 files", "+20 −3", false));
        assert_eq!(step.paths, ["/a/A.swift", "/a/B.swift"]);
        assert_eq!(step.lines, ["A.swift", "B.swift"]);
        edits.calls.drain(..2);
        let step = edits.step();
        assert_eq!((step.label.as_str(), step.note.as_str(), step.failed), ("Edit C.swift", "Failed", true));
    }

    #[test]
    fn an_edit_is_not_told_as_done_before_it_is() {
        let mut edits = group(&[("Edit", json!({ "file_path": "/a/A.swift" })), ("Edit", json!({ "file_path": "/a/B.swift" }))]);
        edits.calls[1].end = End::Running;
        assert_eq!(edits.step().label, "Edit 2 files");
        edits.calls.truncate(1);
        edits.calls[0].end = End::Running;
        assert_eq!(edits.step().label, "Edit A.swift");
        edits.calls[0].end = End::Refused;
        assert_eq!((edits.step().label.as_str(), edits.step().note.as_str()), ("Edit A.swift", "Not allowed"));
        assert_eq!(edits.step().icon, StepIcon::Halted);
        let mut written = group(&[("Write", json!({ "file_path": "/a/C.swift", "content": "hi" }))]);
        written.calls[0].end = End::Running;
        assert_eq!(written.step().label, "Write C.swift");
    }

    #[test]
    fn a_command_stands_alone() {
        let run = ("Bash", json!({"command": "swift test\n", "description": "run every test"}));
        let mut one = group(std::slice::from_ref(&run));
        assert!(!one.takes(&Call::new("Bash", &run.1)));
        one.calls[0].lines = vec!["41 passed".into()];
        let step = one.step();
        assert_eq!(
            (step.label.as_str(), step.lines.as_slice()),
            ("Run every test", &["swift test".into(), "41 passed".into()][..])
        );
        assert_eq!(one.calls[0].doing(), "Running every test");
    }

    #[test]
    fn a_tool_nobody_planned_for_reads_naturally() {
        let query = |q: &str| ("mcp__prism__query_metric", json!({ "metric": q }));
        let step = group(&[query("sales"), query("costs")]).step();
        assert_eq!((step.label.as_str(), step.note.as_str()), ("Query metric", "2 times"));
        assert_eq!(step.lines, ["sales", "costs"]);
        assert_eq!(Call::new("mcp__prism__query_metric", &json!({})).doing(), "Querying metric");
    }

    #[test]
    fn addresses_are_shortened_to_the_site() {
        assert_eq!(site("https://www.docs.rs/serde?x"), "docs.rs");
        assert_eq!(name("/a/b/"), "b");
        assert_eq!(tally(0, 0), "");
    }
}

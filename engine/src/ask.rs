//! Claude's requests, as questions a person can answer, and the answers, as Claude expects them.

use crate::changes;
use crate::chat::{self, Chat};
use crate::notebook;
use crate::protocol::{Ask, Choice, Question};
use crate::shell::Request;
use crate::steps::{self, Kind};
use crate::words;
use serde_json::{Value, json};

/// Reads a `can_use_tool`. For an edit this looks at the file, so it is not for the main loop.
pub fn read(id: &str, request: &Value) -> Request {
    let tool = request["tool_name"].as_str().unwrap_or_default();
    let input = &request["input"];
    let id = id.to_string();
    let suggested = request["permission_suggestions"].as_array().map(Vec::as_slice).unwrap_or_default();
    let (always, covers) = always(suggested);
    let ask = match tool {
        "AskUserQuestion" => Ask::Questions { id: id.clone(), questions: questions(input) },
        "ExitPlanMode" => Ask::Plan { id: id.clone(), text: input["plan"].as_str().unwrap_or_default().to_string() },
        _ => {
            let (mut title, detail) = title(tool, input);
            let mut lines = changes::planned(tool, input);
            if tool == "NotebookEdit" {
                (title, lines) = notebook::planned(input);
            }
            // For an edit the description is only the file's name again.
            let edits = steps::kind(tool) == Some(Kind::Edit);
            let words = [&request["description"], &input["description"], &request["decision_reason"]];
            let words = if edits { &words[2..] } else { &words[..] };
            let why = words.iter().filter_map(|why| why.as_str());
            let why = why.filter(|why| !why.is_empty() && !detail.ends_with(why)).map(words::capital).next();
            let why = [why, unnamed(tool, input)].into_iter().flatten().collect::<Vec<_>>().join("\n");
            Ask::Permission {
                id: id.clone(),
                title,
                why: Some(why).filter(|why| !why.is_empty()),
                detail,
                lines,
                always: covers,
            }
        }
    };
    let call = request["tool_use_id"].as_str().unwrap_or_default().into();
    Request { id, call, ask, input: input.clone(), always }
}

fn questions(input: &Value) -> Vec<Question> {
    let list = |value: &Value| value.as_array().cloned().unwrap_or_default();
    let text = |value: &Value| value.as_str().unwrap_or_default().to_string();
    let choice = |option: &Value| Choice { label: text(&option["label"]), note: text(&option["description"]) };
    let question = |asked: &Value| Question {
        title: text(&asked["question"]),
        options: list(&asked["options"]).iter().map(choice).collect(),
        several: asked["multiSelect"] == true,
    };
    list(&input["questions"]).iter().map(question).collect()
}

/// What else a known tool was given that the question does not show. None for the usual things.
fn unnamed(tool: &str, input: &Value) -> Option<String> {
    let shown: &[&str] = match tool {
        "Bash" | "PowerShell" => {
            &["command", "description", "timeout", "run_in_background", "dangerouslyDisableSandbox"]
        }
        "Edit" => &["file_path", "old_string", "new_string", "replace_all"],
        "MultiEdit" => &["file_path", "edits"],
        "Write" => &["file_path", "content"],
        "NotebookEdit" => &["notebook_path", "cell_id", "new_source", "cell_type", "edit_mode"],
        "Read" => &["file_path", "offset", "limit", "pages"],
        "WebFetch" => &["url", "prompt"],
        "WebSearch" => &["query"],
        _ => return None,
    };
    let more = input
        .as_object()?
        .iter()
        .filter(|(key, value)| !shown.contains(&key.as_str()) && !value.is_null() && **value != false && **value != "");
    let more: Vec<String> = more.map(|(key, value)| format!("{key}: {value}")).collect();
    (!more.is_empty()).then(|| format!("It also sets {}", more.join(", ")))
}

/// The question, and exactly what it is about.
fn title(tool: &str, input: &Value) -> (String, String) {
    let text = |key: &str| input[key].as_str().unwrap_or_default().to_string();
    let subject = steps::Call::new(tool, input).subject;
    let title = match steps::kind(tool) {
        Some(Kind::Run) => {
            let outside = if input["dangerouslyDisableSandbox"] == true { " outside the sandbox" } else { "" };
            let behind = if input["run_in_background"] == true { " in the background" } else { "" };
            format!("Run this command{outside}{behind}?")
        }
        Some(Kind::Edit) if tool == "Write" && !std::path::Path::new(&subject).exists() => {
            format!("Create {}?", steps::name(&subject))
        }
        Some(Kind::Edit) => format!("Change {}?", steps::name(&subject)),
        Some(Kind::Web) if subject.contains("://") => format!("Open {}?", steps::site(&subject)),
        Some(Kind::Web) => "Search the web?".into(),
        Some(Kind::Read) if tool == "Read" => format!("Read {}?", steps::name(&subject)),
        Some(Kind::Read) => format!("Search in {}?", steps::name(&text("path"))),
        Some(Kind::Helper) => "Ask a helper?".into(),
        _ => format!("Use “{}”?", words::tool_name(tool)),
    };
    let whole = match steps::kind(tool) {
        Some(Kind::Run | Kind::Edit | Kind::Web) => true,
        Some(Kind::Read) => tool == "Read",
        _ => false,
    };
    let empty = input.as_object().is_none_or(serde_json::Map::is_empty);
    let detail = match (whole, empty) {
        (true, _) => subject,
        (false, true) => String::new(),
        (false, false) => serde_json::to_string_pretty(input).unwrap_or_default(),
    };
    (title, detail)
}

/// What to send for "always", and the whole phrase for the button: what it covers, and for how long.
fn always(suggested: &[Value]) -> (Vec<Value>, Option<String>) {
    let allows =
        |update: &&Value| update["type"] == "addRules" && matches!(update["behavior"].as_str(), None | Some("allow"));
    let rules: Vec<Value> = suggested.iter().filter(allows).cloned().collect();
    if !rules.is_empty() {
        // Rules for the session are kept by its process, which ends when it goes to sleep.
        let covers = |passing: bool| {
            let updates = rules.iter().filter(|update| (update["destination"] == "session") == passing);
            let mut parts: Vec<String> = Vec::new();
            for part in updates.filter_map(|update| update["rules"].as_array()).flatten().map(rule) {
                if !parts.contains(&part) {
                    parts.push(part);
                }
            }
            listed(&parts)
        };
        let phrase = match (covers(false), covers(true)) {
            (Some(lasting), None) => Some(format!("Always allow {lasting}")),
            (None, Some(passing)) => Some(format!("Allow {passing} until it sleeps")),
            (Some(lasting), Some(passing)) => Some(format!("Always allow {lasting}, and {passing} until it sleeps")),
            (None, None) => None,
        };
        return (rules, phrase);
    }
    match suggested {
        // Not only edits: this mode also lets rm, mv, cp and sed run unasked.
        [only] if only["type"] == "setMode" && only["mode"] == "acceptEdits" => {
            (vec![only.clone()], Some("Allow file changes, moves and deletions until it sleeps".into()))
        }
        _ => (Vec::new(), None),
    }
}

/// "a, b and c"
fn listed(parts: &[String]) -> Option<String> {
    let (last, others) = parts.split_last()?;
    Some(if others.is_empty() { last.clone() } else { format!("{} and {last}", others.join(", ")) })
}

/// What one rule covers. `Bash(npm run migrate:*)` is "commands that start with `npm run migrate`".
fn rule(rule: &Value) -> String {
    let tool = rule["toolName"].as_str().unwrap_or_default();
    let kind = steps::kind(tool);
    let Some(content) = rule["ruleContent"].as_str().filter(|content| !content.is_empty()) else {
        return match kind {
            Some(Kind::Run) => "every command".into(),
            Some(Kind::Edit) => "every file change".into(),
            _ => format!("“{}”", words::tool_name(tool)),
        };
    };
    match kind {
        Some(Kind::Run) => command(content),
        Some(Kind::Web) => format!("pages on `{}`", content.strip_prefix("domain:").unwrap_or(content)),
        Some(Kind::Edit) => format!("changes in `{}`", path(content)),
        Some(Kind::Read) => format!("reading in `{}`", path(content)),
        _ => format!("“{}” for `{content}`", words::tool_name(tool)),
    }
}

fn command(content: &str) -> String {
    // What would run over the lines of the button, or end its backticks early, is not written out.
    let plain = |text: &str| !text.contains(['\n', '`']);
    let start = [":*", " *", "*"].iter().find_map(|star| content.strip_suffix(star));
    match start.filter(|start| !start.is_empty() && !start.contains('*')) {
        Some(start) if plain(start) => format!("commands that start with `{start}`"),
        Some(_) => "commands that start like this one".into(),
        None if content.contains('*') && plain(content) => format!("commands that match `{content}`"),
        None if content.contains('*') => "commands like this one".into(),
        None if content.chars().count() > 40 || !plain(content) => "this exact command".into(),
        None => format!("`{content}`"),
    }
}

/// Paths from the root are written with two slashes in rules, and with one they start at the project.
fn path(content: &str) -> String {
    let content = content.strip_suffix("/**").unwrap_or(content);
    match content.strip_prefix("//") {
        Some(rest) => format!("/{rest}"),
        None => content.strip_prefix('/').unwrap_or(content).into(),
    }
}

pub fn allow(request: &Request, always: bool) -> Value {
    let mut answer = json!({"behavior": "allow", "updatedInput": request.input});
    if always && !request.always.is_empty() {
        answer["updatedPermissions"] = json!(request.always);
    }
    answer
}

/// `words` is what to do instead.
pub fn deny(words: Option<&str>) -> Value {
    json!({"behavior": "deny", "message": words.map_or(chat::NO.to_string(), Chat::refusal)})
}

/// One list of labels for each question, in order.
pub fn choose(request: &Request, chosen: &[Vec<String>]) -> Value {
    let asked = request.input["questions"].as_array().map(Vec::as_slice).unwrap_or_default();
    let pairs = asked.iter().zip(chosen).filter(|(_, labels)| !labels.is_empty());
    let answers: serde_json::Map<String, Value> = pairs
        .filter_map(|(asked, labels)| Some((asked["question"].as_str()?.into(), labels.join(", ").into())))
        .collect();
    json!({"behavior": "allow", "updatedInput": {"questions": request.input["questions"], "answers": answers}})
}

/// Something else was written instead of choosing.
pub fn respond(request: &Request, words: &str) -> Value {
    json!({
        "behavior": "allow",
        "updatedInput": {"questions": request.input["questions"], "answers": {}, "response": words}
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn recorded(text: &str) -> Vec<(String, Value, Value)> {
        let lines: Vec<Value> = text.lines().map(|line| serde_json::from_str(&line[2..]).unwrap()).collect();
        let asked = lines.iter().filter(|line| line["request"]["subtype"] == "can_use_tool");
        asked
            .map(|line| {
                let id = line["request_id"].as_str().unwrap();
                let answered = lines.iter().find(|other| other["response"]["request_id"] == id).unwrap();
                (id.into(), line["request"].clone(), answered["response"]["response"].clone())
            })
            .collect()
    }

    #[test]
    fn a_command_is_asked_about_and_answered_as_recorded() {
        let (id, request, answered) = recorded(include_str!("../tests/recordings/allow.txt")).remove(0);
        let request = read(&id, &request);
        let expected = Ask::Permission {
            id,
            title: "Run this command?".into(),
            why: Some("Create empty file made-by-spike.txt".into()),
            detail: "touch made-by-spike.txt".into(),
            lines: vec![],
            always: Some("Always allow `touch made-by-spike.txt`".into()),
        };
        assert_eq!(request.ask, expected);
        assert_eq!(allow(&request, false), answered);
        let updates = &allow(&request, true)["updatedPermissions"];
        assert_eq!((updates.as_array().unwrap().len(), &updates[0]["type"]), (1, &json!("addRules")));
    }

    #[test]
    fn a_refusal_is_the_recorded_one() {
        let (_, _, answered) = recorded(include_str!("../tests/recordings/deny.txt")).remove(0);
        assert_eq!(deny(None)["message"], answered["message"]);
        assert_eq!(deny(Some("Use staging"))["message"], "The person said no and wrote: Use staging");
    }

    #[test]
    fn edits_are_asked_about_with_their_lines() {
        let asked = recorded(include_str!("../tests/recordings/edit.txt"));
        let (id, request, answered) = &asked[0];
        let request = read(id, request);
        let Ask::Permission { title, why, detail, lines, always, .. } = &request.ask else { panic!() };
        assert_eq!((title.as_str(), why, detail.as_str()), ("Create hello.txt?", &None, "/work/w-edit/hello.txt"));
        assert_eq!((lines.len(), lines[0].text.as_str()), (1, "hi"));
        assert_eq!(always.as_deref(), Some("Allow file changes, moves and deletions until it sleeps"));
        assert_eq!(allow(&request, false), *answered);
        assert_eq!(allow(&request, true)["updatedPermissions"][0]["mode"], "acceptEdits");
        let second = read(&asked[1].0, &asked[1].1);
        assert!(matches!(&second.ask, Ask::Permission { title, .. } if title == "Change hello.txt?"));
    }

    #[test]
    fn a_question_is_answered_as_recorded() {
        let (id, request, answered) = recorded(include_str!("../tests/recordings/ask.txt")).remove(0);
        let request = read(&id, &request);
        let Ask::Questions { questions, .. } = &request.ask else { panic!() };
        assert_eq!(questions[0].title, "Which colour do you want, red or blue?");
        assert_eq!(questions[0].options[1], Choice { label: "Blue".into(), note: "Choose blue.".into() });
        assert_eq!(choose(&request, &[vec!["Blue".into()]]), answered);
        assert_eq!(respond(&request, "Green")["updatedInput"]["response"], "Green");
    }

    #[test]
    fn several_labels_are_joined_and_other_tools_read_well() {
        let input = json!({"questions": [{"question": "A?", "multiSelect": true}, {"question": "B?"}]});
        let request = read("r", &json!({"tool_name": "AskUserQuestion", "input": input}));
        let answer = choose(&request, &[vec!["One".into(), "Two".into()], vec![]]);
        assert_eq!(answer["updatedInput"]["answers"], json!({"A?": "One, Two"}));

        let suggestion =
            json!({"type": "addRules", "rules": [{"toolName": "WebFetch", "ruleContent": "domain:docs.rs"}]});
        let web = json!({"tool_name": "WebFetch", "input": {"url": "https://docs.rs/x"}, "permission_suggestions": [suggestion]});
        let Ask::Permission { title, detail, always, .. } = read("r", &web).ask else { panic!() };
        assert_eq!(
            (title.as_str(), detail.as_str(), always.as_deref()),
            ("Open docs.rs?", "https://docs.rs/x", Some("Always allow pages on `docs.rs`"))
        );

        let other = json!({"tool_name": "mcp__prism__query_metric", "input": {"metric": "sales"}});
        let Ask::Permission { title, detail, always, .. } = read("r", &other).ask else { panic!() };
        assert_eq!(
            (title.as_str(), detail.as_str(), always),
            ("Use “Query metric”?", "{\n  \"metric\": \"sales\"\n}", None)
        );
    }

    #[test]
    fn always_says_exactly_what_it_covers() {
        let covers = |tool: &str, content: &str| rule(&json!({"toolName": tool, "ruleContent": content}));
        assert_eq!(covers("Bash", "npm test"), "`npm test`");
        assert_eq!(covers("Bash", "npm run migrate:*"), "commands that start with `npm run migrate`");
        assert_eq!(covers("Bash", "npm run migrate *"), "commands that start with `npm run migrate`");
        assert_eq!(covers("Bash", "git * main"), "commands that match `git * main`");
        assert_eq!(covers("Bash", ""), "every command");
        assert_eq!(covers("Read", "//etc/x/**"), "reading in `/etc/x`");
        assert_eq!(covers("Edit", "//etc/x/**"), "changes in `/etc/x`");
        assert_eq!(covers("Edit", "/src/**"), "changes in `src`");
        assert_eq!(covers("WebFetch", "domain:docs.rs"), "pages on `docs.rs`");
        assert_eq!(covers("mcp__prism__query_metric", ""), "“Query metric”");

        // Too long to read again under the question that shows it. Only without a star is it exact.
        let long = "python3 -c \"from tides import rounded; print(rounded(7))\"";
        assert_eq!(covers("Bash", long), "this exact command");
        assert_eq!(covers("Bash", "cat <<E\nhi\nE"), "this exact command");
        assert_eq!(covers("Bash", "echo `date`"), "this exact command");
        assert_eq!(covers("Bash", &format!("{long}:*")), format!("commands that start with `{long}`"));
        assert_eq!(covers("Bash", "echo `date` *"), "commands that start like this one");
    }

    #[test]
    fn always_says_for_how_long() {
        let rules = |destination: &str, contents: &[&str]| {
            let rules: Vec<Value> =
                contents.iter().map(|content| json!({"toolName": "Bash", "ruleContent": content})).collect();
            json!({"type": "addRules", "behavior": "allow", "destination": destination, "rules": rules})
        };
        let phrase = |suggested: &[Value]| always(suggested).1;
        let lasting = rules("localSettings", &["npm test", "cd:*", "npm test"]);
        assert_eq!(
            phrase(std::slice::from_ref(&lasting)).unwrap(),
            "Always allow `npm test` and commands that start with `cd`"
        );
        let passing = rules("session", &["ls"]);
        assert_eq!(phrase(std::slice::from_ref(&passing)).unwrap(), "Allow `ls` until it sleeps");
        assert_eq!(
            phrase(&[passing, rules("localSettings", &["pwd"])]).unwrap(),
            "Always allow `pwd`, and `ls` until it sleeps"
        );
        let mut refuses = lasting;
        refuses["behavior"] = json!("deny");
        assert_eq!(always(&[refuses]), (vec![], None));
    }

    #[test]
    fn nothing_that_matters_is_left_unsaid() {
        let asked = |tool: &str, input: Value, reason: Value| {
            let request = json!({"tool_name": tool, "input": input, "description": input["description"], "decision_reason": reason});
            match read("r", &request).ask {
                Ask::Permission { title, why, detail, lines, .. } => {
                    (title, why.unwrap_or_default(), detail, lines.len())
                }
                _ => panic!(),
            }
        };
        let run = |more: Value| {
            let mut input = json!({"command": "make", "description": "build it", "timeout": 60000});
            input.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            let (title, why, detail, _) = asked("Bash", input, Value::Null);
            assert_eq!(detail, "make");
            (title, why)
        };
        let plain = ("Run this command?".into(), "Build it".into());
        assert_eq!(run(json!({"dangerouslyDisableSandbox": false})), plain);
        assert_eq!(run(json!({"dangerouslyDisableSandbox": true})).0, "Run this command outside the sandbox?");
        let both = run(json!({"dangerouslyDisableSandbox": true, "run_in_background": true}));
        assert_eq!(both.0, "Run this command outside the sandbox in the background?");
        assert_eq!(run(json!({"as_user": "root"})).1, "Build it\nIt also sets as_user: \"root\"");

        let cell = json!({"notebook_path": "/nowhere/x.ipynb", "cell_id": "a", "new_source": "one\ntwo", "edit_mode": "insert"});
        let told = asked("NotebookEdit", cell, json!("it is outside the folder"));
        let expected = ("Add a cell to x.ipynb?", "It is outside the folder", "/nowhere/x.ipynb", 2);
        assert_eq!((told.0.as_str(), told.1.as_str(), told.2.as_str(), told.3), expected);
    }

    #[test]
    fn a_plan_is_a_question_of_its_own() {
        let plan = json!({"tool_name": "ExitPlanMode", "input": {"plan": "1. Look"}});
        assert_eq!(read("r", &plan).ask, Ask::Plan { id: "r".into(), text: "1. Look".into() });
    }
}

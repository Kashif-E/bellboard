use super::*;
use crate::protocol::{JobKind, Step, StepIcon};
use serde_json::json;

const RECORDINGS: [(&str, &str); 6] = [
    ("agents", include_str!("../tests/recordings/agents.txt")),
    ("allow", include_str!("../tests/recordings/allow.txt")),
    ("deny", include_str!("../tests/recordings/deny.txt")),
    ("ask", include_str!("../tests/recordings/ask.txt")),
    ("edit", include_str!("../tests/recordings/edit.txt")),
    ("stop", include_str!("../tests/recordings/stop.txt")),
];

fn recording(name: &str) -> impl Iterator<Item = (bool, Value)> {
    let text = RECORDINGS.iter().find(|(own, _)| *own == name).unwrap().1;
    text.lines().map(|line| (line.starts_with('>'), serde_json::from_str(&line[2..]).unwrap()))
}

/// Plays a recording as the engine would hear it, calling `look` after every line.
fn play(name: &str, mut look: impl FnMut(&mut Chat, &Value)) -> Chat {
    let mut chat = Chat::default();
    for (told, line) in recording(name) {
        if !told {
            chat.hear(&line);
        } else if line["type"] == "user" {
            chat.say(&text_of(&line["message"]["content"]), &[], true);
        }
        look(&mut chat, &line);
    }
    chat
}

fn live(name: &str) -> Chat {
    play(name, |_, _| {})
}

/// The same conversation the way a transcript has it.
fn written(name: &str) -> Vec<Value> {
    let keep = |line: &Value| matches!(line["type"].as_str(), Some("user" | "assistant"));
    // That something in the background is over is only said to Claude there, in tags.
    let notice = |line: Value| {
        let text = |key: &str| line[key].as_str().unwrap_or_default();
        if line["subtype"] != "task_notification" || line["owned_by_subagent"] == true {
            return line;
        }
        let words = format!(
            "<task-notification>\n<task-id>{}</task-id>\n<tool-use-id>{}</tool-use-id>\n<status>{}</status>\n<result>{}</result>\n</task-notification>",
            text("task_id"),
            text("tool_use_id"),
            text("status"),
            text("summary")
        );
        json!({"type": "user", "origin": {"kind": "task-notification"}, "message": {"role": "user", "content": words}})
    };
    recording(name)
        .map(|(told, line)| (told, notice(line)))
        .filter(|(told, line)| !told && keep(line))
        .map(|(_, mut line)| {
            let line_ = line.as_object_mut().unwrap();
            line_.remove("isReplay");
            if let Some(result) = line_.remove("tool_use_result") {
                line_.insert("toolUseResult".into(), result);
            }
            line
        })
        .collect()
}

fn you(text: &str) -> Item {
    Item::You { text: text.into(), files: vec![] }
}

fn say(text: &str) -> Item {
    Item::Say { text: text.into(), live: false }
}

fn note(text: &str) -> Item {
    Item::Note { text: text.into() }
}

fn steps_of(item: &Item) -> &[Step] {
    match item {
        Item::Steps { steps } => steps,
        other => panic!("not steps: {other:?}"),
    }
}

fn assistant(id: &str, content: Value) -> Value {
    json!({"type": "assistant", "message": {"id": id, "content": content}})
}

fn tool(id: &str, name: &str, input: Value) -> Value {
    assistant("m", json!([{"type": "tool_use", "id": id, "name": name, "input": input}]))
}

fn result(id: &str, content: &str, more: Value) -> Value {
    let block = json!({"type": "tool_result", "tool_use_id": id, "content": content});
    json!({"type": "user", "message": {"content": [block]}, "tool_use_result": more})
}

fn failed(id: &str, content: &str) -> Value {
    let block = json!({"type": "tool_result", "tool_use_id": id, "content": content, "is_error": true});
    json!({"type": "user", "message": {"content": [block]}, "tool_use_result": content})
}

fn person(text: &str) -> Value {
    json!({"type": "user", "message": {"role": "user", "content": text}})
}

fn read(lines: &[Value]) -> Chat {
    Chat::read(lines.iter().cloned(), false)
}

#[test]
fn a_command_that_was_allowed() {
    let chat = live("allow");
    assert_eq!(chat.items.len(), 3);
    assert!(matches!(&chat.items[0], Item::You { text, .. } if text.starts_with("Run exactly")));
    let steps = steps_of(&chat.items[1]);
    assert_eq!(steps.len(), 1);
    assert_eq!((steps[0].icon, steps[0].label.as_str()), (StepIcon::Run, "Create empty file made-by-spike.txt"));
    assert_eq!(
        (steps[0].lines.as_slice(), steps[0].running, steps[0].failed),
        (&["touch made-by-spike.txt".to_string()][..], false, false)
    );
    assert_eq!(chat.items[2], say("Done."));
    assert_eq!((chat.working(), chat.turns(), chat.ending()), (false, 1, Ending::Fine));
    assert_eq!((chat.headline().as_str(), chat.gist().as_str()), ("Done", "Done."));
}

#[test]
fn a_command_that_was_refused() {
    let chat = live("deny");
    let step = &steps_of(&chat.items[1])[0];
    assert_eq!((step.note.as_str(), step.failed, step.running), ("Not allowed", false, false));
    assert_eq!(chat.ending(), Ending::Refused);
    assert_eq!(chat.headline(), "The touch never.txt command was declined, so I didn't run it and made no changes");
    assert!(chat.gist().ends_with("What would you like me to do instead?"));
}

#[test]
fn a_question_and_its_answer_stay_in_the_conversation() {
    let chat = live("ask");
    let step = &steps_of(&chat.items[1])[0];
    assert_eq!(step.label, "Asked: Which colour do you want, red or blue?");
    assert_eq!(step.note, "Blue");
    assert_eq!(chat.items[2], say("You chose blue."));
}

#[test]
fn edits_are_counted_and_remembered() {
    let chat = live("edit");
    assert_eq!(chat.items.len(), 4);
    let steps = steps_of(&chat.items[2]);
    assert_eq!(steps.len(), 1, "a write and an edit of the same kind are one step");
    assert_eq!((steps[0].label.as_str(), steps[0].note.as_str()), ("Edited hello.txt", "+2 −1"));
    assert_eq!(steps[0].paths, ["/work/w-edit/hello.txt"]);
    let [file] = chat.edited() else { panic!("one file") };
    assert_eq!((&file.before, file.added, file.removed, file.hunks.len()), (&Before::Nothing, 2, 1, 2));
    assert_eq!(chat.files()[0].name, "hello.txt");
}

#[test]
fn an_interrupted_turn() {
    let chat = live("stop");
    let step = &steps_of(&chat.items[1])[0];
    assert_eq!((step.note.as_str(), step.failed, step.running), ("Stopped", false, false));
    assert_eq!(chat.items[2..], [note("Stopped")]);
    assert_eq!((chat.ending(), chat.working(), chat.runs_something()), (Ending::Stopped, false, false));
}

#[test]
fn a_transcript_reads_the_same_as_the_live_conversation() {
    for (name, _) in RECORDINGS {
        let (live, read) = (live(name), read(&written(name)));
        assert_eq!(read.items, live.items, "{name}");
        assert_eq!(read.ending(), live.ending(), "{name}");
        assert_eq!(read.edited, live.edited, "{name}");
        assert_eq!((read.working(), read.headline()), (false, live.headline()), "{name}");
    }
}

#[test]
fn the_window_can_follow_by_the_changes_alone() {
    for (name, _) in RECORDINGS {
        let mut seen: Vec<Item> = Vec::new();
        let chat = play(name, |chat, line| {
            if let Some((from, items)) = chat.take_changed() {
                assert!(from <= seen.len(), "{name}: a gap before {from}");
                seen.truncate(from);
                seen.extend(items);
            }
            assert_eq!(seen.len(), chat.len(), "{name} after {}", line["type"]);
        });
        assert_eq!(seen, chat.items, "{name}");
    }
}

#[test]
fn text_is_live_until_it_is_whole() {
    let mut chat = Chat::default();
    let event = |event: Value| json!({"type": "stream_event", "event": event, "parent_tool_use_id": null});
    let more =
        |text: &str| event(json!({"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}));
    chat.say("Go", &[], true);
    chat.hear(&json!({"type": "user", "isReplay": true, "message": {"content": [{"type": "text", "text": "Go"}]}}));
    chat.hear(&event(json!({"type": "message_start", "message": {"id": "m1"}})));
    chat.hear(&more("\n"));
    assert_eq!(chat.items.len(), 1);
    chat.hear(&more("\nOne **t"));
    chat.hear(&more("wo**"));
    assert_eq!(chat.items[1], Item::Say { text: "One **two**".into(), live: true });
    assert_eq!(chat.doing(), "Writing");
    chat.hear(&assistant("m1", json!([{"type": "text", "text": "One **two**."}])));
    assert_eq!(chat.items[1], say("One **two**."));
    chat.hear(&more("Three"));
    assert_eq!(chat.items[1], Item::Say { text: "One **two**.\n\nThree".into(), live: true });
    chat.hear(&assistant("m1", json!([{"type": "text", "text": "Three."}])));
    chat.hear(&assistant("m2", json!([{"type": "text", "text": "Another reply."}])));
    assert_eq!(chat.items[1..], [say("One **two**.\n\nThree."), say("Another reply.")]);
}

#[test]
fn half_written_text_is_kept_when_the_process_ends() {
    let mut chat = Chat::default();
    chat.say("Go", &[], true);
    chat.hear(&json!({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"text": "Half a"}}}));
    assert_eq!(chat.take_back(false), Some(("Go".into(), vec![])));
    chat.fail("Claude stopped by itself.", true);
    let problem = Item::Problem { text: "Claude stopped by itself.".into() };
    assert_eq!(chat.take_changed(), Some((0, vec![say("Half a"), problem])));
    assert_eq!(chat.undelivered().count(), 0);
    assert_eq!(chat.ending(), Ending::Problem("Claude stopped by itself.".into()));
}

#[test]
fn what_is_written_while_it_works_waits_at_the_end() {
    let mut chat = Chat::default();
    chat.say("First", &[], true);
    chat.hear(&json!({"type": "user", "isReplay": true, "message": {"content": "First"}}));
    chat.hear(&tool("t1", "Bash", json!({"command": "ls", "description": "List files"})));
    chat.say("Second", &["/a b.png".into()], true);
    assert_eq!(chat.doing(), "Listing files");
    chat.hear(&result("t1", "a\nb", json!({})));
    chat.hear(&assistant("m2", json!([{"type": "text", "text": "Two files."}])));
    let (_, items) = chat.take_changed().unwrap();
    let second = Item::You { text: "Second".into(), files: vec!["/a b.png".into()] };
    assert_eq!(items.last(), Some(&second));
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert!(chat.working(), "the second message still has to be read");
    let echo = json!({"type": "user", "isReplay": true, "message": {"content": "Second\n\n@\"/a b.png\""}});
    chat.hear(&echo);
    chat.hear(&assistant("m3", json!([{"type": "text", "text": "A picture."}])));
    assert_eq!(chat.items[3..], [second, say("A picture.")]);
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert!(!chat.working());
}

#[test]
fn a_command_that_is_not_echoed_still_takes_its_place() {
    let mut chat = Chat::default();
    chat.say("/context", &[], true);
    chat.hear(&json!({"type": "system", "subtype": "init"}));
    chat.hear(&assistant("m", json!([{"type": "text", "text": "Usage"}])));
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert_eq!(chat.items, [Item::You { text: "/context".into(), files: vec![] }, say("Usage")]);
    assert!(!chat.working());
    chat.say("/clear", &[], true);
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert!(!chat.working());
}

#[test]
fn words_instead_of_a_yes() {
    let mut chat = Chat::default();
    chat.hear(&tool("t1", "Bash", json!({"command": "rm x"})));
    let sent = chat.say_instead("t1", "Use the Trash", &[]);
    let answer = Chat::refusal(&sent);
    chat.hear(&failed("t1", &answer));
    let expected = Item::You { text: "Use the Trash".into(), files: vec![] };
    assert_eq!(&chat.items[1..], std::slice::from_ref(&expected));
    assert_eq!(chat.undelivered().count(), 0);
    assert_ne!(chat.ending(), Ending::Refused, "it was told what to do instead");
    let read = read(&[tool("t1", "Bash", json!({"command": "rm x"})), failed("t1", &answer)]);
    assert_eq!(read.items[1..], [expected]);
}

#[test]
fn a_plan_is_shown_once_it_was_answered() {
    let plan = json!({"plan": "1. Look\n2. Leap"});
    let mut chat = Chat::default();
    chat.hear(&tool("t1", "ExitPlanMode", plan.clone()));
    assert_eq!(chat.items, []);
    chat.hear(&result("t1", "User has approved your plan.", json!({})));
    assert_eq!(chat.items, [say("1. Look\n2. Leap"), note("You agreed to the plan")]);
    let refused = read(&[tool("t1", "ExitPlanMode", plan), failed("t1", NO)]);
    assert_eq!(refused.items[1..], [note("You said no to the plan")]);
}

#[test]
fn the_plan_comes_from_todos_or_from_tasks() {
    let todo =
        |text: &str, status: &str| json!({"content": text, "status": status, "activeForm": format!("Doing {text}")});
    let mut chat = Chat::default();
    chat.hear(&tool(
        "t1",
        "TodoWrite",
        json!({"todos": [todo("a", "completed"), todo("b", "in_progress"), todo("c", "pending")]}),
    ));
    let states: Vec<_> = chat.plan().iter().map(|step| step.state).collect();
    assert_eq!(states, [PlanState::Done, PlanState::Now, PlanState::Todo]);
    assert_eq!((chat.doing(), chat.items.len()), ("Doing b", 0));

    chat.hear(&tool("t2", "TaskCreate", json!({"subject": "Look"})));
    chat.hear(&result("t2", "", json!({"task": {"id": "7", "subject": "Look"}})));
    chat.hear(&tool("t3", "TaskCreate", json!({"subject": "Leap"})));
    chat.hear(&result("t3", "Task #8 created successfully: Leap", json!(null)));
    chat.hear(&tool("t4", "TaskUpdate", json!({"taskId": "8", "status": "in_progress"})));
    let step = |text: &str, state| PlanStep { text: text.into(), state };
    assert_eq!(chat.plan(), [step("Look", PlanState::Todo), step("Leap", PlanState::Now)]);
    chat.hear(&tool("t5", "TaskUpdate", json!({"taskId": "7", "status": "deleted"})));
    assert_eq!(chat.plan(), [step("Leap", PlanState::Now)]);
}

#[test]
fn neighbours_join_and_words_part_them() {
    let read_ = |id: &str, path: &str| tool(id, "Read", json!({"file_path": path}));
    let chat = read(&[
        read_("t1", "/a"),
        tool("t2", "Grep", json!({"pattern": "x"})),
        tool("t3", "TodoWrite", json!({"todos": []})),
        read_("t4", "/b"),
        tool("t5", "Bash", json!({"command": "make"})),
        tool("t6", "Bash", json!({"command": "make test"})),
        assistant("m2", json!([{"type": "text", "text": "Now this."}])),
        read_("t7", "/c"),
    ]);
    let labels: Vec<_> = steps_of(&chat.items[0]).iter().map(|step| step.label.as_str()).collect();
    assert_eq!(labels, ["Read 2 files", "Run a command", "Run a command"]);
    assert_eq!(steps_of(&chat.items[0])[0].id, "t1");
    assert_eq!(steps_of(&chat.items[2])[0].label, "Read c");
}

#[test]
fn the_last_command_decides_whether_it_failed() {
    let bash = |id: &str| tool(id, "Bash", json!({"command": "swift test"}));
    let long: Vec<String> = (1..=20).map(|n| format!("line {n}")).collect();
    let bad = failed("t1", &format!("Exit code 1\n{}", long.join("\n")));
    let chat = read(&[person("Go"), bash("t1"), bad.clone()]);
    let step = &steps_of(&chat.items[1])[0];
    assert_eq!((step.failed, step.note.as_str()), (true, "Failed"));
    assert_eq!((step.lines.len(), step.lines[1].as_str(), step.lines[12].as_str()), (13, "line 9", "line 20"));
    assert_eq!(chat.ending(), Ending::CommandFailed);
    assert_eq!(read(&[bash("t1"), bad.clone(), bash("t2"), result("t2", "ok", json!({}))]).ending(), Ending::Fine);
    assert_eq!(read(&[bash("t1"), bad, person("Never mind")]).ending(), Ending::Fine);
}

#[test]
fn the_machine_is_never_shown_as_the_person() {
    let nothing = |text: &str| assert_eq!(spoken(text), Spoken::Nothing, "{text}");
    nothing("<system-reminder>\nBe good\n</system-reminder>");
    nothing("<local-command-stdout>Set model</local-command-stdout>");
    nothing("<task-notification><task-id>x</task-id></task-notification>");
    nothing("  ");
    let words = |text: &str, expected: &str| assert_eq!(spoken(text), Spoken::Words(expected.into()), "{text}");
    words(
        "<command-message>review</command-message>\n<command-name>/review</command-name>\n<command-args>main.rs</command-args>",
        "/review main.rs",
    );
    words("<command-name>/clear</command-name>\n<command-args></command-args>", "/clear");
    words("<bash-input>ls</bash-input>", "! ls");
    words("<ide_opened_file>x</ide_opened_file>Fix it<system-reminder>y</system-reminder>", "Fix it");
    words("<div>is not closed, fix it", "<div>is not closed, fix it");
    assert_eq!(spoken("[Request interrupted by user]"), Spoken::Stopped);
}

#[test]
fn notes_from_claude_code_are_skipped_or_told_quietly() {
    let mut meta = person("Caveat");
    meta["isMeta"] = json!(true);
    let mut side = person("Helper's own task");
    side["isSidechain"] = json!(true);
    let mut summary = person("This session is being continued from a previous conversation");
    summary["isCompactSummary"] = json!(true);
    let mut helper = tool("t9", "Bash", json!({"command": "x"}));
    helper["parent_tool_use_id"] = json!("t1");
    let mut other = person("Message from another session");
    other["origin"] = json!({"kind": "task-notification"});
    let queued = json!({"type": "attachment", "attachment": {"type": "queued_command", "prompt": "And this", "commandMode": "prompt"}});
    let boundary = json!({"type": "system", "subtype": "compact_boundary"});
    let chat = read(&[person("Go"), meta, side, boundary, summary, helper, other, queued]);
    assert_eq!(chat.items, [you("Go"), note("Earlier messages were summed up"), you("And this")]);
}

#[test]
fn titles_the_person_gave_win() {
    let ai = |title: &str| json!({"type": "ai-title", "aiTitle": title});
    let chat = read(&[ai("Old"), ai("New")]);
    assert_eq!(chat.title(), Some("New"));
    let named = json!({"type": "custom-title", "customTitle": "Mine"});
    assert_eq!(read(&[ai("Old"), named, ai("New")]).title(), Some("Mine"));
}

#[test]
fn a_used_up_limit_is_said_once_and_plainly() {
    let mut chat = Chat::default();
    let text = "You've hit your weekly limit · resets Dec 28 at 9am";
    let mut line = assistant("m", json!([{"type": "text", "text": text}]));
    line["error"] = json!("rate_limit");
    chat.hear(&line);
    chat.hear(&json!({"type": "result", "subtype": "success", "is_error": true, "result": text}));
    let plain = "Claude’s weekly limit is used up. It starts again Dec 28 at 9am.";
    assert_eq!(chat.items, [Item::Problem { text: plain.into() }]);
    assert_eq!(chat.ending(), Ending::Problem(plain.into()));
}

#[test]
fn what_goes_on_after_the_turn_is_known() {
    let mut chat = Chat::default();
    chat.hear(&tool("t1", "Bash", json!({"command": "npm run dev", "run_in_background": true})));
    chat.hear(&json!({"type": "system", "subtype": "task_started", "task_id": "b1", "tool_use_id": "t1"}));
    chat.hear(&result("t1", "Command running in background with ID: b1", json!({"backgroundTaskId": "b1"})));
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert!(chat.runs_something() && !chat.working());
    assert_eq!(steps_of(&chat.items[0])[0].note, "In the background");
    chat.hear(&json!({"type": "system", "subtype": "task_notification", "task_id": "b1", "status": "completed"}));
    assert!(!chat.runs_something());
}

#[test]
fn what_a_transcript_left_running_is_over() {
    let lines = [
        tool("t1", "Bash", json!({"command": "npm run dev", "run_in_background": true})),
        result("t1", "Command running in background with ID: b1", json!({"backgroundTaskId": "b1"})),
    ];
    let chat = Chat::read(lines.into_iter(), false);
    assert!(!chat.runs_something());
    assert_eq!(steps_of(&chat.items[0])[0].note, "Stopped");
}

#[test]
fn work_in_the_background_has_a_name() {
    let start = |task: &str, call: &str, about: &str| json!({"type": "system", "subtype": "task_started", "task_id": task, "tool_use_id": call, "description": about});
    let end = |task: &str| json!({"type": "system", "subtype": "task_notification", "task_id": task});
    let mut chat = Chat::default();
    // Claude waits for this one, so it is part of the turn.
    chat.hear(&tool("t0", "Agent", json!({"description": "look around"})));
    chat.hear(&start("h", "t0", "look around"));
    assert_eq!(chat.background(), None);
    chat.hear(&result("t0", "Nothing.", json!({})));
    let input = json!({"command": "swift test\n", "description": "run every test", "run_in_background": true});
    chat.hear(&tool("t1", "Bash", input));
    chat.hear(&start("b1", "t1", ""));
    chat.hear(&result("t1", "", json!({"backgroundTaskId": "b1"})));
    assert_eq!(chat.background().as_deref(), Some("Run every test"), "also while the turn goes on");
    chat.hear(&tool("t2", "Bash", json!({"command": "npm run dev", "run_in_background": true})));
    chat.hear(&start("b2", "t2", ""));
    chat.hear(&result("t2", "", json!({"backgroundTaskId": "b2"})));
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert_eq!(chat.background().as_deref(), Some("Run every test and 1 more"));
    chat.hear(&end("b1"));
    assert_eq!(chat.background().as_deref(), Some("npm run dev"));
    chat.hear(&end("b2"));
    assert_eq!(chat.background(), None);
    chat.hear(&start("b3", "", "watch the build"));
    assert_eq!(chat.background().as_deref(), Some("Watch the build"));
    chat.hear(&start("b3", "", ""));
    assert_eq!(chat.background().as_deref(), Some("Work in the background"));
    chat.end();
    assert_eq!(chat.background(), None, "it ends with the process");
}

#[test]
fn a_transcript_that_was_cut_says_so() {
    let chat = Chat::read([person("Go")].into_iter(), true);
    assert_eq!(chat.items[0], note("Earlier messages are not shown"));
    assert!(begins(&person("Go")));
    assert!(!begins(&result("t", "x", json!({}))));
}

#[test]
fn a_message_that_was_taken_back_leaves_the_reason_until_the_next_one() {
    let mut chat = Chat::default();
    chat.say("Hello", &["/a b.png".into()], true);
    chat.say_instead("call", "Not so", &["/c".into()]);
    let files = vec!["/a b.png".to_string(), "/c".into()];
    assert_eq!(chat.take_back(false), Some(("Hello\n\nNot so".into(), files)));
    chat.fail("Claude was not found.", true);
    let problem = Item::Problem { text: "Claude was not found.".into() };
    assert_eq!((chat.len(), chat.working()), (1, false));
    assert_eq!(chat.take_changed(), Some((0, vec![problem.clone()])));
    chat.say("Hello", &[], false);
    assert_eq!(chat.deliver(), ["Hello"]);
    assert_eq!(chat.take_changed(), Some((0, vec![you("Hello")])));
    assert_eq!(chat.take_back(true), Some(("Hello".into(), vec![])));
    chat.fail("Claude was not found.", false);
    assert_eq!(chat.items, [problem]);
}

#[test]
fn only_what_the_last_process_was_given_comes_back_when_another_one_is_coming() {
    let mut chat = Chat::default();
    chat.say("Old", &[], true);
    chat.say("New", &[], false);
    assert_eq!(chat.take_back(true), Some(("Old".into(), vec![])));
    assert_eq!((chat.take_back(true), chat.deliver()), (None, vec!["New".to_string()]));
}

#[test]
fn an_echo_is_known_whatever_it_looks_like() {
    let echo = |text: &str| json!({"type": "user", "isReplay": true, "message": {"content": text}});
    for text in [
        "This session is being continued from a previous conversation",
        "<bash-stdout>41 passed</bash-stdout>",
        "<task-notification>\nx",
        "[Request interrupted by user]",
        "<system-reminder>mine</system-reminder>",
    ] {
        let mut chat = Chat::default();
        chat.say(text, &[], true);
        chat.say("And this", &[], true);
        chat.hear(&echo(text));
        assert_eq!((chat.items.as_slice(), chat.undelivered().count()), (&[you(text)][..], 1), "{text}");
        chat.hear(&echo("And this"));
        chat.hear(&json!({"type": "result", "is_error": false}));
        assert!(!chat.working(), "{text}");

        let mut chat = Chat::default();
        chat.say(text, &[], true);
        chat.say("And this", &[], true);
        chat.hear(&echo(&format!("{text}\nAnd this")));
        assert_eq!(chat.items, [you(text), you("And this")], "both came back as one");
    }
    // What Claude Code says itself is not taken for an echo because a short message is in it.
    let mut chat = Chat::default();
    chat.say("x", &[], true);
    chat.hear(&echo("<task-notification>x</task-notification>"));
    assert_eq!((chat.items.len(), chat.undelivered().count()), (0, 1));
}

#[test]
fn an_answer_does_not_wait_past_the_end_of_the_turn() {
    let mut chat = Chat::default();
    chat.say_instead("call", "Something else", &[]);
    chat.hear(&json!({"type": "result", "subtype": "success", "is_error": false}));
    assert!(!chat.working());
}

#[test]
fn agents_and_a_workflow_are_followed_to_their_end() {
    let mut seen: Vec<String> = Vec::new();
    let chat = play("agents", |chat, _| {
        chat.stamp(1);
        let state = |job: &Job| format!("{} {:?}: {}", job.name, job.state, job.line);
        let now = chat.work().iter().map(state).collect::<Vec<_>>().join(" | ");
        if seen.last() != Some(&now) {
            seen.push(now);
        }
    });
    let told = |words: &str| assert!(seen.iter().any(|now| now.contains(words)), "{words} is not in {seen:#?}");
    told("Count the words in notes Running: Reading notes.md | Look at b.txt Running: ");
    told("Look at b.txt Running: Pause for 12 seconds | Check both files Running: Read, 1 of 2 done");
    told("Check both files Running: Judge, 0 of 1 done");

    let work = chat.work();
    let kinds: Vec<JobKind> = work.iter().map(|job| job.kind).collect();
    assert_eq!(kinds, [JobKind::Agent, JobKind::Agent, JobKind::Workflow]);
    assert!(work.iter().all(|job| job.state == JobState::Done && job.until.is_some()) && !chat.runs_something());
    assert_eq!(work[0].line, "notes.md has 1 word: \"Tide\", which is the only line in the file (a heading)…");
    assert_eq!(work[2].line, "3 agents");

    // Its steps tell the same, in Claude's words and without what is only meant for Claude.
    let steps: Vec<&Step> =
        chat.items.iter().filter(|item| matches!(item, Item::Steps { .. })).flat_map(steps_of).collect();
    let labels: Vec<(&str, &str)> = steps.iter().map(|step| (step.label.as_str(), step.note.as_str())).collect();
    assert_eq!(labels, [("Count the words in notes", ""), ("Look at b.txt", ""), ("Check both files", "")]);
    assert_eq!(steps[0].lines.len(), 1, "{:?}", steps[0].lines);
    assert!(steps[0].lines[0].starts_with("`notes.md` has") && steps[1].lines[0].starts_with("`b.txt` contains"));
}

#[test]
fn what_is_over_is_shown_until_the_person_writes_again() {
    let start = |task: &str| json!({"type": "system", "subtype": "task_started", "task_id": task, "task_type": "local_agent", "description": task});
    let mut chat = Chat::default();
    chat.say("Look", &[], true);
    chat.hear(&json!({"type": "user", "isReplay": true, "message": {"content": "Look"}}));
    chat.hear(&start("one"));
    chat.hear(&start("two"));
    chat.hear(&json!({"type": "system", "subtype": "task_notification", "task_id": "one", "status": "completed"}));
    chat.hear(&json!({"type": "result", "is_error": false}));
    assert_eq!(chat.work().len(), 2);
    chat.say("And now?", &[], true);
    assert_eq!(chat.work().len(), 2, "Claude has not read it yet");
    chat.hear(&json!({"type": "user", "isReplay": true, "message": {"content": "And now?"}}));
    assert_eq!(chat.work().iter().map(|job| job.name.as_str()).collect::<Vec<_>>(), ["Two"]);
}

#[test]
fn work_ends_with_its_process() {
    let mut chat = Chat::default();
    chat.hear(&tool("t1", "Agent", json!({"description": "look around", "run_in_background": true})));
    chat.hear(&json!({"type": "system", "subtype": "task_started", "task_id": "a", "tool_use_id": "t1", "task_type": "local_agent", "description": "look around"}));
    chat.hear(&result("t1", "Started", json!({"isAsync": true})));
    chat.end();
    assert!(!chat.runs_something());
    assert_eq!(chat.work()[0].state, JobState::Stopped);
    assert_eq!(steps_of(&chat.items[0])[0].note, "Stopped");
}

#[test]
fn a_transcript_knows_how_background_work_ended() {
    let note = |call: &str, status: &str| {
        format!(
            "<task-notification>\n<tool-use-id>{call}</tool-use-id>\n<status>{status}</status>\n<result>All clear.</result>\n</task-notification>"
        )
    };
    let lines = vec![
        tool("t1", "Agent", json!({"description": "look around"})),
        result("t1", "Started", json!({"isAsync": true})),
        tool("t2", "Bash", json!({"command": "npm test", "description": "test it"})),
        result("t2", "Started", json!({"backgroundTaskId": "b"})),
        json!({"type": "user", "origin": {"kind": "task-notification"}, "message": {"content": note("t1", "completed")}}),
        json!({"type": "attachment", "attachment": {"type": "queued_command", "commandMode": "task-notification", "prompt": note("t2", "failed")}}),
    ];
    let chat = Chat::read(lines.into_iter(), false);
    let steps: Vec<&Step> = chat.items.iter().flat_map(steps_of).collect();
    let told: Vec<(&str, bool, &[String])> =
        steps.iter().map(|step| (step.note.as_str(), step.failed, step.lines.as_slice())).collect();
    assert_eq!(told[0], ("", false, &["All clear.".to_string()][..]));
    assert_eq!((told[1].0, told[1].1), ("Failed", true));
}

#[test]
fn a_workflow_is_named_by_what_it_is_for() {
    let named = |input: Value| {
        let mut chat = Chat::default();
        chat.hear(&tool("t", "Workflow", input));
        let step = steps_of(&chat.items[0])[0].clone();
        (step.label, step.lines, chat.doing().to_string())
    };
    let script =
        "export const meta = {\n  name: 'check-files',\n  description: 'Check that it\\'s right',\n}\nawait agent('x')";
    assert_eq!(
        named(json!({"script": script})),
        ("Check that it's right".into(), vec![], "Checking that it's right".into())
    );
    assert_eq!(named(json!({"script": "const meta = {name: `é tests`}"})).0, "É tests");
    assert_eq!(named(json!({"name": "review-changes"})).0, "Review changes");
    assert_eq!(named(json!({"scriptPath": "/work/a/slow-check.js"})).0, "Slow check");
    assert_eq!(named(json!({"script": "nothing here"})).0, "Run a workflow");
}

//! The whole engine against a pretend `claude`.

mod world;

use bellboard_engine::protocol::*;
use serde_json::{Value, json};
use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::time::{Duration, Instant};
use world::{World, said, you};

const SECOND: Duration = Duration::from_secs(1);

fn bash(command: &str) -> String {
    json!({
        "tool_name": "Bash",
        "tool_use_id": format!("call-{command}"),
        "input": {"command": command},
        "permission_suggestions": [{
            "type": "addRules", "behavior": "allow", "destination": "localSettings",
            "rules": [{"toolName": "Bash", "ruleContent": format!("{command}:*")}]
        }]
    })
    .to_string()
}

fn problem(items: &[Item]) -> Option<&str> {
    match items.last() {
        Some(Item::Problem { text }) => Some(text),
        _ => None,
    }
}

// Recordings of the real thing. The pretend Claude checks every word it is told against them.

#[test]
fn a_command_is_allowed() {
    let (mut world, folder) = World::ready("tide-tables");
    world.play(&folder, &[include_str!("recordings/allow.txt")]);
    let text = "Run exactly this shell command and nothing else, then say done: touch made-by-spike.txt";
    let id = world.open(&folder, Some(text));
    world.until_state(&id, State::Asking);
    let session = world.session(&id);
    assert_eq!((session.name.as_str(), session.line.as_str()), ("tide-tables", "Needs your OK"));
    assert!(matches!(&session.ask, Some(Ask::Permission { detail, .. }) if detail == "touch made-by-spike.txt"));
    assert_eq!(world.items(&id)[0], you(text));

    world.answer(&id, Reply::Allow);
    world.until_state(&id, State::Ready);
    let session = world.session(&id);
    assert!(session.ask.is_none() && session.unread && session.seen < world.items(&id).len(), "{session:?}");
    assert_eq!(world.starts(), ["--session-id"]);
    let states: Vec<State> = world.history[&id].iter().map(|(state, _)| *state).collect();
    for state in [State::Starting, State::Working, State::Asking, State::Ready] {
        assert!(states.contains(&state), "{states:?}");
    }
    world.send(Command::Seen { id: id.clone() });
    world.until("seen", |world| !world.session(&id).unread && world.session(&id).seen == world.items(&id).len());
}

#[test]
fn a_command_is_refused() {
    let (mut world, folder) = World::ready("a");
    let script = include_str!("recordings/deny.txt");
    world.play(&folder, &[script]);
    let id = world.open(&folder, Some(&asked_for(script)));
    world.until_state(&id, State::Asking);
    world.answer(&id, Reply::Deny { words: None });
    world.until_state(&id, State::Stopped);
    assert_eq!(world.session(&id).line, "You said no");
}

/// What the person writes in a recording.
fn asked_for(script: &str) -> String {
    let lines = script.lines().filter_map(|line| serde_json::from_str::<Value>(line.strip_prefix("> ")?).ok());
    let mut texts = lines.filter_map(|line| line["message"]["content"][0]["text"].as_str().map(String::from));
    texts.next().unwrap()
}

#[test]
fn files_are_written_and_changed() {
    let (mut world, folder) = World::ready("a");
    let script = include_str!("recordings/edit.txt");
    world.play(&folder, &[script]);
    let id = world.open(&folder, Some(&asked_for(script)));
    let asks = |title: &'static str| {
        let id = id.clone();
        move |world: &World| {
            matches!(&world.sessions.get(&id).and_then(|session| session.ask.clone()),
            Some(Ask::Permission { title: asked, .. }) if asked == title)
        }
    };
    world.until("the first request", asks("Create hello.txt?"));
    world.answer(&id, Reply::Allow);
    world.until("the second request", |world| {
        matches!(&world.session(&id).ask, Some(Ask::Permission { detail, lines, .. })
            if detail.ends_with("hello.txt") && lines.len() == 2)
    });
    fs::write(folder.join("hello.txt"), "bye\n").unwrap();
    world.answer(&id, Reply::Allow);
    world.until_state(&id, State::Ready);
    world.until("the files", |world| !world.session(&id).files.is_empty());
    assert_eq!(world.session(&id).files[0].name, "hello.txt");
    world.send(Command::Changes { id: id.clone() });
    world.until("the changes", |world| world.changes.is_some());
    let change = &world.changes.as_ref().unwrap()[0];
    assert_eq!((change.added, change.removed), (1, 0));
    assert_eq!(change.lines[0], Line { mark: Mark::Added, number: 1, text: "bye".into() });
}

#[test]
fn a_question_is_answered() {
    let (mut world, folder) = World::ready("a");
    let script = include_str!("recordings/ask.txt");
    world.play(&folder, &[script]);
    let id = world.open(&folder, Some(&asked_for(script)));
    world.until_state(&id, State::Asking);
    assert_eq!(world.session(&id).line, "Has a question");
    world.answer(&id, Reply::Choose { answers: vec![vec!["Blue".into()]] });
    world.until_state(&id, State::Ready);
    assert_eq!(world.session(&id).gist, "You chose blue.");
}

#[test]
fn a_turn_is_stopped() {
    let (mut world, folder) = World::ready("a");
    let script = include_str!("recordings/stop.txt").to_string() + "hear\nreply Still here.";
    world.play(&folder, &[&script]);
    let id = world.open(&folder, Some(&asked_for(&script)));
    world.until("the command", |world| world.items(&id).iter().any(|item| matches!(item, Item::Steps { .. })));
    world.send(Command::Stop { id: id.clone() });
    world.until_state(&id, State::Stopped);
    world.until("the note", |world| world.items(&id).last() == Some(&Item::Note { text: "Stopped".into() }));
    world.wait(SECOND / 2);
    let session = world.session(&id);
    assert_eq!((session.state, session.unread), (State::Stopped, false));
    // The same process goes on.
    world.say(&id, "And now?");
    world.until_state(&id, State::Ready);
    assert_eq!((world.items(&id).last(), world.starts().len()), (Some(&said("Still here.")), 1));
}

// Written by hand

#[test]
fn always_sends_the_rule_along() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &[&format!("hear\nask r1 {}\nanswered\nreply Done.", bash("npm test"))]);
    let id = world.open(&folder, Some("Test it"));
    world.until_state(&id, State::Asking);
    assert!(
        matches!(&world.session(&id).ask, Some(Ask::Permission { always: Some(always), .. }) if always == "Always allow commands that start with `npm test`")
    );
    world.answer(&id, Reply::Always);
    world.until_state(&id, State::Ready);
    let answer = &world.answers()[0];
    assert_eq!(answer["behavior"], "allow");
    assert_eq!(answer["updatedPermissions"][0]["rules"][0]["ruleContent"], "npm test:*");
}

#[test]
fn words_instead_of_a_yes_reach_claude() {
    let (mut world, folder) = World::ready("a");
    let script =
        format!("hear\nask r1 {}\nanswered\nask r2 {}\nanswered\nreply Fine.", bash("deploy"), bash("deploy2"));
    world.play(&folder, &[&script]);
    let id = world.open(&folder, Some("Ship it"));
    world.until_state(&id, State::Asking);
    world.answer(&id, Reply::Deny { words: Some("Use staging".into()) });
    world.until(
        "the next request",
        |world| matches!(&world.session(&id).ask, Some(Ask::Permission { id, .. }) if id == "r2"),
    );
    // Writing in the ordinary field while it waits means the same.
    world.say(&id, "Not that one either");
    world.until("the end", |world| world.items(&id).last() == Some(&said("Fine.")));
    let messages: Vec<Value> = world.answers().iter().map(|answer| answer["message"].clone()).collect();
    assert_eq!(messages[0], "The person said no and wrote: Use staging");
    assert_eq!(messages[1], "The person said no and wrote: Not that one either");
}

#[test]
fn two_requests_wait_in_line_and_one_is_withdrawn() {
    let (mut world, folder) = World::ready("a");
    let cancel = json!({"type": "control_cancel_request", "request_id": "r3"});
    let asks: String = [1, 2, 3].map(|n| format!("ask r{n} {}\n", bash(&format!("step{n}")))).concat();
    world.play(&folder, &[&format!("hear\n{asks}answered\nanswered\n< {cancel}\nreply Both done.")]);
    let id = world.open(&folder, Some("Go"));
    let asked = |world: &World, id: &str| match world.sessions.get(id).and_then(|session| session.ask.clone()) {
        Some(Ask::Permission { detail, .. }) => detail,
        _ => String::new(),
    };
    world.until("the first", |world| asked(world, &id) == "step1");
    world.answer(&id, Reply::Allow);
    world.until("the second", |world| asked(world, &id) == "step2");
    world.answer(&id, Reply::Deny { words: None });
    world.until_state(&id, State::Stopped);
    assert!(world.session(&id).ask.is_none());
    let answers: Vec<Value> = world.answers().iter().map(|answer| answer["behavior"].clone()).collect();
    assert_eq!(answers, ["allow", "deny"]);
}

#[test]
fn a_plan_is_agreed_to() {
    let (mut world, folder) = World::ready("a");
    let plan = json!({"tool_name": "ExitPlanMode", "tool_use_id": "p", "input": {"plan": "1. Look\n2. Leap"}});
    world.play(&folder, &[&format!("hear\nask r1 {plan}\nanswered\nreply Leapt.")]);
    let id = world.open(&folder, Some("Plan it"));
    world.until_state(&id, State::Asking);
    let session = world.session(&id);
    assert_eq!(session.line, "Has a plan");
    assert_eq!(session.ask, Some(Ask::Plan { id: "r1".into(), text: "1. Look\n2. Leap".into() }));
    world.answer(&id, Reply::Allow);
    world.until_state(&id, State::Ready);
    assert_eq!(world.answers()[0]["updatedInput"]["plan"], "1. Look\n2. Leap");
}

#[test]
fn a_message_can_be_written_while_claude_works() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nsleep 1.5\nhear\nreply Both."]);
    let id = world.open(&folder, Some("One"));
    world.until_state(&id, State::Working);
    world.say(&id, "Two");
    world.until("it on the page", |world| world.items(&id).contains(&you("Two")));
    assert_eq!(world.session(&id).state, State::Working);
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("One"), you("Two"), said("Both.")]);
    assert_eq!(world.words(), ["One", "Two"]);
}

#[test]
fn a_crash_says_so_and_writing_goes_on() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nstderr out of memory\nexit 9", "hear\nreply Back."]);
    let id = world.open(&folder, Some("Work"));
    world.until_state(&id, State::Failed);
    let text = "Claude stopped by itself. Write to go on. It said: “out of memory”";
    assert_eq!(problem(world.items(&id)), Some(text));
    assert!(world.session(&id).unread);
    world.say(&id, "Go on");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id).last(), Some(&said("Back.")));
    assert_eq!(
        (world.starts(), world.words()),
        (vec!["--session-id".into(), "--resume".into()], vec!["Work".into(), "Go on".into()])
    );
}

#[test]
fn a_message_that_was_not_taken_up_comes_back() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["exit 1", "hear\nreply Got it."]);
    let id = world.open(&folder, Some("First"));
    world.until_state(&id, State::Failed);
    world.until("the message", |world| !world.back.is_empty());
    assert_eq!(world.back, [(id.clone(), "First".into(), vec![])]);
    let words = "Claude stopped by itself. Write to go on. Your message is back in the box.";
    assert_eq!(world.items(&id), [Item::Problem { text: words.into() }]);
    world.say(&id, "Second");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("Second"), said("Got it.")]);
    assert_eq!(world.words(), ["Second"]);
}

#[test]
fn several_messages_come_back_as_one() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nsleep 1.5\nexit 9"]);
    let id = world.open(&folder, Some("Work"));
    world.until_state(&id, State::Working);
    world.send(Command::Say { id: id.clone(), text: "Two".into(), files: vec!["/a b.png".into()] });
    world.say(&id, "Three");
    world.until_state(&id, State::Failed);
    world.until("the messages", |world| !world.back.is_empty());
    assert_eq!(world.back, [(id.clone(), "Two\n\nThree".into(), vec!["/a b.png".into()])]);
    assert_eq!((world.items(&id).len(), &world.items(&id)[0]), (2, &you("Work")));
}

#[test]
fn a_message_that_was_stopped_before_claude_was_ready_comes_back() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["sleep 20", "hear\nreply Kept."]);
    let id = world.open(&folder, Some("Delete it"));
    world.until("a start", |world| world.starts().len() == 1);
    world.send(Command::Stop { id: id.clone() });
    world.until("the message", |world| world.came_back() == ["Delete it"]);
    world.until_state(&id, State::Stopped);
    // Writing the next one before the first process is gone changes nothing.
    world.say(&id, "Keep it");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("Keep it"), said("Kept.")]);
    assert_eq!((world.words(), world.back.len()), (vec!["Keep it".into()], 1));
}

#[test]
fn a_correction_written_at_once_goes_alone() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["sleep 20", "hear\nreply Kept."]);
    let id = world.open(&folder, Some("Delete it"));
    world.until("a start", |world| world.starts().len() == 1);
    world.send(Command::Stop { id: id.clone() });
    world.say(&id, "Keep it");
    world.until_state(&id, State::Ready);
    assert_eq!((world.words(), world.came_back()), (vec!["Keep it".into()], vec!["Delete it"]));
}

#[test]
fn a_message_for_a_conversation_that_is_open_elsewhere_comes_back() {
    let mut world = World::new();
    world.settings.quiet = SECOND / 10;
    let folder = world.folder("a", true);
    world.start();
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.until("the process to end", |world| world.left().is_empty());
    let mut other = std::process::Command::new("/bin/sleep").arg("60").spawn().unwrap();
    let live = json!({"pid": other.id(), "sessionId": id, "cwd": folder, "status": "idle"});
    fs::create_dir_all(world.settings.config.join("sessions")).unwrap();
    fs::write(world.settings.config.join("sessions/1.json"), live.to_string()).unwrap();
    world.say(&id, "Delete the old migration");
    world.until_state(&id, State::Failed);
    let told = problem(world.items(&id)).unwrap();
    assert!(told.ends_with("Close it there first. Your message is back in the box."), "{told}");
    world.until("the message", |world| world.came_back() == ["Delete the old migration"]);
    other.kill().unwrap();
    other.wait().unwrap();
    world.say(&id, "Delete the old migration");
    world.until("the answer", |world| world.items(&id).len() == 4);
    assert_eq!(world.words(), ["Hi", "Delete the old migration"]);
}

#[test]
fn a_message_the_app_was_closed_on_comes_back_and_is_never_sent_by_itself() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["sleep 20"]);
    let id = world.open(&folder, Some("Too late"));
    world.until("a start", |world| world.starts().len() == 1);
    world.stop();
    assert!(world.back.is_empty(), "nobody is there to take it");
    world.start();
    world.until("the message", |world| world.came_back() == ["Too late"]);
    world.send(Command::Warm { id: id.clone() });
    world.until_state(&id, State::Ready);
    world.wait(SECOND / 2);
    assert_eq!((world.words(), world.items(&id).len()), (vec![], 0));
    // It comes back once.
    world.stop();
    world.start();
    world.wait(SECOND / 2);
    assert_eq!(world.back.len(), 1);
}

#[test]
fn a_message_waits_while_the_folder_is_asked_about_also_after_a_new_start() {
    let mut world = World::new();
    let folder = world.folder("new", false);
    world.start();
    let id = world.open(&folder, Some("Hello"));
    world.until_state(&id, State::Asking);
    world.stop();
    world.start();
    world.until_state(&id, State::Asking);
    world.until("it on the page", |world| world.items(&id) == [you("Hello")]);
    world.answer(&id, Reply::Allow);
    world.until_state(&id, State::Ready);
    assert_eq!((world.words(), world.back.len()), (vec!["Hello".into()], 0));
}

#[test]
fn a_message_in_a_closed_session_comes_back_with_it() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["sleep 20"]);
    let id = world.open(&folder, Some("Never sent"));
    world.until("a start", |world| world.starts().len() == 1);
    world.send(Command::Close { id: id.clone() });
    world.until("the end", |world| world.closed == [id.clone()] && world.left().is_empty());
    world.items.clear();
    let path = folder.to_string_lossy().into_owned();
    world.send(Command::Open { id: id.clone(), folder: path, resume: true, copy: false, say: None, mode: None });
    world.until("the message", |world| world.came_back() == ["Never sent"]);
    world.send(Command::Warm { id: id.clone() });
    world.until_state(&id, State::Ready);
    assert_eq!(world.words(), [""; 0]);
}

#[test]
fn claude_is_not_installed() {
    let (mut world, folder) = World::ready("a");
    fs::rename(world.root.join("bin/claude"), world.root.join("bin/away")).unwrap();
    let id = world.open(&folder, Some("Hello"));
    world.until_state(&id, State::Failed);
    assert_eq!(
        problem(world.items(&id)),
        Some("Claude Code was not found. Install it first. Your message is back in the box.")
    );
    world.until("the message", |world| world.came_back() == ["Hello"]);
    fs::rename(world.root.join("bin/away"), world.root.join("bin/claude")).unwrap();
    world.say(&id, "Now?");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("Now?"), said("Hello.")]);
    assert_eq!(world.words(), ["Now?"]);
}

#[test]
fn a_chatty_shell_does_not_get_in_the_way() {
    let mut world = World::new();
    let start = fs::read_to_string(world.root.join("zsh/.zshrc")).unwrap();
    // It greets, it asks something, and it writes what looks like a message.
    let chatty = "echo Welcome back\necho '{\"type\":\"result\"}'\necho oh no >&2\nread -t 5 answer\n";
    fs::write(world.root.join("zsh/.zshrc"), chatty.to_string() + &start).unwrap();
    let folder = world.folder("a", true);
    world.play(&folder, &["print not json\nhear\nreply Clear."]);
    world.start();
    let id = world.open(&folder, Some("Hello"));
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("Hello"), said("Clear.")]);
    assert_eq!(world.words(), ["Hello"]);
}

#[test]
fn nothing_starts_in_a_folder_that_is_not_trusted() {
    let mut world = World::new();
    let folder = world.folder("new", false);
    world.start();
    let id = world.open(&folder, None);
    world.until_state(&id, State::Asking);
    let path = folder.to_string_lossy().into_owned();
    assert!(matches!(&world.session(&id).ask, Some(Ask::Trust { folder, .. }) if *folder == path));
    world.say(&id, "Hello");
    world.wait(SECOND / 2);
    assert_eq!(world.session(&id).state, State::Asking);
    world.answer(&id, Reply::Deny { words: None });
    world.until_state(&id, State::Stopped);
    world.until("the message", |world| world.came_back() == ["Hello"]);
    world.send(Command::Warm { id: id.clone() });
    world.wait(SECOND / 2);
    assert_eq!((world.session(&id).state, world.told().len()), (State::Stopped, 0));

    // Writing again asks again.
    world.say(&id, "Please");
    world.until_state(&id, State::Asking);
    world.play(&folder, &["hear\nreply Thanks."]);
    world.answer(&id, Reply::Allow);
    world.until_state(&id, State::Ready);
    assert_eq!(world.words(), ["Please"]);
    assert!(!world.settings.trust.exists(), "Claude's own file is only read");

    // It is remembered.
    world.stop();
    world.start();
    let second = world.open(&folder, Some("Again"));
    world.until_state(&second, State::Ready);
    assert_eq!(world.session(&second).name, "new 2");
}

#[test]
fn a_quiet_session_sleeps_and_wakes_without_losing_anything() {
    let mut world = World::new();
    world.settings.quiet = SECOND;
    let folder = world.folder("a", true);
    world.play(&folder, &["hear\ntitle Say hello\nreply Good morning.", "hear\nreply Good evening."]);
    world.start();
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.until("its title", |world| world.session(&id).title.as_deref() == Some("Say hello"));
    world.until_state(&id, State::Asleep);
    assert_eq!(world.session(&id).line, "Good morning");
    world.until("the process to end", |world| world.left().is_empty());
    world.say(&id, "Still there?");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you("Hi"), said("Good morning."), you("Still there?"), said("Good evening.")]);
    assert_eq!(world.starts(), ["--session-id", "--resume"]);
}

#[test]
fn messages_written_in_the_moment_of_falling_asleep_arrive_once() {
    let mut world = World::new();
    world.settings.quiet = SECOND / 20;
    let folder = world.folder("a", true);
    world.start();
    let id = world.open(&folder, None);
    let mut expected = Vec::new();
    for n in 0..14 {
        expected.push(format!("Message {n}"));
        world.say(&id, &expected[n]);
        world.until("an answer", |world| {
            world.items(&id).len() == 2 * (n + 1) && world.items(&id).last() == Some(&said("Hello."))
        });
        // From just before the end to just after it.
        world.wait(Duration::from_millis(40 + 4 * n as u64));
    }
    assert_eq!(world.words(), expected);
    assert!(world.starts().len() > 3, "it did fall asleep in between");
}

#[test]
fn work_in_the_background_keeps_a_session_awake() {
    let mut world = World::new();
    world.settings.quiet = SECOND / 2;
    let folder = world.folder("a", true);
    let started = json!({"type": "system", "subtype": "task_started", "task_id": "t", "tool_use_id": "c", "is_backgrounded": true, "task_type": "local_bash"});
    let ended = json!({"type": "system", "subtype": "task_notification", "task_id": "t", "tool_use_id": "c", "status": "completed"});
    world.play(&folder, &[&format!("hear\n< {started}\nreply Started.\nsleep 2.5\n< {ended}")]);
    world.start();
    let id = world.open(&folder, Some("Serve"));
    world.until_state(&id, State::Ready);
    world.wait(SECOND * 3 / 2);
    assert_eq!(world.session(&id).state, State::Ready);
    world.until_state(&id, State::Asleep);
}

#[test]
fn claudes_own_screen_there_and_back() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nreply Hello.", "hear\nreply Welcome back."]);
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    let screen = |on: bool| Command::Terminal { id: id.clone(), on, dark: true, columns: 60, lines: 12 };
    world.send(screen(true));
    let shows = |text: &'static str| {
        move |world: &World| {
            let rows = world.screen.iter().flat_map(|screen| screen.rows.iter().flatten());
            rows.map(|run| run.text.as_str()).collect::<String>().contains(text)
        }
    };
    world.until("the screen", shows("Own screen"));
    assert!(world.session(&id).terminal);
    assert_eq!(world.starts(), ["--session-id", "--resume"]);
    world.send(Command::Type { id: id.clone(), text: "typed".into(), paste: false });
    world.send(Command::Key {
        id: id.clone(),
        key: "enter".into(),
        shift: false,
        control: false,
        option: false,
        command: false,
    });
    world.until_state(&id, State::Working);
    world.until("the answer", shows("Answer to typed"));
    world.until_state(&id, State::Ready);
    world.say(&id, "Said from the field");
    world.until("the other answer", shows("Answer to Said from the field"));
    world.send(Command::Mouse {
        id: id.clone(),
        act: MouseAct::Press,
        column: 0,
        line: 0,
        clicks: 2,
        shift: false,
        option: false,
        control: false,
    });
    world.send(Command::Copy { id: id.clone() });
    world.until("the copied word", |world| world.copied.as_deref() == Some("Own"));

    world.send(screen(false));
    let start = Instant::now();
    world.until("the conversation", |world| {
        !world.session(&id).terminal && world.items(&id).last() == Some(&said("You typed Said from the field"))
    });
    assert!(start.elapsed() < SECOND * 2, "{:?}", start.elapsed());
    assert_eq!(world.items(&id)[..4], [you("Hi"), said("Hello."), you("typed"), said("You typed typed")]);
    world.say(&id, "Back");
    world.until("the last answer", |world| world.items(&id).last() == Some(&said("Welcome back.")));
}

#[test]
fn words_for_a_screen_that_is_not_there_yet_come_back() {
    let (mut world, folder) = World::ready("a");
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.send(Command::Terminal { id: id.clone(), on: true, dark: true, columns: 60, lines: 12 });
    world.say(&id, "Too soon");
    world.until("the message", |world| world.came_back() == ["Too soon"]);
}

#[test]
fn a_new_session_can_begin_on_its_own_screen_and_a_broken_one_says_why() {
    let (mut world, folder) = World::ready("a");
    let id = world.open(&folder, None);
    world.until("it", |world| world.sessions.contains_key(&id));
    let screen = Command::Terminal { id: id.clone(), on: true, dark: false, columns: 60, lines: 12 };
    world.send(screen.clone());
    world.until("the screen", |world| world.screen.is_some() && world.session(&id).state == State::Ready);
    assert_eq!(world.starts().last().unwrap(), "--session-id");

    let broken = world.folder("b", true);
    fs::write(broken.join(".broken"), "").unwrap();
    let id = world.open(&broken, None);
    world.send(Command::Terminal { id: id.clone(), on: true, dark: false, columns: 60, lines: 12 });
    world.until("the reason", |world| world.troubles.iter().any(|words| words.contains("This screen is broken")));
    world.until("the conversation", |world| !world.session(&id).terminal);
}

#[test]
fn the_own_screen_waits_for_a_busy_claude() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nsleep 1\nreply Done."]);
    let id = world.open(&folder, Some("Work"));
    world.until_state(&id, State::Working);
    world.send(Command::Terminal { id: id.clone(), on: true, dark: false, columns: 60, lines: 12 });
    world.until("the reason", |world| world.troubles.len() == 1);
    assert!(world.troubles[0].starts_with("Claude is working."));
    assert!(!world.session(&id).terminal);
    world.until_state(&id, State::Ready);
}

#[test]
fn stopping_leaves_nothing_behind() {
    let mut world = World::new();
    let mut ids = Vec::new();
    for (name, script) in
        [("a", "hear\nchild\nsleep 60"), ("b", "hear\nchild\nreply Idle."), ("c", "hear\nchild\nstubborn")]
    {
        let folder = world.folder(name, true);
        world.play(&folder, &[script]);
        ids.push((name, folder));
    }
    let own = world.folder("d", true);
    world.start();
    for (_, folder) in &ids {
        world.open(folder, Some("Go"));
    }
    let id = world.open(&own, None);
    world.send(Command::Terminal { id, on: true, dark: false, columns: 80, lines: 24 });
    world.until("everything to run", |world| {
        world.told().iter().filter(|told| told.get("child").is_some()).count() == 3 && world.screen.is_some()
    });
    assert!(world.left().len() >= 7, "{:?}", world.left());
    let start = Instant::now();
    world.stop();
    assert!(start.elapsed() < SECOND * 5, "{:?}", start.elapsed());
    assert_eq!(world.left(), [""; 0]);
}

#[test]
fn the_board_comes_back() {
    let (mut world, folder) = World::ready("tide-tables");
    world.play(&folder, &["hear\ntitle Round the times\nreply They are rounded.", "hear\nreply Again."]);
    let id = world.open(&folder, Some("Round them"));
    world.until_state(&id, State::Ready);
    let second = world.open(&folder, None);
    world.until("the second", |world| world.sessions.contains_key(&second));
    world.send(Command::Remember { ui: json!({"size": 15}) });
    world.send(Command::Order { ids: vec![id.clone(), second.clone()] });
    world.stop();
    world.start();
    let hello = world.hello.clone().unwrap();
    assert_eq!(hello.iter().map(|session| session.id.clone()).collect::<Vec<_>>(), [id.clone(), second]);
    assert_eq!(world.ui, json!({"size": 15}));
    let kept = &hello[0];
    assert_eq!((kept.state, kept.line.as_str(), kept.unread), (State::Asleep, "They are rounded", true));
    assert_eq!(kept.title.as_deref(), Some("Round the times"));
    world.until("the conversation", |world| world.items(&id).len() == 2);
    assert_eq!(world.session(&id).buddy, kept.buddy);
    world.say(&id, "Once more");
    world.until_state(&id, State::Ready);
    assert_eq!(world.starts().last().unwrap(), "--resume");
}

/// The window puts it at the top, so it has to be there next time too.
#[test]
fn a_new_session_stands_first_also_next_time() {
    let (mut world, folder) = World::ready("a");
    let ids: Vec<_> = (0..3).map(|_| world.open(&folder, None)).collect();
    world.until("all three", |world| ids.iter().all(|id| world.sessions.contains_key(id)));
    world.stop();
    world.start();
    let hello: Vec<_> = world.hello.clone().unwrap().iter().map(|session| session.id.clone()).collect();
    assert_eq!(hello, [ids[2].clone(), ids[1].clone(), ids[0].clone()]);
}

#[test]
fn a_closed_conversation_can_be_opened_again() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nreply Hello.", "hear\nreply Hello again."]);
    let id = world.open(&folder, Some("Hi there"));
    world.until_state(&id, State::Ready);
    world.send(Command::Close { id: id.clone() });
    world.until("it to close", |world| world.closed == [id.clone()]);
    world.items.clear();
    world.until("the process to end", |world| world.left().is_empty());
    world.send(Command::Folders);
    world.until("it among the earlier ones", |world| {
        world.folders.iter().flatten().flat_map(|folder| &folder.earlier).any(|earlier| earlier.id == id)
    });
    let folders = world.folders.clone().unwrap();
    assert_eq!(
        (folders[0].name.as_str(), folders[0].earlier[0].title.as_str(), folders[0].open),
        ("a", "Hi there", false)
    );
    world.fresh.clear();
    world.send(Command::Folders);
    world.until("what was known, then what is true now", |world| world.fresh == [false, true]);
    let path = folder.to_string_lossy().into_owned();
    world.send(Command::Open {
        id: id.clone(),
        folder: path,
        resume: true,
        copy: false,
        say: Some("Hi again".into()),
        mode: None,
    });
    world.until("the answer", |world| world.items(&id).last() == Some(&said("Hello again.")));
    assert_eq!(world.items(&id).len(), 4);
}

#[test]
fn a_copy_works_beside_the_original() {
    let (mut world, folder) = World::ready("tide");
    let git = |args: &[&str]| {
        let who = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "init.defaultBranch=main", "-C"];
        let output = std::process::Command::new("/usr/bin/git").args(who).arg(&folder).args(args).output().unwrap();
        assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    };
    git(&["init"]);
    git(&["commit", "--allow-empty", "-m", "start"]);
    let first = world.open(&folder, None);
    let second = uuid::Uuid::new_v4().to_string();
    let path = folder.to_string_lossy().into_owned();
    world.send(Command::Open {
        id: second.clone(),
        folder: path,
        resume: false,
        copy: true,
        say: Some("Try it".into()),
        mode: None,
    });
    world.until_state(&second, State::Ready);
    let copy = world.session(&second).clone();
    assert_eq!((copy.name.as_str(), copy.copy, copy.branch.as_deref()), ("tide 2", true, Some("bellboard/tide-2")));
    assert!(copy.folder.contains("/board/copies/tide-2"), "{}", copy.folder);
    assert_eq!(world.session(&first).branch.as_deref(), Some("main"));

    // Closed, it is found with the folder it was made of, and goes on in its copy.
    let running = world.left().len();
    world.send(Command::Close { id: second.clone() });
    world.until("it to close", |world| world.closed == [second.clone()]);
    world.until("the process to end", |world| world.left().len() < running);
    world.fresh.clear();
    world.send(Command::Folders);
    world.until("a new list", |world| world.fresh.last() == Some(&true));
    let folders = world.folders.clone().unwrap();
    let tide = folders.iter().find(|folder| folder.name == "tide").unwrap();
    assert!(tide.earlier.iter().any(|earlier| earlier.id == second), "{folders:?}");
    let path = tide.path.clone();
    world.sessions.remove(&second);
    world.send(Command::Open { id: second.clone(), folder: path, resume: true, copy: false, say: None, mode: None });
    world.until("it to come back", |world| world.sessions.contains_key(&second));
    let back = world.session(&second);
    assert_eq!((&back.folder, back.copy), (&copy.folder, true));
}

/// A list that was begun before may miss what happened since, so it is not called fresh.
#[test]
fn asked_twice_in_a_hurry_the_list_is_made_again() {
    let (mut world, _) = World::ready("a");
    world.until("nothing more to come", |world| world.hello.is_some());
    world.send(Command::Folders);
    world.until("a new list", |world| world.fresh.last() == Some(&true));
    world.fresh.clear();
    world.send(Command::Folders);
    world.send(Command::Folders);
    world.until("another one", |world| world.fresh.last() == Some(&true));
    // What was known, twice, and the list that was already being made: none of them is fresh.
    assert_eq!(world.fresh, [false, false, false, true]);
}

#[test]
fn a_conversation_that_is_open_elsewhere_is_left_alone() {
    let (mut world, folder) = World::ready("a");
    let mut other = std::process::Command::new("/bin/sleep").arg("60").spawn().unwrap();
    let live = json!({"pid": other.id(), "sessionId": "s1", "cwd": folder, "status": "idle"});
    fs::create_dir_all(world.settings.config.join("sessions")).unwrap();
    fs::write(world.settings.config.join("sessions/1.json"), live.to_string()).unwrap();
    let path = folder.to_string_lossy().into_owned();
    world.send(Command::Open { id: "s1".into(), folder: path, resume: true, copy: false, say: None, mode: None });
    world.until("the reason", |world| world.troubles.len() == 1);
    assert!(world.troubles[0].contains("is open in"), "{:?}", world.troubles);
    assert!(world.sessions.is_empty());
    other.kill().unwrap();
    other.wait().unwrap();
}

#[test]
fn the_old_apps_board_is_read() {
    let mut world = World::new();
    let folder = world.folder("tide-tables", true);
    let project: String =
        folder.to_string_lossy().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
    let project = world.settings.config.join("projects").join(project);
    fs::create_dir_all(&project).unwrap();
    let lines = [
        json!({"type": "user", "message": {"role": "user", "content": "Round the times"}}),
        json!({"type": "assistant", "message": {"id": "m", "content": [{"type": "text", "text": "They are rounded."}]}}),
    ];
    fs::write(project.join("old-1.jsonl"), lines.map(|line| line.to_string()).join("\n")).unwrap();
    // As the old app writes it.
    let state = json!({
        "sessions": [
            {"session_id": "old-1", "cwd": folder, "name": "tide-tables", "guest": 13},
            {"session_id": "old-2", "cwd": world.settings.person.join("gone"), "name": null}
        ],
        "size": 1.25, "panes": ["old-1"], "side": true
    });
    fs::create_dir_all(&world.settings.home).unwrap();
    let old = world.settings.home.join("state.json");
    fs::write(&old, state.to_string()).unwrap();
    world.play(&folder, &["hear\nreply Yes."]);
    world.start();
    assert_eq!(world.sessions.len(), 2);
    world.until("the conversation", |world| world.items("old-1").len() == 2);
    world.say("old-1", "Sure?");
    world.until("the answer", |world| world.items("old-1").last() == Some(&said("Yes.")));
    world.say("old-2", "Hello?");
    world.until_state("old-2", State::Failed);
    assert_eq!(world.session("old-2").line, "Its folder is not there any more");

    // The old app goes on with its own file, and from now on this one does not look at it.
    world.send(Command::Close { id: "old-2".into() });
    world.stop();
    assert_eq!(fs::read_to_string(&old).unwrap(), state.to_string());
    fs::write(&old, json!({"sessions": []}).to_string()).unwrap();
    world.start();
    assert_eq!(world.sessions.keys().collect::<Vec<_>>(), ["old-1"]);
}

#[test]
fn a_board_belongs_to_one_engine_at_a_time() {
    let (mut world, folder) = World::ready("a");
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    let mut second = World::new();
    second.settings.home = world.settings.home.clone();
    second.start();
    assert!(second.busy && second.sessions.is_empty());
    second.open(&folder, Some("Me too"));
    second.wait(SECOND / 2);
    assert!(second.told().is_empty(), "it started something");
    second.stop();
    let other = world.open(&folder, None);
    world.until("the other", |world| world.sessions.contains_key(&other));
    world.stop();

    second.busy = false;
    second.start();
    assert_eq!(second.hello.as_ref().unwrap().len(), 2, "both are there once the first one has gone");
}

#[test]
fn a_missing_folder_is_explained() {
    let (mut world, folder) = World::ready("a");
    world.open(&folder.join("no"), None);
    world.until("the reason", |world| world.troubles.len() == 1);
    assert_eq!(world.troubles[0], "That folder is not there any more. Choose another one.");
}

#[test]
fn a_stubborn_claude_is_ended_when_asked_twice() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nstubborn", "hear\nreply Fresh."]);
    let id = world.open(&folder, Some("Loop"));
    world.until_state(&id, State::Working);
    world.send(Command::Stop { id: id.clone() });
    world.until_state(&id, State::Stopped);
    world.say(&id, "Unheard");
    world.send(Command::Stop { id: id.clone() });
    world.wait(SECOND * 5 / 2);
    world.send(Command::Stop { id: id.clone() });
    world.until("its end", |world| world.left().is_empty());
    world.until("the message", |world| world.came_back() == ["Unheard"]);
    world.say(&id, "Again");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id).last(), Some(&said("Fresh.")));
}

#[test]
fn a_long_answer_arrives_in_order_and_not_too_often() {
    let (mut world, folder) = World::ready("a");
    let event = |event: Value| format!("< {}\n", json!({"type": "stream_event", "event": event}));
    let mut script = String::from("hear\n");
    script += &event(json!({"type": "message_start", "message": {"id": "m1", "role": "assistant"}}));
    script += &event(json!({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}));
    let mut whole = String::new();
    for n in 0..1500 {
        let word = format!("word{n} ");
        script +=
            &event(json!({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": word}}));
        whole += &word;
    }
    let done = json!({"type": "assistant", "message": {"id": "m1", "role": "assistant", "content": [{"type": "text", "text": whole}]}});
    script += &format!("< {done}\n< {}\n", json!({"type": "result", "subtype": "success", "is_error": false}));
    world.play(&folder, &[&script]);
    let id = world.open(&folder, Some("Count"));
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id).len(), 2);
    assert!(world.items(&id)[1] == said(whole.trim_end()), "the answer is not whole");
}

#[test]
fn a_board_that_cannot_be_read_is_left_as_it_is() {
    for name in ["board.json", "state.json"] {
        let mut world = World::new();
        let folder = world.folder("a", true);
        let state = world.settings.home.join(name);
        fs::create_dir_all(&state).unwrap();
        world.start();
        world.until("the reason", |world| world.troubles.len() == 1);
        let id = world.open(&folder, Some("Hi"));
        world.until_state(&id, State::Ready);
        world.stop();
        assert!(state.is_dir(), "it was written over");
        assert!(name == "board.json" || !world.settings.home.join("board.json").exists());
    }
}

#[test]
fn a_damaged_board_costs_only_what_is_damaged_and_says_so() {
    let mut world = World::new();
    let folder = world.folder("a", true);
    let board = world.settings.home.join("board.json");
    fs::create_dir_all(&world.settings.home).unwrap();
    let damaged = json!({
        "sessions": [{"session_id": 7, "cwd": folder}, {"session_id": "good", "cwd": folder}],
        "trusted": [folder], "ui": {"size": 15}
    });
    fs::write(&board, damaged.to_string()).unwrap();
    world.start();
    assert_eq!(world.sessions.keys().collect::<Vec<_>>(), ["good"]);
    assert_eq!(world.ui, json!({"size": 15}));
    world.until("the reason", |world| world.troubles.len() == 1);
    world.stop();
    fs::write(&board, "").unwrap();
    world.start();
    assert!(world.sessions.is_empty());
    world.until("the other reason", |world| world.troubles.len() == 2);
    world.stop();
    // Both are still there, where the words say.
    let mut kept = Vec::new();
    for words in &world.troubles {
        let (_, path) = words.split_once(": ").unwrap();
        kept.push(fs::read_to_string(path).unwrap());
    }
    assert_eq!(kept, [damaged.to_string(), String::new()]);
}

#[test]
fn a_board_that_cannot_be_saved_says_so_and_is_tried_again() {
    let (mut world, folder) = World::ready("a");
    let home = world.settings.home.clone();
    let let_in = |mode: u32| fs::set_permissions(&home, fs::Permissions::from_mode(mode)).unwrap();
    let_in(0o555);
    let id = world.open(&folder, None);
    world.until("the reason", |world| world.troubles.len() == 1);
    world.send(Command::Remember { ui: json!({"size": 15}) });
    world.wait(SECOND);
    assert_eq!(world.troubles.len(), 1, "once is enough");
    let_in(0o755);
    // Nothing else changes, and it is saved all the same.
    let start = Instant::now();
    let saved = || fs::read_to_string(home.join("board.json")).is_ok_and(|text| text.contains(&id));
    while !saved() {
        assert!(start.elapsed() < SECOND * 15, "it was not tried again");
        world.wait(SECOND / 10);
    }
}

#[test]
fn work_that_goes_on_after_the_turn_is_named() {
    let (mut world, folder) = World::ready("a");
    let call = json!({"type": "assistant", "message": {"id": "m", "role": "assistant", "content": [{
        "type": "tool_use", "id": "c", "name": "Bash",
        "input": {"command": "swift test", "description": "run every test", "run_in_background": true}
    }]}});
    let started = json!({"type": "system", "subtype": "task_started", "task_id": "t", "tool_use_id": "c"});
    let result = json!({"type": "user", "message": {"role": "user", "content": [
        {"type": "tool_result", "tool_use_id": "c", "content": "Command running in background with ID: t"}
    ]}, "tool_use_result": {"backgroundTaskId": "t"}});
    let ended = json!({"type": "system", "subtype": "task_notification", "task_id": "t", "status": "completed"});
    let script = format!("hear\n< {call}\n< {started}\n< {result}\nreply I will tell you.\nsleep 1\n< {ended}");
    world.play(&folder, &[&script]);
    let id = world.open(&folder, Some("Test it"));
    world.until_state(&id, State::Ready);
    assert_eq!(world.session(&id).background.as_deref(), Some("Run every test"));
    world.until("its end", |world| world.session(&id).background.is_none());
}

#[test]
fn what_was_done_in_terminal_is_read_before_going_on() {
    let mut world = World::new();
    world.settings.quiet = SECOND / 10;
    let folder = world.folder("a", true);
    world.play(&folder, &["hear\nreply Hello.", "hear\nreply Here too."]);
    world.start();
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.until("the process to end", |world| world.left().is_empty());
    world.until_state(&id, State::Asleep);
    let transcript = world.transcript(&folder, &id);
    let terminal = |asked: &str, answer: &str| {
        let lines = [
            json!({"type": "user", "message": {"role": "user", "content": asked}}),
            json!({"type": "assistant", "message": {"id": asked, "content": [{"type": "text", "text": answer}]}}),
        ];
        let mut file = fs::File::options().append(true).open(&transcript).unwrap();
        lines.iter().for_each(|line| writeln!(file, "{line}").unwrap());
    };
    // Looking at another session is enough to see it.
    terminal("In Terminal", "Done there.");
    world.send(Command::Remember { ui: json!({"front": id}) });
    let first = [you("Hi"), said("Hello."), you("In Terminal"), said("Done there.")];
    world.until("the other work", |world| world.items(&id) == first && world.session(&id).line == "Done there");
    assert_eq!(world.starts().len(), 1);

    terminal("And more", "That too.");
    world.say(&id, "Go on");
    let rest = [you("And more"), said("That too."), you("Go on"), said("Here too.")];
    world.until("the answer", |world| world.items(&id) == [&first[..], &rest[..]].concat());
    assert_eq!(world.words(), ["Hi", "Go on"]);
}

#[test]
fn a_conversation_that_claude_deleted_is_not_taken_for_a_new_one() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\ntitle Say hello\nreply Good morning. All is well.", "hear\nreply Who are you?"]);
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.until("its title", |world| world.session(&id).title.is_some());
    let never = world.open(&folder, None);
    world.until("the other", |world| world.sessions.contains_key(&never));
    let gone = Item::Note { text: "Claude has deleted this conversation. Writing starts a new one.".into() };
    for _ in 0..2 {
        world.stop();
        fs::remove_file(world.transcript(&folder, &id)).unwrap_or_default();
        world.start();
        world.until("the note", |world| world.items(&id) == std::slice::from_ref(&gone));
        world.until("the other", |world| world.session(&never).line == "New");
        let session = world.session(&id);
        assert_eq!((session.line.as_str(), session.gist.as_str()), ("Good morning", "Good morning. All is well."));
        assert_eq!((session.state, session.title.as_deref()), (State::Asleep, Some("Say hello")));
    }
    assert!(world.items(&never).is_empty());
    world.say(&id, "Go on");
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [gone, you("Go on"), said("Who are you?")]);
    assert_eq!(
        (world.session(&id).line.as_str(), world.starts().last().unwrap().as_str()),
        ("Who are you?", "--session-id")
    );
}

#[test]
fn words_like_claudes_own_are_still_the_persons() {
    let mut world = World::new();
    world.settings.quiet = SECOND;
    let folder = world.folder("a", true);
    world.start();
    let text = "This session is being continued from a previous conversation. Go on with it.";
    let id = world.open(&folder, Some(text));
    world.until_state(&id, State::Ready);
    assert_eq!(world.items(&id), [you(text), said("Hello.")]);
    world.until_state(&id, State::Asleep);
}

#[test]
fn hello_names_what_was_closed() {
    let (mut world, folder) = World::ready("tide-tables");
    // What nobody wrote in is not worth coming back to.
    let empty = world.open(&folder, None);
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.send(Command::Close { id: id.clone() });
    world.send(Command::Close { id: empty });
    world.until("them to close", |world| world.closed.len() == 2);
    world.stop();
    world.start();
    let [closed] = world.earlier.as_slice() else { panic!("{:?}", world.earlier) };
    assert_eq!((closed.id.as_str(), closed.state, closed.line.as_str()), (id.as_str(), State::Asleep, "Hello"));
    assert_eq!((closed.title.as_deref(), closed.folder.as_str()), (Some("Hi"), folder.to_string_lossy().as_ref()));
    assert!(world.sessions.is_empty());
    let path = folder.to_string_lossy().into_owned();
    world.send(Command::Open { id: id.clone(), folder: path, resume: true, copy: false, say: None, mode: None });
    world.until("the conversation", |world| world.items(&id).len() == 2);
}

#[test]
fn hello_names_the_last_twenty_that_can_be_opened() {
    let mut world = World::new();
    let folder = world.folder("a", true);
    let closed = |n: usize| {
        let folder = if n == 3 { folder.join("gone") } else { folder.clone() };
        json!({"session_id": format!("s{n}"), "cwd": folder})
    };
    let closed: Vec<Value> = (0..30).map(closed).collect();
    fs::create_dir_all(&world.settings.home).unwrap();
    fs::write(world.settings.home.join("board.json"), json!({"closed": closed}).to_string()).unwrap();
    world.start();
    let ids: Vec<String> = world.earlier.iter().map(|session| session.id.clone()).collect();
    let expected: Vec<String> = (0..21).filter(|n| *n != 3).map(|n| format!("s{n}")).collect();
    assert_eq!(ids, expected);
}

// What Claude may do without asking.

/// Changes of mode and messages, in the order the pretend Claude got them.
fn heard(world: &World) -> Vec<String> {
    let word = |told: Value| {
        let mode = told["heard"]["request"]["mode"].as_str().map(|mode| format!("to {mode}"));
        mode.or_else(|| told["heard"]["message"]["content"][0]["text"].as_str().map(String::from))
    };
    world.told().into_iter().filter_map(word).collect()
}

fn in_mode(id: &str, mode: Mode) -> impl Fn(&World) -> bool {
    move |world| world.sessions.get(id).is_some_and(|session| session.mode == Some(mode))
}

#[test]
fn the_mode_changes_while_claude_works() {
    let (mut world, folder) = World::ready("a");
    world.play(&folder, &["hear\nsleep 1\nreply Done.\nhear\nreply Again."]);
    let id = world.open(&folder, None);
    world.until("it", |world| world.sessions.contains_key(&id));
    assert_eq!(world.session(&id).mode, None, "nobody has asked Claude yet");
    world.say(&id, "Work");
    world.until("what Claude's settings say", in_mode(&id, Mode::Ask));
    // Quickly past one to the next, as with a key.
    world.send(Command::Mode { id: id.clone(), mode: Mode::Edits });
    world.send(Command::Mode { id: id.clone(), mode: Mode::Auto });
    world.until("the mode", in_mode(&id, Mode::Auto));
    world.until_state(&id, State::Ready);
    world.say(&id, "More");
    world.until("the answer", |world| world.items(&id).last() == Some(&said("Again.")));
    assert_eq!(world.session(&id).mode, Some(Mode::Auto));
    assert_eq!(heard(&world), ["Work", "to acceptEdits", "to auto", "More"]);
    assert!(world.troubles.is_empty(), "{:?}", world.troubles);
}

#[test]
fn a_chosen_mode_comes_before_the_first_word_and_stays() {
    let (mut world, folder) = World::ready("a");
    let id = uuid::Uuid::new_v4().to_string();
    let path = folder.to_string_lossy().into_owned();
    let open = |resume: bool, say: Option<&str>, mode: Option<Mode>| Command::Open {
        id: id.clone(),
        folder: path.clone(),
        resume,
        copy: false,
        say: say.map(String::from),
        mode,
    };
    world.send(open(false, Some("Look"), Some(Mode::Plan)));
    world.until_state(&id, State::Ready);
    assert_eq!((world.session(&id).mode, heard(&world)), (Some(Mode::Plan), vec!["to plan".into(), "Look".into()]));

    // Changed in its sleep, which wakes nobody.
    world.stop();
    world.start();
    assert_eq!(world.session(&id).mode, Some(Mode::Plan));
    world.send(Command::Mode { id: id.clone(), mode: Mode::Edits });
    world.until("the mode", in_mode(&id, Mode::Edits));
    assert_eq!(world.starts().len(), 1);
    world.say(&id, "Go on");
    world.until_state(&id, State::Ready);
    assert_eq!(heard(&world)[2..], ["to acceptEdits", "Go on"]);

    // Closed and opened again it is as it was.
    world.send(Command::Close { id: id.clone() });
    world.until("it to close", |world| world.closed == [id.clone()]);
    world.until("the process to end", |world| world.left().is_empty());
    world.send(open(true, None, None));
    world.until("it to come back", in_mode(&id, Mode::Edits));
}

#[test]
fn a_plan_that_was_agreed_to_is_not_made_again() {
    let mut world = World::new();
    world.settings.quiet = SECOND;
    let folder = world.folder("a", true);
    let status = |mode: &str| json!({"type": "system", "subtype": "status", "permissionMode": mode}).to_string();
    world.play(&folder, &[&format!("hear\n< {}\nreply Did it.", status("default"))]);
    world.start();
    let id = world.open(&folder, None);
    world.send(Command::Mode { id: id.clone(), mode: Mode::Plan });
    world.say(&id, "Plan it");
    world.until("the plan to be over", |world| {
        world.items(&id).last() == Some(&said("Did it.")) && in_mode(&id, Mode::Ask)(world)
    });
    world.until_state(&id, State::Asleep);
    world.say(&id, "Go on");
    world.until("the answer", |world| world.items(&id).last() == Some(&said("Hello.")));
    assert_eq!(
        (world.session(&id).mode, heard(&world)[1..].to_vec()),
        (Some(Mode::Ask), vec!["Plan it".into(), "Go on".to_string()])
    );
}

#[test]
fn a_plan_the_settings_asked_for_is_not_made_again_either() {
    let mut world = World::new();
    world.settings.quiet = SECOND;
    let folder = world.folder("a", true);
    fs::write(folder.join(".plans"), "").unwrap();
    let agreed = json!({"type": "system", "subtype": "status", "permissionMode": "default"});
    world.play(&folder, &[&format!("hear\n< {agreed}\nreply Did it.")]);
    world.start();
    let id = world.open(&folder, Some("Plan it"));
    world.until("the plan to be over", |world| {
        world.items(&id).last() == Some(&said("Did it.")) && in_mode(&id, Mode::Ask)(world)
    });
    world.until_state(&id, State::Asleep);
    assert_eq!(world.session(&id).mode, Some(Mode::Ask));
    world.say(&id, "Go on");
    world.until("the answer", |world| world.items(&id).last() == Some(&said("Hello.")));
    assert_eq!(heard(&world), ["Plan it", "to default", "Go on"]);
}

#[test]
fn what_ends_with_its_process_stops_counting() {
    let mut world = World::new();
    let folder = world.folder("a", true);
    let start = r#"< {"type":"system","subtype":"task_started","task_id":"one","task_type":"local_agent","is_backgrounded":true,"description":"look"}"#;
    world.play(&folder, &[&format!("hear\n{start}\nreply Started.\nhear\nexit 1")]);
    world.start();
    let id = world.open(&folder, Some("Look"));
    world.until_state(&id, State::Ready);
    assert_eq!(world.session(&id).work[0].state, JobState::Running);
    world.say(&id, "Go on");
    world.until_state(&id, State::Failed);
    let work = &world.session(&id).work;
    assert!(work.iter().all(|job| job.state == JobState::Stopped && job.until.is_some()), "{work:?}");
}

#[test]
fn what_was_allowed_until_it_sleeps_ends_then() {
    let mut world = World::new();
    world.settings.quiet = SECOND;
    let folder = world.folder("a", true);
    let edits = json!({"type": "system", "subtype": "status", "permissionMode": "acceptEdits"});
    world.play(&folder, &[&format!("hear\n< {edits}\nreply Did it.")]);
    world.start();
    let id = world.open(&folder, Some("Edit"));
    world.until("the mode", in_mode(&id, Mode::Edits));
    world.until_state(&id, State::Asleep);
    world.until("the mode it starts in", in_mode(&id, Mode::Ask));
}

#[test]
fn a_mode_claude_refuses_is_not_kept() {
    let (mut world, folder) = World::ready("a");
    fs::write(folder.join(".no-auto"), "").unwrap();
    let id = world.open(&folder, Some("Hi"));
    world.until_state(&id, State::Ready);
    world.send(Command::Mode { id: id.clone(), mode: Mode::Plan });
    world.send(Command::Mode { id: id.clone(), mode: Mode::Auto });
    world.until("the reason", |world| world.troubles.len() == 1);
    assert_eq!(world.troubles, ["Claude cannot change to that mode here. It says: No auto today"]);
    world.until("the mode it is in", in_mode(&id, Mode::Plan));
    world.stop();
    world.start();
    assert_eq!(world.session(&id).mode, Some(Mode::Plan));
}

#[test]
fn claudes_own_screen_begins_in_the_chosen_mode_and_changes_it_there() {
    let (mut world, folder) = World::ready("a");
    let id = world.open(&folder, None);
    world.send(Command::Mode { id: id.clone(), mode: Mode::Auto });
    world.send(Command::Terminal { id: id.clone(), on: true, dark: false, columns: 60, lines: 12 });
    world.until("the screen", |world| world.screen.is_some() && world.session(&id).state == State::Ready);
    assert_eq!(world.told()[0]["start"], json!(["--permission-mode", "auto", "--session-id", id]));
    world.send(Command::Mode { id: id.clone(), mode: Mode::Plan });
    world.until("the reason", |world| world.troubles.len() == 1);
    assert_eq!(world.session(&id).mode, Some(Mode::Auto));
}

// Agents, workflows and what else goes on beside a turn.

#[test]
fn one_agent_is_stopped_and_the_rest_goes_on() {
    let (mut world, folder) = World::ready("a");
    let start = |task: &str| {
        format!(
            r#"< {{"type":"system","subtype":"task_started","task_id":"{task}","task_type":"local_agent","description":"look at {task}"}}"#
        )
    };
    world.play(&folder, &[&format!("hear\n{}\n{}\nreply Started.\nhear\nreply Hello.", start("one"), start("two"))]);
    let id = world.open(&folder, None);
    world.say(&id, "Look");
    world.until_state(&id, State::Ready);
    let states = |world: &World| world.session(&id).work.iter().map(|job| job.state).collect::<Vec<_>>();
    assert_eq!(states(&world), [JobState::Running, JobState::Running]);
    assert!(world.session(&id).work.iter().all(|job| job.since > 1_700_000_000_000 && job.until.is_none()));

    world.send(Command::StopJob { id: id.clone(), job: "one".into() });
    world.until("it to stop", |world| states(world) == [JobState::Stopped, JobState::Running]);
    assert!(world.session(&id).work[0].until.is_some());
    assert_eq!(world.session(&id).background.as_deref(), Some("Look at two"));

    // Claude Code can say no to that.
    fs::write(folder.join(".no-stop"), "").unwrap();
    world.send(Command::StopJob { id: id.clone(), job: "two".into() });
    world.until("the reason", |world| {
        world.troubles.iter().any(|words| words.contains("could not stop that. It says: Not that one"))
    });
    assert_eq!(states(&world)[1], JobState::Running);

    world.say(&id, "Go on");
    // What is over has been seen.
    world.until("only what runs", |world| states(world) == [JobState::Running]);
}

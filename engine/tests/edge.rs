//! The C side, as the app uses it. Alone in its file, because it is steered by the environment.

mod world;

use bellboard_engine::protocol::{Event, Item, State};
use bellboard_engine::{bb_send, bb_start, bb_stop};
use serde_json::{Value, json};
use std::ffi::{CString, c_void};
use std::fs::{self, File};
use std::io::{BufWriter, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::{Duration, Instant};
use world::World;

struct Ear {
    sender: Sender<(Instant, Event)>,
    closed: AtomicBool,
}

extern "C" fn heard(context: *mut c_void, json: *const u8, length: usize) {
    let (ear, json) = unsafe { (&*context.cast::<Ear>(), std::slice::from_raw_parts(json, length)) };
    assert!(!ear.closed.load(Ordering::SeqCst), "nothing is heard after bb_stop");
    ear.sender.send((Instant::now(), serde_json::from_slice(json).unwrap())).unwrap();
}

fn until(events: &Receiver<(Instant, Event)>, mut done: impl FnMut(&Event) -> bool) -> Instant {
    loop {
        let (at, event) = events.recv_timeout(Duration::from_secs(30)).expect("an event");
        if done(&event) {
            return at;
        }
    }
}

fn send(engine: *mut c_void, command: Value) {
    let json = command.to_string();
    unsafe { bb_send(engine, json.as_ptr(), json.len()) };
}

#[test]
fn the_app_starts_talks_and_stops() {
    let world = World::new();
    for (name, value) in &world.settings.env {
        // Safe because no other thread reads the environment yet.
        unsafe { std::env::set_var(name, value) };
    }
    unsafe {
        std::env::set_var("HOME", &world.settings.person);
        std::env::set_var("SHELL", "/bin/zsh");
        std::env::set_var("CLAUDECODE", "1");
        std::env::set_var("CLAUDE_CODE_SESSION_ID", "someone else");
    }
    let trust =
        json!({"projects": {world.settings.person.join("a").to_string_lossy(): {"hasTrustDialogAccepted": true}}});
    fs::write(world.settings.config.join(".claude.json"), trust.to_string()).unwrap();

    // Ten sessions from last time, one of them with a transcript of 50 MB.
    let folder = world.folder("a", false);
    let slug: String =
        folder.to_string_lossy().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
    let project = world.settings.config.join("projects").join(slug);
    fs::create_dir_all(&project).unwrap();
    let mut long = BufWriter::new(File::create(project.join("long.jsonl")).unwrap());
    let (mut size, mut n) = (0, 0);
    while size < 50 * 1024 * 1024 {
        n += 1;
        let said = json!({"type": "user", "message": {"role": "user", "content": format!("Question {n}")}});
        let text = format!("Answer {n}. {}", "It is so because of the tide. ".repeat(60));
        let reply = json!({"type": "assistant", "message": {"id": format!("m{n}"), "content": [{"type": "text", "text": text}]}});
        let lines = format!("{said}\n{reply}\n");
        size += lines.len();
        long.write_all(lines.as_bytes()).unwrap();
    }
    long.flush().unwrap();
    drop(long);
    let short = json!({"type": "user", "message": {"role": "user", "content": "Hello"}});
    let sessions: Vec<Value> = (0..10)
        .map(|n| {
            fs::write(project.join(format!("s{n}.jsonl")), short.to_string()).unwrap();
            json!({"session_id": format!("s{n}"), "cwd": folder})
        })
        .collect();
    fs::create_dir_all(&world.settings.home).unwrap();
    fs::write(world.settings.home.join("state.json"), json!({"sessions": sessions}).to_string()).unwrap();

    let (sender, events) = channel();
    let ear = Box::new(Ear { sender, closed: AtomicBool::new(false) });
    let context = (&raw const *ear).cast_mut().cast::<c_void>();
    let home = CString::new(world.settings.home.to_string_lossy().as_bytes()).unwrap();
    let start = Instant::now();
    let engine = unsafe { bb_start(home.as_ptr(), Some(heard), context) };
    assert!(!engine.is_null());
    let (at, first) = events.recv_timeout(Duration::from_secs(30)).unwrap();
    assert!(matches!(&first, Event::Hello { sessions, .. } if sessions.len() == 10), "{first:?}");
    println!("from bb_start to hello with 10 sessions: {:?}", at - start);

    // The person's own folder is only looked at while nobody has asked for anything.
    std::thread::sleep(Duration::from_millis(500));
    let start = Instant::now();
    send(engine, json!({"do": "open", "id": "long", "folder": folder, "resume": true, "copy": false, "say": null}));
    let at =
        until(&events, |event| matches!(event, Event::Items { id, items, .. } if id == "long" && items.len() > 100));
    println!("opening a transcript of {} MB: {:?}", size / 1024 / 1024, at - start);

    unsafe { bb_send(engine, b"{oh".as_ptr(), 3) };
    until(&events, |event| matches!(event, Event::Trouble { .. }));

    send(engine, json!({"do": "say", "id": "s0", "text": "Hi", "files": []}));
    until(
        &events,
        |event| matches!(event, Event::Items { id, items, .. } if id == "s0" && matches!(items.last(), Some(Item::Say { text, .. }) if text == "Hello.")),
    );
    until(
        &events,
        |event| matches!(event, Event::Session { session } if session.id == "s0" && session.state == State::Ready),
    );
    let started = world.told().into_iter().find(|told| told.get("start").is_some()).unwrap();
    assert_eq!(started["env"], json!(["CLAUDE_CONFIG_DIR"]), "another session's identity is not passed on");

    let start = Instant::now();
    unsafe { bb_stop(engine) };
    ear.closed.store(true, Ordering::SeqCst);
    println!("bb_stop with one session awake: {:?}", start.elapsed());
    assert!(world.left().is_empty(), "{:?}", world.left());
    std::thread::sleep(Duration::from_millis(100));
}

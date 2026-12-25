//! Bellboard: every Claude Code session in one window, and a bell for the one that needs you.

mod board;
mod boxes;
mod buddy;
mod claude;
mod flow;
mod guest;
mod icons;
mod keys;
mod layout;
mod mac;
mod opener;
mod sprite;
mod store;
mod term;
mod theme;
mod voice;

use board::*;
use gpui::*;
use std::borrow::Cow;

fn main() {
    // Started from inside a Claude Code session, the app would pass that session's identity on to
    // every session it opens.
    for (name, _) in std::env::vars_os() {
        let text = name.to_string_lossy();
        if text != "CLAUDE_CONFIG_DIR" && (text.starts_with("CLAUDE") || text == "AI_AGENT") {
            // Nothing else is running yet, so no other thread can be reading the environment.
            unsafe { std::env::remove_var(&name) };
        }
    }

    gpui_platform::application().run(|cx: &mut App| {
        mac::repeat_held_keys();
        add_fonts(cx);
        cx.set_app_identity("app.bellboard.Bellboard", "Bellboard");
        bind_keys(cx);
        set_menus(cx);

        let state = store::load(&store::dir());
        let bounds = match state.window {
            Some([x, y, w, h]) if w >= 760.0 && h >= 480.0 => {
                Bounds::new(point(px(x), px(y)), size(px(w), px(h)))
            }
            _ => Bounds::centered(None, size(px(1240.0), px(800.0)), cx),
        };
        let scripted = std::env::var_os("BELLBOARD_SCRIPT").is_some();
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            titlebar: Some(TitlebarOptions {
                title: Some("Bellboard".into()),
                appears_transparent: true,
                traffic_light_position: Some(point(px(19.0), px(19.0))),
            }),
            focus: !scripted,
            window_background: WindowBackgroundAppearance::Blurred,
            window_min_size: Some(size(px(760.0), px(480.0))),
            ..Default::default()
        };
        let opening = cx.open_window(options, |window, cx| cx.new(|cx| Board::new(state, window, cx)));
        cx.spawn(async move |cx| match opening.await {
            Ok(window) => cx.update(|cx| opened(window, scripted, cx)),
            Err(err) => {
                eprintln!("bellboard: opening the window failed: {err}");
                cx.update(|cx| cx.quit());
            }
        })
        .detach();
    });
}

fn opened(window: WindowHandle<Board>, scripted: bool, cx: &mut App) {
    let closing = window.update(cx, |_, window, cx| {
        let board = cx.entity().downgrade();
        window.on_window_should_close(cx, move |window, cx| {
            board.update(cx, |board, cx| board.ask_quit(window, cx)).is_err()
        });
    });
    if let Err(err) = closing {
        eprintln!("bellboard: watching for the window closing failed: {err}");
    }
    cx.on_system_notification_response(move |response, cx| {
        cx.activate(true);
        let answered = window.update(cx, |board, window, cx| {
            window.activate_window();
            board.answer_notification(&response.tag, window, cx);
        });
        if let Err(err) = answered {
            eprintln!("bellboard: opening a notification failed: {err}");
        }
    });
    if !scripted {
        cx.activate(true);
    }
    #[cfg(debug_assertions)]
    run_script(window, cx);
}

fn add_fonts(cx: &mut App) {
    let fonts: [&'static [u8]; 3] = [
        include_bytes!("../assets/fonts/IBMPlexMono-Regular.ttf"),
        include_bytes!("../assets/fonts/IBMPlexMono-Bold.ttf"),
        include_bytes!("../assets/fonts/IBMPlexMono-Italic.ttf"),
    ];
    if let Err(err) = cx.text_system().add_fonts(fonts.map(Cow::Borrowed).to_vec()) {
        eprintln!("bellboard: loading the terminal font failed: {err}");
    }
}

fn bind_keys(cx: &mut App) {
    use opener::{Accept, DeleteAll, DeleteLetter, DeleteWord, Dismiss, Down, PasteText, Up};
    cx.bind_keys([
        KeyBinding::new("cmd-n", NewSession, None),
        KeyBinding::new("cmd-t", NewSession, None),
        KeyBinding::new("cmd-k", NewSession, None),
        KeyBinding::new("cmd-w", CloseSession, None),
        KeyBinding::new("cmd-shift-t", ReopenSession, None),
        KeyBinding::new("cmd-j", NextWaiting, None),
        KeyBinding::new("cmd-shift-]", NextSession, None),
        KeyBinding::new("cmd-shift-[", PreviousSession, None),
        KeyBinding::new("cmd-}", NextSession, None),
        KeyBinding::new("cmd-{", PreviousSession, None),
        KeyBinding::new("ctrl-tab", NextSession, None),
        KeyBinding::new("ctrl-shift-tab", PreviousSession, None),
        KeyBinding::new("cmd-e", LayOutAll, None),
        KeyBinding::new("cmd-d", SplitRight, None),
        KeyBinding::new("cmd-shift-d", SplitDown, None),
        KeyBinding::new("cmd-alt-left", LookLeft, None),
        KeyBinding::new("cmd-alt-right", LookRight, None),
        KeyBinding::new("cmd-alt-up", LookUp, None),
        KeyBinding::new("cmd-alt-down", LookDown, None),
        KeyBinding::new("cmd-shift-enter", Enlarge, None),
        KeyBinding::new("cmd-alt-w", TakeOutOfView, None),
        KeyBinding::new("cmd-r", Talk, None),
        KeyBinding::new("enter", SendSpoken, Some("Voice")),
        KeyBinding::new("escape", DropSpoken, Some("Voice")),
        KeyBinding::new("cmd-l", ToggleLook, None),
        KeyBinding::new("cmd-=", ZoomIn, None),
        KeyBinding::new("cmd-+", ZoomIn, None),
        KeyBinding::new("cmd--", ZoomOut, None),
        KeyBinding::new("cmd-0", ZoomReset, None),
        KeyBinding::new("cmd-c", Copy, None),
        KeyBinding::new("cmd-v", Paste, None),
        KeyBinding::new("cmd-q", Quit, None),
        KeyBinding::new("cmd-m", Minimize, None),
        KeyBinding::new("enter", Agree, Some("Ask")),
        KeyBinding::new("escape", Cancel, Some("Ask")),
        KeyBinding::new("up", Up, Some("Opener")),
        KeyBinding::new("down", Down, Some("Opener")),
        KeyBinding::new("enter", Accept, Some("Opener")),
        KeyBinding::new("escape", Dismiss, Some("Opener")),
        KeyBinding::new("backspace", DeleteLetter, Some("Opener")),
        KeyBinding::new("alt-backspace", DeleteWord, Some("Opener")),
        KeyBinding::new("cmd-backspace", DeleteAll, Some("Opener")),
        KeyBinding::new("cmd-v", PasteText, Some("Opener")),
    ]);
    const NUMBERS: [&str; 9] =
        ["cmd-1", "cmd-2", "cmd-3", "cmd-4", "cmd-5", "cmd-6", "cmd-7", "cmd-8", "cmd-9"];
    cx.bind_keys(NUMBERS.into_iter().enumerate().map(|(n, keys)| KeyBinding::new(keys, GoTo(n), None)));
}

fn set_menus(cx: &mut App) {
    let menu = |name: &'static str, items: Vec<MenuItem>| Menu { name: name.into(), items, disabled: false };
    cx.set_menus([
        menu("Bellboard", vec![MenuItem::action("Quit Bellboard", Quit)]),
        menu(
            "Session",
            vec![
                MenuItem::action("New Session…", NewSession),
                MenuItem::action("Reopen Closed Session", ReopenSession),
                MenuItem::action("Close Session", CloseSession),
                MenuItem::separator(),
                MenuItem::action("Speak or Stop Speaking", Talk),
                MenuItem::separator(),
                MenuItem::action("Go to Who Is Waiting", NextWaiting),
                MenuItem::action("Next Session", NextSession),
                MenuItem::action("Previous Session", PreviousSession),
            ],
        ),
        menu("Edit", vec![MenuItem::action("Copy", Copy), MenuItem::action("Paste", Paste)]),
        menu(
            "View",
            vec![
                MenuItem::action("Lay Out Everything, or Put It Back", LayOutAll),
                MenuItem::action("Split Right…", SplitRight),
                MenuItem::action("Split Down…", SplitDown),
                MenuItem::action("Enlarge Pane, or Put It Back", Enlarge),
                MenuItem::action("Take Pane out of View", TakeOutOfView),
                MenuItem::separator(),
                MenuItem::action("Look Left", LookLeft),
                MenuItem::action("Look Right", LookRight),
                MenuItem::action("Look Up", LookUp),
                MenuItem::action("Look Down", LookDown),
                MenuItem::separator(),
                MenuItem::action("Switch Look (Clean or Bell Board)", ToggleLook),
                MenuItem::separator(),
                MenuItem::action("Bigger Text", ZoomIn),
                MenuItem::action("Smaller Text", ZoomOut),
                MenuItem::action("Actual Size", ZoomReset),
                MenuItem::separator(),
                MenuItem::action("Bell Sound On or Off", ToggleSound),
                MenuItem::action("Show or Hide the Pixel People", ToggleBuddy),
            ],
        ),
        menu("Window", vec![MenuItem::action("Minimize", Minimize)]),
    ]);
}

/// Debug builds only: `BELLBOARD_SCRIPT` names a file that is followed as lines are added to it.
/// `wait <ms>`, `action <name>`, or a command `Board::dev` knows.
#[cfg(debug_assertions)]
fn run_script(window: WindowHandle<Board>, cx: &mut App) {
    let Some(path) = std::env::var_os("BELLBOARD_SCRIPT") else { return };
    cx.spawn(async move |cx| {
        let mut done = 0;
        loop {
            let text = std::fs::read_to_string(&path).unwrap_or_default();
            let complete = text.rfind('\n').map_or("", |end| &text[..end]);
            let lines: Vec<String> = complete.lines().skip(done).map(String::from).collect();
            done += lines.len();
            for line in lines {
                let line: &'static str = line.leak();
                let (command, rest) = line.split_once(' ').unwrap_or((line, ""));
                if command == "wait" {
                    let ms = rest.parse().unwrap_or(0);
                    cx.background_executor().timer(std::time::Duration::from_millis(ms)).await;
                    continue;
                }
                let ran = window.update(cx, |board, window, cx| {
                    if command == "action" {
                        match cx.build_action(rest, None) {
                            Ok(action) => window.dispatch_action(action, cx),
                            Err(err) => println!("no action {rest}: {err}"),
                        }
                    } else if command == "keys" {
                        let keystroke = Keystroke::parse(rest).expect("a key");
                        window.defer(cx, move |window, cx| {
                            window.dispatch_keystroke(keystroke, cx);
                        });
                    } else {
                        board.dev(command, rest, window, cx);
                    }
                });
                if ran.is_err() {
                    return;
                }
            }
            cx.background_executor().timer(std::time::Duration::from_millis(150)).await;
        }
    })
    .detach();
}

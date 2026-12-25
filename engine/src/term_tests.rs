use super::*;
use std::sync::mpsc::{Receiver, channel};
use std::time::Instant;

/// A folder that goes when the test does.
struct Place(std::path::PathBuf);

impl Drop for Place {
    fn drop(&mut self) {
        if let Err(err) = std::fs::remove_dir_all(&self.0) {
            eprintln!("the test's folder stays: {err}");
        }
    }
}

/// Something harmless in place of Claude: `sh` with a script, on a screen of 40 by 6.
fn pretend(script: &str) -> (Term, Receiver<Heard>, Place) {
    let (sender, heard) = channel();
    let tell: Tell = Arc::new(move |event| drop(sender.send(event)));
    let folder = std::env::temp_dir().canonicalize().unwrap().join(format!("bellboard-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(folder.join("bin")).unwrap();
    let claude = folder.join("bin/claude");
    std::fs::write(&claude, format!("#!/bin/sh\n{script}")).unwrap();
    std::fs::set_permissions(&claude, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    std::fs::write(folder.join(".zshrc"), format!("PATH={}:/usr/bin:/bin\n", folder.join("bin").display())).unwrap();
    let env = vec![("ZDOTDIR".into(), folder.to_string_lossy().into_owned())];
    let launch = shell::Launch { shell: "/bin/zsh".into(), folder, env, args: vec!["--resume".into(), "x y".into()] };
    let place = Place(launch.folder.clone());
    (Term::start(&launch, 40, 6, false, tell).unwrap(), heard, place)
}

fn wait(term: &mut Term, heard: &Receiver<Heard>, until: impl Fn(&Screen) -> bool) -> Screen {
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(20) {
        if let Ok(Heard::Screen(event)) = heard.recv_timeout(Duration::from_millis(20)) {
            term.on_event(event);
        }
        let screen = term.screen();
        if until(&screen) {
            return screen;
        }
    }
    panic!("the screen never came: {}", term.text());
}

fn has(text: &str) -> impl Fn(&Screen) -> bool {
    move |screen| screen.rows.iter().flatten().any(|run| run.text.contains(text))
}

fn run(at: u16, cells: u16, text: &str, ink: Option<u32>, paper: Option<u32>, style: u8) -> Run {
    Run { at, cells, text: text.into(), ink, paper, style }
}

fn ended(heard: &Receiver<Heard>) {
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(20) {
        if let Ok(Heard::Ended { .. }) = heard.recv_timeout(Duration::from_millis(50)) {
            return;
        }
    }
    panic!("it did not end");
}

#[test]
fn a_screen_is_runs_of_cells_that_look_the_same() {
    let script = r#"printf 'plain   \033[1;31mred\033[0m 日本 e\314\201x\n\033[44m  \033[0m\033[7mturned\033[0m end\n\033[4m \033[0m\033[2mdim\033[0m\033[8mhidden\033[0m\n%s %s' "$1" "$2"; exec cat"#;
    let (mut term, heard, _place) = pretend(script);
    let screen = wait(&mut term, &heard, has("--resume x y"));
    let red = Some(0xc2291d);
    assert_eq!(
        screen.rows[0],
        [
            run(0, 5, "plain", None, None, 0),
            run(8, 3, "red", red, None, BOLD),
            run(12, 4, "日本", None, None, 0),
            run(17, 1, "e\u{301}", None, None, 0),
            run(18, 1, "x", None, None, 0),
        ]
    );
    assert_eq!(
        screen.rows[1],
        [
            run(0, 2, "  ", None, Some(0x1f5fc4), 0),
            run(2, 6, "turned", Some(0xfafaf8), Some(0x2b2c31), 0),
            run(9, 3, "end", None, None, 0),
        ]
    );
    assert_eq!(screen.rows[2], [run(0, 1, " ", None, None, UNDERLINE), run(1, 3, "dim", None, None, DIM)]);
    assert_eq!((screen.columns, screen.lines, screen.back), (40, 6, 0));
    assert_eq!(screen.cursor, Some(Cursor { column: 12, line: 3, shape: CursorShape::Block }));

    term.mouse(MouseAct::Press, 0, 0, 1, Held::default());
    term.mouse(MouseAct::Drag, 0, 0, 1, Held::default());
    assert_eq!(term.selected(), None, "a shaky click selects nothing");
    term.mouse(MouseAct::Drag, 4, 0, 1, Held::default());
    term.mouse(MouseAct::Release, 4, 0, 1, Held::default());
    assert_eq!(term.selected().as_deref(), Some("plain"));
    assert_eq!(term.screen().rows[0][0], run(0, 5, "plain", None, None, SELECTED));
    term.mouse(MouseAct::Press, 9, 0, 2, Held::default());
    assert_eq!(term.selected().as_deref(), Some("red"));
    term.end();
    ended(&heard);
}

#[test]
fn typing_resizing_and_scrolling_back() {
    let (mut term, heard, _place) = pretend("for n in 1 2 3 4 5 6 7 8 9; do echo line $n; done; exec cat");
    wait(&mut term, &heard, has("line 9"));
    term.type_text("hé", false);
    wait(&mut term, &heard, has("hé"));
    term.scroll(3, 0, 0);
    let back = term.screen();
    assert_eq!((back.back, back.rows[0][0].text.as_str()), (3, "line 2"));
    assert_eq!(back.cursor, None);
    term.key("backspace", Held::default());
    assert_eq!(term.screen().back, 0, "typing comes back to the present");
    term.resize(60, 20);
    let screen = term.screen();
    assert_eq!((screen.columns, screen.lines, screen.rows.len()), (60, 20, 20));
    assert!(has("line 1")(&screen));
    term.end();
    ended(&heard);
}

#[test]
fn a_program_can_follow_the_mouse_and_the_colours() {
    let script = r#"stty raw -echo; printf '\033[?1000h\033[?1006h\033]11;?\033\\ready'; exec cat -v"#;
    let (mut term, heard, _place) = pretend(script);
    wait(&mut term, &heard, has("rgb:fafa/fafa/f8f8"));
    term.mouse(MouseAct::Press, 4, 1, 1, Held::default());
    term.mouse(MouseAct::Release, 4, 1, 1, Held::default());
    term.scroll(-1, 0, 0);
    term.wear(true);
    // It is longer than a line of this screen, so it wraps.
    wait(&mut term, &heard, |screen| {
        let text: String = screen.rows.iter().flatten().map(|run| run.text.as_str()).collect();
        ["[<0;5;2M", "[<0;5;2m", "[<65;1;1M", "997;1n"].iter().all(|told| text.contains(told))
    });
    term.end();
    ended(&heard);
}

#[test]
fn numbered_colours_follow_the_standard_cube() {
    assert_eq!(number(palette(16, false)), 0);
    assert_eq!(number(palette(231, false)), 0xffffff);
    assert_eq!(number(palette(208, true)), 0xff8700);
    assert_eq!(number(palette(244, true)), 0x808080);
}

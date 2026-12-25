//! The board drawn off-screen, with harmless programs in place of Claude and the mouse moved by hand.

use super::{Board, Landing, Launch, Row, Selected};
use crate::claude::Activity;
use crate::layout::{Layout, Node, Side, Zone};
use crate::store::{Saved, State};
use crate::term::Terminal;
use crate::theme::{Look, Theme};
use crate::voice::Heard;
use gpui::{
    AppContext, HeadlessAppContext, InputEvent, MouseButton, MouseDownEvent, MouseMoveEvent, MouseUpEvent,
    PlatformInput, WindowAppearance, WindowHandle, point, px, size,
};
use std::sync::Arc;
use std::time::Duration;

const WIDTH: f32 = 1240.0;
const HEIGHT: f32 = 800.0;
/// Where the panes begin, after the sidebar.
const STAGE: f32 = 272.0;

const NAMES: [(&str, &str, Activity); 4] = [
    ("kitchen", "Herb planting choice", Activity::Ready),
    ("garden", "Water the beds in the evening", Activity::Working),
    ("orchard", "Prune the old pear", Activity::NeedsOk),
    ("cellar", "Label every jar", Activity::Ready),
];

struct Stage {
    cx: HeadlessAppContext,
    window: WindowHandle<Board>,
}

impl Stage {
    fn new(look: Look) -> Self {
        let text = Arc::new(gpui_platform_apple::AppleTextSystem::new());
        let mut cx = HeadlessAppContext::with_platform(text, Arc::new(()), gpui_platform::current_headless_renderer);
        cx.update(crate::bind_keys);
        cx.update(crate::add_fonts);
        let state = State { look, muted: true, ..State::default() };
        let window = cx
            .open_window(size(px(WIDTH), px(HEIGHT)), |window, cx| cx.new(|cx| Board::new(state, window, cx)))
            .expect("a window opens off-screen");
        let mut stage = Self { cx, window };
        stage.with(|board, window, cx| {
            board.active = true;
            for (name, title, activity) in NAMES {
                let cwd = format!("/Users/me/{name}").into();
                let key = board.add_row(Saved { session_id: name.into(), cwd, name: Some(title.into()), guest: None });
                let screen = format!("\\033[1m{name}\\033[0m\\r\\n\\r\\n\\033[33m*\\033[0m {title}\\r\\n\\r\\n> ");
                let launch = Launch::pretend(&screen, board.cell_width).expect("a shell starts");
                let theme = board.theme;
                let terminal = cx.new(|cx| Terminal::new(launch, 8.0, theme, cx));
                let row = board.row_mut(key).expect("just added");
                (row.terminal, row.activity) = (Some(terminal), Some(activity));
            }
            board.select(Selected::Row(0), window, cx);
        });
        std::thread::sleep(Duration::from_millis(250));
        stage.draw();
        stage
    }

    fn with<R>(&mut self, f: impl FnOnce(&mut Board, &mut gpui::Window, &mut gpui::Context<Board>) -> R) -> R {
        self.window.update(&mut self.cx, f).expect("the window is open")
    }

    fn draw(&mut self) {
        self.cx.run_until_parked();
        let drawn = self.cx.update_window(self.window.into(), |_, window, cx| window.draw(cx).clear(cx));
        drawn.expect("the window draws");
    }

    fn event(&mut self, event: PlatformInput) {
        let sent = self.cx.update_window(self.window.into(), |_, window, cx| {
            window.dispatch_event(event, cx);
        });
        sent.expect("the window takes input");
        self.draw();
    }

    fn press(&mut self, x: f32, y: f32, click_count: usize) {
        let (button, position) = (MouseButton::Left, point(px(x), px(y)));
        self.event(MouseDownEvent { button, position, click_count, ..Default::default() }.to_platform_input());
    }

    fn move_to(&mut self, x: f32, y: f32) {
        let position = point(px(x), px(y));
        let pressed_button = Some(MouseButton::Left);
        self.event(MouseMoveEvent { position, pressed_button, ..Default::default() }.to_platform_input());
    }

    fn let_go(&mut self, x: f32, y: f32, click_count: usize) {
        let (button, position) = (MouseButton::Left, point(px(x), px(y)));
        self.event(MouseUpEvent { button, position, click_count, ..Default::default() }.to_platform_input());
    }

    fn drag(&mut self, from: (f32, f32), to: (f32, f32)) {
        self.press(from.0, from.1, 1);
        self.move_to(from.0 + 6.0, from.1 + 6.0);
        self.move_to(to.0, to.1);
        self.let_go(to.0, to.1, 1);
    }

    fn keys(&mut self, keys: &'static str) {
        let key = gpui::Keystroke::parse(keys).expect("a key");
        let sent = self.cx.update_window(self.window.into(), |_, window, cx| {
            window.dispatch_keystroke(key, cx);
        });
        sent.expect("the window takes keys");
        self.draw();
    }

    fn layout(&mut self) -> Layout {
        self.with(|board, _, _| board.layout.clone())
    }

    fn selected(&mut self) -> Selected {
        self.with(|board, _, _| board.selected)
    }

    fn arrange(&mut self, layout: Layout) {
        self.with(|board, window, cx| {
            board.layout = layout;
            board.select(Selected::Row(0), window, cx);
        });
        self.draw();
    }
}

/// The middle of a line in the sidebar.
fn line(index: usize) -> (f32, f32) {
    (120.0, 52.0 + 27.0 + index as f32 * 56.0)
}

fn pair() -> Layout {
    Layout(Some(Node::Row(vec![(0.5, Node::Pane(0)), (0.5, Node::Pane(1))])))
}

#[test]
fn dragging_from_the_sidebar_splits_where_it_is_dropped() {
    let mut stage = Stage::new(Look::Clean);
    assert_eq!(stage.layout(), Layout(Some(Node::Pane(0))));
    stage.drag(line(1), (WIDTH - 40.0, 400.0));
    assert_eq!(stage.layout(), pair());
    assert_eq!(stage.selected(), Selected::Row(1));
    stage.drag(line(2), (WIDTH - 200.0, HEIGHT - 20.0));
    let right = Node::Column(vec![(0.5, Node::Pane(1)), (0.5, Node::Pane(2))]);
    assert_eq!(stage.layout(), Layout(Some(Node::Row(vec![(0.5, Node::Pane(0)), (0.5, right)]))));
}

#[test]
fn the_place_shown_while_dragging_is_the_place_it_lands() {
    let mut stage = Stage::new(Look::Clean);
    let (x, y) = line(1);
    stage.press(x, y, 1);
    stage.move_to(x + 6.0, y + 6.0);
    stage.move_to(STAGE + 20.0, 400.0);
    let landing = stage.with(|board, _, _| board.landing).expect("it shows where it would go");
    assert_eq!(landing, Landing { key: 1, target: 0, zone: Zone::Beside(Side::Left) });
    let (w, h) = (WIDTH - STAGE, HEIGHT);
    let shown = stage.with(|board, _, _| board.landing_rect(landing, w, h));
    stage.let_go(STAGE + 20.0, 400.0, 1);
    let landed = stage.layout().measure(w, h).0.into_iter().find(|(key, _)| *key == 1).map(|(_, rect)| rect);
    assert_eq!(shown, landed);
    // Dropped back on the sidebar, nothing moves.
    let before = stage.layout();
    stage.drag((STAGE + 100.0, 20.0), (100.0, 700.0));
    assert_eq!(stage.layout(), before);
}

#[test]
fn headers_carry_their_pane_and_the_middle_swaps() {
    let mut stage = Stage::new(Look::Clean);
    stage.arrange(pair());
    stage.drag((STAGE + 200.0, 20.0), (STAGE + 700.0, 400.0));
    assert_eq!(stage.layout().keys(), [1, 0]);
}

#[test]
fn dividers_resize_are_remembered_and_even_out() {
    let mut stage = Stage::new(Look::Clean);
    stage.arrange(pair());
    let middle = STAGE + (WIDTH - STAGE) / 2.0;
    let to = STAGE + (WIDTH - STAGE) * 0.75;
    stage.drag((middle, 300.0), (to, 300.0));
    let share = |layout: &Layout| match &layout.0 {
        Some(Node::Row(parts)) => parts[0].0,
        _ => panic!("still a row"),
    };
    assert!((share(&stage.layout()) - 0.75).abs() < 0.01);
    let saved = crate::store::load(&crate::store::dir()).layout;
    assert!((share(&saved) - 0.75).abs() < 0.01, "a new size is kept for the next launch");
    stage.press(to, 300.0, 2);
    stage.let_go(to, 300.0, 2);
    assert_eq!(stage.layout(), pair());
}

#[test]
fn a_click_moves_between_panes_and_changes_nothing_else() {
    let mut stage = Stage::new(Look::Clean);
    stage.arrange(pair());
    stage.press(STAGE + 700.0, 400.0, 1);
    stage.let_go(STAGE + 700.0, 400.0, 1);
    assert_eq!(stage.selected(), Selected::Row(1));
    assert_eq!(stage.layout(), pair());
    // From the sidebar, one already in view is gone to; another takes the place of this one.
    let (x, y) = line(0);
    stage.press(x, y, 1);
    stage.let_go(x, y, 1);
    assert_eq!((stage.selected(), stage.layout()), (Selected::Row(0), pair()));
    let (x, y) = line(3);
    stage.press(x, y, 1);
    stage.let_go(x, y, 1);
    assert_eq!(stage.layout().keys(), [3, 1]);
}

#[test]
fn keys_arrange_the_panes() {
    let mut stage = Stage::new(Look::Clean);
    stage.keys("cmd-e");
    assert_eq!(stage.layout().keys(), [0, 1, 2, 3]);
    stage.keys("cmd-alt-right");
    assert_eq!(stage.selected(), Selected::Row(1));
    stage.keys("cmd-e");
    assert_eq!(stage.layout().keys(), [1], "back to one pane, on the session last looked at");
    stage.arrange(pair());
    stage.keys("cmd-shift-enter");
    assert!(stage.with(|board, _, _| board.enlarged));
    stage.keys("cmd-shift-enter");
    assert!(!stage.with(|board, _, _| board.enlarged));
    stage.keys("cmd-alt-w");
    assert_eq!(stage.layout().keys(), [1]);
    assert_eq!(stage.with(|board, _, _| board.rows.len()), 4, "out of view is not closed");
}

#[test]
fn splitting_puts_the_chosen_session_there() {
    let mut stage = Stage::new(Look::Clean);
    stage.keys("cmd-shift-d");
    stage.with(|board, window, cx| board.pick(super::Pick::Go(3), window, cx));
    assert_eq!(stage.layout(), Layout(Some(Node::Column(vec![(0.5, Node::Pane(0)), (0.5, Node::Pane(3))]))));
    // Changing your mind leaves nothing behind for the next choice.
    stage.keys("cmd-d");
    stage.keys("escape");
    stage.with(|board, window, cx| board.select(Selected::Row(1), window, cx));
    assert_eq!(stage.layout().keys(), [0, 1]);
}

#[test]
fn rows_reorder_by_dragging() {
    let mut stage = Stage::new(Look::Clean);
    stage.drag(line(0), line(2));
    let order = |rows: &[Row]| rows.iter().map(|row| row.key).collect::<Vec<_>>();
    assert_eq!(stage.with(|board, _, _| order(&board.rows)), [1, 2, 0, 3]);
}

#[test]
fn spoken_words_reach_the_prompt_only_when_meant_to() {
    let mut stage = Stage::new(Look::Clean);
    let screen = |stage: &mut Stage| {
        std::thread::sleep(Duration::from_millis(120));
        stage.draw();
        stage.with(|board, _, cx| board.rows[0].terminal.as_ref().expect("awake").read(cx).text())
    };
    stage.with(|board, _, _| board.pretend_to_listen(0, "water the pear", ""));
    stage.draw();
    stage.keys("escape");
    assert!(stage.with(|board, _, _| board.voice.is_none()));
    assert!(!screen(&mut stage).contains("water the pear"));

    stage.with(|board, _, _| board.pretend_to_listen(0, "water the pear", ""));
    stage.draw();
    stage.keys("cmd-r");
    stage.with(|board, _, cx| board.hear(Heard::Done("water the pear".into()), cx));
    assert!(screen(&mut stage).contains("> water the pear"));
}

/// `BELLBOARD_PICTURES=<folder> cargo test pictures -- --ignored`
#[test]
#[ignore = "writes pictures to look at"]
fn pictures() {
    let folder = std::path::PathBuf::from(std::env::var_os("BELLBOARD_PICTURES").expect("a folder"));
    for (look, name) in [(Look::Clean, "clean"), (Look::Board, "board")] {
        for (appearance, shade) in [(WindowAppearance::Light, "light"), (WindowAppearance::Dark, "dark")] {
            let mut stage = Stage::new(look);
            stage.with(|board, _, cx| board.wear(Theme::of(look, appearance), cx));
            stage.keys("cmd-e");
            stage.with(|board, _, _| board.pretend_to_listen(0, "Open the settings screen", " and move the save"));
            stage.draw();
            let (x, y) = line(3);
            if shade == "dark" {
                stage.press(x, y, 1);
                stage.move_to(x + 6.0, y + 6.0);
                stage.move_to(WIDTH - 60.0, 200.0);
            }
            let picture = stage.cx.capture_screenshot(stage.window.into()).expect("a picture");
            picture.save(folder.join(format!("{name}-{shade}.png"))).expect("saved");
        }
    }
}

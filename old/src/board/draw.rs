//! How the board looks.

use super::talk::{Hearing, LEVELS, Voice};
use super::*;
use crate::buddy;
use crate::icons::{self, icon};

const SIDEBAR: f32 = 272.0;

/// The room to the right of the sidebar, where the panes are.
pub(super) fn stage_size(window: &Window) -> Size<Pixels> {
    let whole = window.viewport_size();
    size(whole.width - px(SIDEBAR), whole.height)
}

/// What a line in the sidebar needs to know, wherever the session runs.
struct Entry<'a> {
    place: Selected,
    cwd: &'a std::path::Path,
    title: Option<&'a str>,
    activity: Option<Activity>,
    awake: bool,
    unseen: bool,
    rang: Option<Instant>,
    guest: Option<Guest>,
    act: Act,
}

impl Board {
    fn lean(&self, activity: Option<Activity>, rang: Option<Instant>, window: &Window, cx: &App) -> f32 {
        let lean = rang
            .filter(|_| activity.is_some_and(Activity::needs_you) && !cx.reduce_motion())
            .and_then(|rang| flow::swing(rang.elapsed().as_secs_f32()));
        if lean.is_some() {
            window.request_animation_frame();
        }
        lean.unwrap_or(0.0)
    }

    /// The hung bell of the Bell board look.
    fn hung_bell(&self, activity: Option<Activity>, lean: f32) -> impl IntoElement {
        let theme = self.theme;
        let needs = activity.is_some_and(Activity::needs_you);
        // Turning about the spring's top edge, which is half the frame above its middle.
        const HALF: f32 = 20.0;
        let turn = Transformation::rotate(radians(lean))
            .with_translation(point(px(-HALF * lean.sin()), px(HALF * (lean.cos() - 1.0))));
        let layer = |data: &str, color: Hsla| {
            svg()
                .data(data.as_bytes())
                .absolute()
                .top_0()
                .left_0()
                .w(px(28.0))
                .h(px(40.0))
                .text_color(color)
                .with_transformation(turn)
        };
        let iron = theme.ink_2;
        let brass = if theme.dark { rgb(0xb98d3a) } else { rgb(0xa67c2a) };
        let bell: Hsla = match activity {
            _ if needs => theme.amber,
            None => theme.ink_3.opacity(0.55),
            Some(_) => brass.into(),
        };
        div()
            .relative()
            .flex_none()
            .w(px(28.0))
            .h(px(40.0))
            .child(layer(icons::SPRING, iron))
            .child(layer(icons::CLAPPER, iron))
            .child(layer(icons::HUNG, bell))
            .when(activity.is_some(), |mark| {
                mark.child(layer(icons::SHINE, white().opacity(if needs { 0.85 } else { 0.4 })))
            })
    }

    fn glyph(&self, activity: Option<Activity>, awake: bool, unseen: bool, lean: f32, cx: &App) -> AnyElement {
        let theme = self.theme;
        // Starting looks like working: something is happening and nothing is asked of you.
        let activity = activity.or(awake.then_some(Activity::Working));
        let holder = div().flex().flex_none().items_center().justify_center().size(px(20.0));
        match activity {
            Some(activity) if activity.needs_you() => {
                const HALF: f32 = 8.0;
                let turn = Transformation::rotate(radians(lean))
                    .with_translation(point(px(-HALF * lean.sin()), px(HALF * (lean.cos() - 1.0))));
                holder.child(icon(icons::BELL, px(18.0), theme.amber).with_transformation(turn))
            }
            Some(Activity::Working) => {
                let arc = icon(icons::ARC, px(16.0), theme.ink_2);
                let arc = if cx.reduce_motion() {
                    arc
                } else {
                    arc.with_timed_transformation(
                        TimedTransformation::rotation(Duration::from_millis(1100), Transformation::default())
                            .with_max_fps(30.0),
                    )
                };
                holder
                    .relative()
                    .child(
                        div().absolute().inset(px(2.0)).child(icon(icons::RING, px(16.0), theme.ink_3.opacity(0.35))),
                    )
                    .child(arc)
            }
            Some(_) if unseen => holder.child(div().size(px(8.0)).rounded_full().bg(theme.ink)),
            // A guest at rest or asleep says it already.
            _ if !self.hide_buddy => holder,
            Some(_) => holder.child(icon(icons::RING, px(16.0), theme.ink_3)),
            None => holder.child(icon(icons::MOON, px(16.0), theme.ink_3)),
        }
        .into_any_element()
    }

    fn board_row(&self, entry: Entry, window: &Window, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let board = self.look == Look::Board;
        let Entry { place, cwd, title, activity, awake, unseen, .. } = entry;
        let selected = self.selected == place;
        let own = match place {
            Selected::Row(key) => Some(key),
            _ => None,
        };
        let on_show = !selected
            && matches!(self.selected, Selected::Row(_))
            && own.is_some_and(|key| self.layout.contains(key));
        let needs = activity.is_some_and(Activity::needs_you);
        let name = claude::folder_name(cwd);
        let state = match activity {
            Some(activity) => flow::state_words(activity, unseen, None),
            None if awake => "Starting".into(),
            None => "Asleep".into(),
        };
        let detail = match (needs, unseen, title) {
            (true, ..) => state.clone(),
            (_, true, Some(title)) => format!("Finished: {title}"),
            (_, false, Some(title)) => title.to_string(),
            _ => state.clone(),
        };
        let id: ElementId = match place {
            Selected::Row(key) => ("row", key).into(),
            Selected::Outside(pid) => ("outside", pid as u64).into(),
            Selected::Nothing => "nothing".into(),
        };
        let spoken = format!("{name}, {state}");
        let tip = format!("{state} in {}", claude::short_path(cwd));
        let lean = self.lean(activity, entry.rang, window, cx);
        let mark = if board {
            self.hung_bell(activity, lean).into_any_element()
        } else {
            self.glyph(activity, awake, unseen, lean, cx)
        };
        div()
            .id(id)
            .group("row")
            .role(gpui::Role::Button)
            .aria_label(spoken)
            .relative()
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.0))
            .h(px(if board { 58.0 } else { 54.0 }))
            .px(px(9.0))
            .rounded(px(if board { 6.0 } else { 10.0 }))
            .when(!selected, |row| row.hover(|row| row.bg(theme.hover)))
            .when(on_show, |row| row.bg(theme.selected.opacity(0.45)))
            .when(needs, |row| row.bg(theme.amber_wash))
            .when(selected && !needs, |row| row.bg(theme.selected))
            .border_1()
            .border_color(if selected && needs { theme.amber } else { transparent_black() })
            .when_some(entry.guest.filter(|_| !self.hide_buddy), |row, guest| {
                row.child(buddy::guest(guest, entry.act, self.tick, theme.dark))
            })
            .child(
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_w_0()
                    .child(
                        div()
                            .truncate()
                            .text_size(px(if board { 16.0 } else { 14.0 }))
                            .font_weight(if needs || unseen { FontWeight::BOLD } else { FontWeight::MEDIUM })
                            .text_color(if activity.is_none() { theme.ink_2 } else { theme.ink })
                            .child(name.clone()),
                    )
                    .child(
                        div()
                            .truncate()
                            .text_size(px(if board { 13.0 } else { 12.0 }))
                            .when(needs, |line| line.font_weight(FontWeight::MEDIUM))
                            .text_color(if needs { theme.amber_ink } else { theme.ink_2 })
                            .child(detail),
                    ),
            )
            .child(
                // Closing takes the place of the state it covers, so nothing shifts on hover.
                div()
                    .relative()
                    .flex()
                    .flex_none()
                    .items_center()
                    .justify_center()
                    .w(px(28.0))
                    .h_full()
                    .child(
                        div()
                            .when(board, |mark| mark.absolute().top_0())
                            .when(own.is_some(), |mark| mark.group_hover("row", |mark| mark.invisible()))
                            .child(mark),
                    )
                    .when_some(own, |slot, key| {
                        slot.child(
                            div()
                                .absolute()
                                .inset_0()
                                .flex()
                                .items_center()
                                .justify_center()
                                .invisible()
                                .group_hover("row", |button| button.visible())
                                .child(
                                    self.button(("close", key), icons::CLOSE, "Close session", Some("⌘W"), 24.0)
                                        .on_click(cx.listener(move |this, _, window, cx| {
                                            cx.stop_propagation();
                                            this.ask_close(key, window, cx);
                                        })),
                                ),
                        )
                    }),
            )
            .tooltip(tooltip(theme, tip, None))
            .on_click(cx.listener(move |this, _, window, cx| this.select(place, window, cx)))
            .when_some(own, |row, key| {
                row.on_drag(Dragged(key), self.carried(name, entry.guest))
                    .drag_over::<Dragged>(move |row, _, _, _| row.border_color(theme.ink_3))
                    .on_drop(cx.listener(move |this, dragged: &Dragged, _, cx| this.reorder(dragged.0, key, cx)))
            })
    }

    /// What hangs from the pointer while a session is dragged.
    fn carried(
        &self,
        name: String,
        guest: Option<Guest>,
    ) -> impl Fn(&Dragged, Point<Pixels>, &mut Window, &mut App) -> Entity<Carried> + 'static {
        let (theme, name) = (self.theme, SharedString::from(name));
        let guest = guest.filter(|_| !self.hide_buddy);
        move |_, offset, _, cx| cx.new(|_| Carried { theme, name: name.clone(), guest, offset })
    }

    fn button(
        &self,
        id: impl Into<ElementId>,
        glyph: &str,
        label: &'static str,
        keys: Option<&'static str>,
        side: f32,
    ) -> Stateful<Div> {
        let theme = self.theme;
        div()
            .id(id)
            .role(gpui::Role::Button)
            .aria_label(label)
            .flex()
            .flex_none()
            .items_center()
            .justify_center()
            .size(px(side))
            .rounded(px(7.0))
            .hover(|button| button.bg(theme.ink.opacity(0.08)))
            .active(|button| button.bg(theme.ink.opacity(0.14)))
            .child(icon(glyph, px(side * 0.62), theme.ink_2))
            .tooltip(tooltip(theme, label.into(), keys))
    }

    fn words_button(&self, id: &'static str, words: impl Into<SharedString>, main: bool) -> Stateful<Div> {
        let theme = self.theme;
        let words = words.into();
        div()
            .id(id)
            .role(gpui::Role::Button)
            .aria_label(words.clone())
            .flex()
            .flex_none()
            .items_center()
            .h(px(32.0))
            .px(px(14.0))
            .rounded(px(8.0))
            .text_size(px(13.5))
            .font_weight(FontWeight::MEDIUM)
            .map(|button| {
                if main {
                    button
                        .bg(theme.ink)
                        .text_color(theme.stage)
                        .hover(|button| button.bg(theme.ink.opacity(0.86)))
                } else {
                    button
                        .bg(theme.ink.opacity(0.07))
                        .text_color(theme.ink)
                        .hover(|button| button.bg(theme.ink.opacity(0.12)))
                }
            })
            .child(words)
    }

    fn sidebar(&self, window: &Window, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let heading = |words: &'static str| {
            div()
                .flex_none()
                .px(px(10.0))
                .pt(px(18.0))
                .pb(px(6.0))
                .text_size(px(12.0))
                .text_color(theme.ink_2)
                .child(words)
        };
        div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(SIDEBAR))
            .h_full()
            .bg(theme.sidebar)
            .border_r_1()
            .border_color(theme.line)
            .on_drop(cx.listener(|this, paths: &ExternalPaths, window, cx| {
                for path in paths.paths().iter().filter(|path| path.is_dir()) {
                    this.open_folder(path.clone(), window, cx);
                }
            }))
            .child(
                div()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(2.0))
                    .h(px(52.0))
                    .pr(px(10.0))
                    .child(div().flex_1().h_full().on_mouse_down(MouseButton::Left, move_window))
                    .child(
                        self.button(
                            "all",
                            if self.before.is_some() { icons::BACK } else { icons::WALL },
                            if self.before.is_some() { "Put the panes back" } else { "Lay out everything" },
                            Some("⌘E"),
                            30.0,
                        )
                        .on_click(cx.listener(|this, _, window, cx| this.lay_out_all(&LayOutAll, window, cx))),
                    )
                    .child(
                        self.button("new", icons::PLUS, "New session", Some("⌘N"), 30.0)
                            .on_click(cx.listener(|this, _, window, cx| this.show_opener(window, cx))),
                    ),
            )
            .child(
                div()
                    .id("rows")
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap(px(2.0))
                    .px(px(8.0))
                    .overflow_y_scroll()
                    .children(self.rows.iter().map(|row| {
                        let entry = Entry {
                            place: Selected::Row(row.key),
                            cwd: &row.saved.cwd,
                            title: row.saved.name.as_deref(),
                            activity: row.activity,
                            awake: row.terminal.is_some(),
                            unseen: row.unseen,
                            rang: row.rang,
                            guest: row.saved.guest,
                            act: self.act(row),
                        };
                        self.board_row(entry, window, cx)
                    }))
                    .when(!self.outside.is_empty(), |list| list.child(heading("In other windows")))
                    .children(self.outside.iter().map(|outside| {
                        let entry = Entry {
                            place: Selected::Outside(outside.live.pid),
                            cwd: &outside.live.cwd,
                            title: outside.live.title(),
                            activity: Some(outside.activity),
                            awake: true,
                            unseen: outside.unseen,
                            rang: outside.rang,
                            guest: Some(outside.guest),
                            act: act(Some(outside.activity), true, outside.unseen),
                        };
                        self.board_row(entry, window, cx)
                    })),
            )
            .when(!self.hide_buddy, |bar| bar.child(self.lobby(cx)))
    }

    fn lobby(&self, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let mut needing = Vec::new();
        let mut finished = Vec::new();
        let names: Vec<String> = self
            .rows
            .iter()
            .map(|row| claude::folder_name(&row.saved.cwd))
            .chain(self.outside.iter().map(|outside| claude::folder_name(&outside.live.cwd)))
            .collect();
        for (pull, name) in self.pulls().iter().zip(&names) {
            match pull {
                Pull::NeedsYou => needing.push(name.as_str()),
                Pull::Finished => finished.push(name.as_str()),
                Pull::None => {}
            }
        }
        let activities = || {
            let ours = self.rows.iter().filter_map(|row| row.activity);
            ours.chain(self.outside.iter().map(|outside| outside.activity))
        };
        let working = activities().filter(|activity| *activity == Activity::Working).count();
        let ready = activities().filter(|activity| *activity == Activity::Ready).count();
        let words = flow::summary(&needing, &finished, working, ready);
        let calling = !needing.is_empty() || !finished.is_empty();
        // The bubble's tail is built from the same three-pixel squares as he is.
        let tail = |left: f32, top: f32, height: f32| {
            div().absolute().left(px(left)).top(px(top)).w(px(3.0)).h(px(height)).bg(theme.raised)
        };
        div()
            .id("bellhop")
            .role(gpui::Role::Button)
            .aria_label(words.clone())
            .flex()
            .flex_none()
            .items_center()
            .gap(px(12.0))
            .h(px(92.0))
            .px(px(10.0))
            .border_t_1()
            .border_color(theme.line)
            .hover(|lobby| lobby.bg(theme.hover))
            .child(buddy::bellhop(self.pose(), self.tick, theme))
            .child(
                div()
                    .relative()
                    .flex_1()
                    .min_w_0()
                    .text_size(px(13.0))
                    .text_color(theme.ink_2)
                    .when(calling, |bubble| {
                        bubble
                            .bg(theme.raised)
                            .text_color(theme.ink)
                            .font_weight(FontWeight::MEDIUM)
                            .rounded(px(9.0))
                            .px(px(11.0))
                            .py(px(8.0))
                            .child(tail(-3.0, 16.0, 9.0))
                            .child(tail(-6.0, 19.0, 6.0))
                    })
                    .child(words)
                    .when(calling, |bubble| {
                        bubble.child(
                            div()
                                .text_size(px(12.0))
                                .font_weight(FontWeight::NORMAL)
                                .text_color(theme.ink_2)
                                .child("⌘J to go there"),
                        )
                    }),
            )
            .on_click(cx.listener(|this, _, window, cx| this.next_waiting(&NextWaiting, window, cx)))
    }

    /// The bar above a page that is not a session of ours. It moves the window.
    fn header(&self) -> impl IntoElement {
        let theme = self.theme;
        let outside = match self.selected {
            Selected::Outside(pid) => self.outside.iter().find(|outside| outside.live.pid == pid),
            _ => None,
        };
        div()
            .on_mouse_down(MouseButton::Left, move_window)
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.0))
            .h(px(52.0))
            .px(px(24.0))
            .text_size(px(14.0))
            .when_some(outside, |bar, outside| {
                let minutes = outside.live.status_updated_at.map(minutes_since);
                bar.child(self.name_label(claude::folder_name(&outside.live.cwd), true))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .truncate()
                            .text_color(theme.ink_2)
                            .child(outside.live.title().unwrap_or_default().to_string()),
                    )
                    .child(
                        div()
                            .flex_none()
                            .text_size(px(13.0))
                            .text_color(theme.ink_2)
                            .child(flow::state_words(outside.activity, false, minutes)),
                    )
            })
    }

    fn name_label(&self, name: String, strong: bool) -> impl IntoElement {
        div()
            .flex_none()
            .font_weight(FontWeight::SEMIBOLD)
            .when(self.look == Look::Board, |label| label.text_size(px(17.0)))
            .text_color(if strong { self.theme.ink } else { self.theme.ink_2 })
            .child(name)
    }

    fn message(&self, title: impl Into<SharedString>, body: impl Into<SharedString>) -> Div {
        let theme = self.theme;
        div()
            .flex()
            .flex_col()
            .items_center()
            .justify_center()
            .size_full()
            .gap(px(8.0))
            .px(px(24.0))
            .pb(px(46.0))
            .child(
                div()
                    .text_size(px(20.0))
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(theme.ink)
                    .child(title.into()),
            )
            .child(
                div()
                    .max_w(px(440.0))
                    .text_center()
                    .text_size(px(14.0))
                    .line_height(px(21.0))
                    .text_color(theme.ink_2)
                    .child(body.into()),
            )
    }

    fn stage(&self, window: &Window, cx: &Context<Self>) -> AnyElement {
        let page = match self.selected {
            Selected::Row(key) => return self.panes(key, window, cx).into_any_element(),
            Selected::Outside(pid) => self.outside_page(pid, cx),
            Selected::Nothing => self.empty_page(cx),
        };
        div()
            .flex()
            .flex_col()
            .size_full()
            // Dropped here, a session has the whole stage to itself.
            .on_drop(cx.listener(|this, dragged: &Dragged, window, cx| this.land(dragged.0, window, cx)))
            .child(self.header())
            .child(div().flex_1().min_h_0().child(page))
            .into_any_element()
    }

    fn panes(&self, focused: u64, window: &Window, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let stage = stage_size(window);
        let (w, h): (f32, f32) = (stage.width.into(), stage.height.into());
        let (panes, dividers) = if self.enlarged {
            (vec![(focused, Rect { x: 0.0, y: 0.0, w, h })], Vec::new())
        } else {
            self.layout.measure(w, h)
        };
        let several = panes.len() > 1;
        let landing = self
            .landing
            .filter(|_| cx.has_active_drag() || cfg!(debug_assertions))
            .and_then(|landing| Some((landing.zone, self.landing_rect(landing, w, h)?)));
        div()
            .id("stage")
            .relative()
            .size_full()
            .overflow_hidden()
            .on_drag_move(cx.listener(|this, event: &DragMoveEvent<Dragged>, _, cx| this.drag_over(event, cx)))
            .on_drag_move(cx.listener(|this, event: &DragMoveEvent<Dividing>, _, cx| this.drag_divider(event, cx)))
            .on_drop(cx.listener(|this, dragged: &Dragged, window, cx| this.land(dragged.0, window, cx)))
            .on_drop(cx.listener(|this, _: &Dividing, _, _| this.save()))
            .children(panes.into_iter().filter_map(|(key, rect)| {
                let row = self.row(key)?;
                Some(at(rect).child(self.pane(row, rect, key == focused, several, window, cx)))
            }))
            .children(dividers.into_iter().enumerate().map(|(n, divider)| self.divider(n, divider, cx)))
            .when_some(landing, |stage, (zone, rect)| {
                let words = match zone {
                    Zone::Beside(_) => "Place here",
                    Zone::Swap => "Swap",
                };
                stage.child(
                    at(rect).p(px(6.0)).child(
                        div()
                            .size_full()
                            .flex()
                            .items_center()
                            .justify_center()
                            .rounded(px(10.0))
                            .border_2()
                            .border_color(theme.ink)
                            .bg(theme.stage.opacity(0.72))
                            .text_size(px(15.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(words),
                    ),
                )
            })
    }

    fn divider(&self, n: usize, divider: Divider, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        const GRIP: f32 = 9.0;
        let Divider { across, line, .. } = divider;
        let path = divider.path.clone();
        let grip = if across {
            Rect { x: line.x - GRIP / 2.0, w: GRIP, ..line }
        } else {
            Rect { y: line.y - GRIP / 2.0, h: GRIP, ..line }
        };
        at(grip)
            .id(("divider", n))
            .group("divider")
            .occlude()
            .flex()
            .items_center()
            .justify_center()
            .cursor(if across { CursorStyle::ResizeLeftRight } else { CursorStyle::ResizeUpDown })
            .child(
                div()
                    .map(|line| if across { line.w(px(1.0)).h_full() } else { line.h(px(1.0)).w_full() })
                    .bg(theme.line)
                    .group_hover("divider", |line| line.bg(theme.ink_3)),
            )
            .on_drag(Dividing(divider), |_, _, _, cx| cx.new(|_| Empty))
            // It covers the stage where it lies, so whatever is let go here has to be taken here.
            .on_drop(cx.listener(|this, _: &Dividing, _, _| this.save()))
            .on_drop(cx.listener(|this, dragged: &Dragged, window, cx| this.land(dragged.0, window, cx)))
            .on_click(cx.listener(move |this, event: &ClickEvent, _, cx| {
                if event.click_count() == 2 {
                    this.layout.even_out(&path);
                    this.save();
                    cx.notify();
                }
            }))
    }

    fn pane(&self, row: &Row, rect: Rect, focused: bool, several: bool, window: &Window, cx: &Context<Self>) -> impl IntoElement {
        let key = row.key;
        let edge = if several { (14.0, 6.0, 8.0) } else { (24.0, 12.0, 12.0) };
        let voice = self.voice.as_ref().filter(|voice| voice.key == key);
        div()
            .id(("pane", key))
            .relative()
            .flex()
            .flex_col()
            .size_full()
            .capture_any_mouse_down(cx.listener(move |this, _, window, cx| {
                if this.selected != Selected::Row(key) {
                    this.select(Selected::Row(key), window, cx);
                }
            }))
            .child(self.pane_header(row, rect.w, focused, several, window, cx))
            .child(div().flex_1().min_h_0().map(|body| match &row.terminal {
                Some(terminal) => {
                    body.pl(px(edge.0)).pr(px(edge.1)).pb(px(edge.2)).child(terminal.clone())
                }
                None => body.child(self.ended_page(row, cx)),
            }))
            .when_some(voice, |pane, voice| pane.child(self.speech(voice, rect, cx)))
    }

    fn pane_header(&self, row: &Row, width: f32, focused: bool, several: bool, window: &Window, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let board = self.look == Look::Board;
        let key = row.key;
        let name = claude::folder_name(&row.saved.cwd);
        let title = row.saved.name.clone().unwrap_or_else(|| claude::short_path(&row.saved.cwd));
        let needs = row.activity.is_some_and(Activity::needs_you);
        let minutes = row.live.as_ref().and_then(|live| live.status_updated_at).map(minutes_since);
        let state = match row.activity {
            Some(activity) => flow::state_words(activity, false, minutes),
            None if row.terminal.is_some() => "Starting".into(),
            None => String::new(),
        };
        let talking = self.voice.as_ref().is_some_and(|voice| voice.key == key);
        let lean = self.lean(row.activity, row.rang, window, cx);
        div()
            .id(("header", key))
            .flex()
            .flex_none()
            .items_center()
            .gap(px(10.0))
            .h(px(if several { 46.0 } else { 52.0 }))
            .pl(px(if several { 14.0 } else { 24.0 }))
            .pr(px(10.0))
            .text_size(px(14.0))
            .when(several && focused, |bar| bar.bg(theme.ink.opacity(0.045)))
            .when(several && needs, |bar| bar.bg(theme.amber_wash))
            .map(|bar| {
                if several {
                    bar.cursor(CursorStyle::OpenHand)
                        .on_drag(Dragged(key), self.carried(name.clone(), row.saved.guest))
                } else {
                    bar.on_mouse_down(MouseButton::Left, move_window)
                }
            })
            .when_some(row.saved.guest.filter(|_| !self.hide_buddy), |bar, guest| {
                bar.child(buddy::guest(guest, self.act(row), self.tick, theme.dark))
            })
            .child(self.name_label(name, focused || needs))
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .truncate()
                    .text_color(theme.ink_2)
                    .when(width >= 430.0, |bar| bar.child(title)),
            )
            .when(needs && !board, |bar| bar.child(self.glyph(row.activity, true, false, lean, cx)))
            .child(
                div()
                    .flex_none()
                    .text_size(px(13.0))
                    .text_color(if needs { theme.amber_ink } else { theme.ink_2 })
                    .when(needs, |words| words.font_weight(FontWeight::MEDIUM))
                    .child(state),
            )
            .child(
                div()
                    .flex()
                    .flex_none()
                    .when(focused && row.terminal.is_some(), |buttons| {
                        buttons.child(
                            self.button(
                                ("talk", key),
                                icons::MIC,
                                if talking { "Stop and put it in the prompt" } else { "Speak" },
                                Some("⌘R"),
                                28.0,
                            )
                            .when(talking, |button| button.bg(theme.ink.opacity(0.1)))
                            .on_click(cx.listener(move |this, _, window, cx| this.talk(key, window, cx))),
                        )
                    })
                    .when(focused && !self.enlarged, |buttons| {
                        buttons.child(
                            self.button(("split", key), icons::SPLIT, "Put a session beside this", Some("⌘D"), 28.0)
                                .on_click(cx.listener(|this, _, window, cx| this.split(Side::Right, window, cx))),
                        )
                    })
                    .when(focused && (several || self.enlarged), |buttons| {
                        let (glyph, label) = if self.enlarged {
                            (icons::SMALLER, "Put it back")
                        } else {
                            (icons::LARGER, "Enlarge")
                        };
                        buttons.child(
                            self.button(("enlarge", key), glyph, label, Some("⇧⌘⏎"), 28.0)
                                .on_click(cx.listener(|this, _, window, cx| this.enlarge(&Enlarge, window, cx))),
                        )
                    })
                    .when(focused && several, |buttons| {
                        buttons.child(
                            self.button(("away", key), icons::CLOSE, "Take out of view, keep it running", Some("⌥⌘W"), 28.0)
                                .on_click(cx.listener(move |this, _, window, cx| {
                                    this.take_out_of_view(key, window, cx)
                                })),
                        )
                    })
                    // The buttons drag nothing and move nothing.
                    .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation()),
            )
    }

    /// What is being said, over the foot of its pane, where the prompt is.
    fn speech(&self, voice: &Voice, rect: Rect, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let nothing = voice.settled.is_empty() && voice.guess.is_empty();
        let hint = match voice.hearing {
            Hearing::Starting => Some("Opening the microphone…".to_string()),
            Hearing::Downloading(progress) => {
                Some(format!("Getting Apple's speech model, once only: {:.0}%", progress * 100.0))
            }
            Hearing::Listening if nothing => Some("Listening. Say what you want done.".to_string()),
            Hearing::Finishing { .. } if nothing => Some("One moment…".to_string()),
            _ => None,
        };
        let spoken = format!("{}{}", voice.settled, voice.guess);
        let settled = voice.settled.len();
        // Squares like the ones the guests are made of, as tall as the voice is loud.
        let meter = voice.levels.iter().map(|level| {
            let squares = 1 + (level * 7.0).round() as usize;
            div().w(px(2.0)).h(px(squares as f32 * 2.0)).bg(theme.ink)
        });
        let finishing = matches!(voice.hearing, Hearing::Finishing { .. });
        div()
            .id("speech")
            .absolute()
            .left(px(12.0))
            .right(px(12.0))
            .bottom(px(12.0))
            .flex()
            .justify_center()
            .child(
                div()
                    .occlude()
                    .flex()
                    .flex_col()
                    .gap(px(12.0))
                    .w_full()
                    .max_w(px(680.0))
                    .p(px(14.0))
                    .rounded(px(14.0))
                    .bg(theme.raised)
                    .border_1()
                    .border_color(theme.line)
                    .shadow(vec![BoxShadow::new(px(0.0), px(10.0), theme.shadow).blur_radius(px(32.0))])
                    .child(
                        div()
                            .id("spoken")
                            .max_h(px((rect.h * 0.45).max(48.0)))
                            .overflow_y_scroll()
                            .text_size(px(16.0))
                            .line_height(px(24.0))
                            .map(|words| match hint {
                                Some(hint) => words.text_color(theme.ink_2).child(hint),
                                None => words.child(StyledText::new(spoken.clone()).with_highlights([(
                                    settled..spoken.len(),
                                    HighlightStyle { color: Some(theme.ink_2), ..Default::default() },
                                )])),
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(8.0))
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .gap(px(2.0))
                                    .w(px(LEVELS as f32 * 4.0))
                                    .h(px(16.0))
                                    .children(meter),
                            )
                            .child(div().flex_1())
                            .when(!finishing, |bar| {
                                let narrow = rect.w < 460.0;
                                let words = |full: &'static str, short: &'static str| if narrow { short } else { full };
                                bar.child(
                                    self.words_button("drop-words", words("Cancel  esc", "Cancel"), false)
                                        .on_click(cx.listener(|this, _, _, cx| this.drop_words(cx))),
                                )
                                .child(
                                    self.words_button("keep-words", words("Put in prompt  ⌘R", "Insert"), false)
                                        .on_click(cx.listener(|this, _, _, cx| this.finish_talking(false, cx))),
                                )
                                .child(
                                    self.words_button("send-words", words("Send  ⏎", "Send"), true)
                                        .on_click(cx.listener(|this, _, _, cx| this.finish_talking(true, cx))),
                                )
                            }),
                    ),
            )
    }

    fn ended_page(&self, row: &Row, cx: &Context<Self>) -> impl IntoElement {
        let key = row.key;
        let missing = row.ended.as_ref().is_some_and(|ended| ended.code == Some(127));
        let elsewhere = row.ended.as_ref().is_some_and(|ended| ended.elsewhere);
        let failed = row.ended.as_ref().filter(|ended| ended.code != Some(0) && !missing);
        let (title, body) = if elsewhere {
            (
                "This conversation is open in another window",
                "Close it there, then start it here. Two copies would write over each other.".to_string(),
            )
        } else if missing {
            (
                "Claude Code was not found",
                "Your login shell has no claude command. Install Claude Code, check that it runs in a terminal, then start this again.".to_string(),
            )
        } else if let Some(ended) = failed {
            let last: Vec<&str> =
                ended.last_words.lines().filter(|line| !line.trim().is_empty()).collect();
            let from = last.len().saturating_sub(4);
            ("This session stopped", last[from..].join("\n"))
        } else {
            ("This session has ended", "The conversation is saved. Start it again to carry on.".to_string())
        };
        self.message(title, body)
            .child(
                div()
                    .flex()
                    .gap(px(8.0))
                    .pt(px(10.0))
                    .child(self.words_button("again", "Start again", true).on_click(cx.listener(
                        move |this, _, window, cx| {
                            if let Some(row) = this.row_mut(key) {
                                row.ended = None;
                            }
                            this.select(Selected::Row(key), window, cx);
                        },
                    )))
                    .child(
                        self.words_button("remove", "Close", false)
                            .on_click(cx.listener(move |this, _, window, cx| this.close(key, window, cx))),
                    ),
            )
    }

    fn outside_page(&self, pid: u32, cx: &Context<Self>) -> AnyElement {
        let Some(outside) = self.outside.iter().find(|outside| outside.live.pid == pid) else {
            return div().into_any_element();
        };
        let app = self
            .host
            .as_ref()
            .filter(|(of, _)| *of == pid)
            .and_then(|(_, host)| host.app.clone());
        let place = app.clone().map_or("another window".to_string(), |app| format!("a {app} window"));
        let body = match outside.activity {
            Activity::Ready => "Move it here to carry on in Bellboard. It closes there and the conversation continues here.",
            Activity::Working => "You can move it here once it finishes what it is doing.",
            _ => "It is waiting for your answer there. Once you have replied and it finishes, you can move it here.",
        };
        let moving = self.moving == Some(pid);
        self.message(format!("This one is running in {place}"), body)
            .child(
                div()
                    .flex()
                    .gap(px(8.0))
                    .pt(px(10.0))
                    .when(outside.activity == Activity::Ready, |buttons| {
                        buttons.child(
                            self.words_button("move", if moving { "Moving…" } else { "Move here" }, true)
                                .on_click(cx.listener(move |this, _, window, cx| {
                                    this.move_here(pid, window, cx)
                                })),
                        )
                    })
                    .when_some(app, |buttons, app| {
                        buttons.child(
                            self.words_button(
                                "show",
                                format!("Show in {app}"),
                                outside.activity != Activity::Ready,
                            )
                            .on_click(cx.listener(|this, _, _, cx| this.show_outside(cx))),
                        )
                    }),
            )
            .into_any_element()
    }

    fn empty_page(&self, cx: &Context<Self>) -> AnyElement {
        self
                .message(
                    if self.rows.is_empty() && self.outside.is_empty() {
                        "Every Claude Code session, in one place"
                    } else {
                        "Choose a session"
                    },
                    "Start one in any folder, or pick up a conversation where you left it.",
                )
                .child(div().pt(px(10.0)).child(
                    self.words_button("first", "New session", true).on_click(cx.listener(
                        |this, _, window, cx| this.show_opener(window, cx),
                    )),
                ))
                .into_any_element()
    }

    fn ask(&self, ask: Ask, cx: &Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let (title, body, yes) = match ask {
            Ask::Close(key) => (
                format!(
                    "Close {} now?",
                    self.row(key).map(|row| claude::folder_name(&row.saved.cwd)).unwrap_or_default()
                ),
                "It is in the middle of something. The conversation is saved, but this turn stops here.",
                "Close session",
            ),
            Ask::Quit => (
                match self.unfinished() {
                    1 => "1 session is not finished".to_string(),
                    count => format!("{count} sessions are not finished"),
                },
                "Quitting stops the work now. What was said so far is saved and will be here next time.",
                "Quit",
            ),
        };
        div()
            .key_context("Ask")
            .occlude()
            .flex()
            .flex_col()
            .gap(px(8.0))
            .w(px(380.0))
            .p(px(22.0))
            .rounded(px(14.0))
            .bg(theme.raised)
            .border_1()
            .border_color(theme.line)
            .shadow(vec![BoxShadow::new(px(0.0), px(18.0), theme.shadow).blur_radius(px(48.0))])
            .child(div().text_size(px(16.0)).font_weight(FontWeight::SEMIBOLD).text_color(theme.ink).child(title))
            .child(div().text_size(px(13.5)).line_height(px(20.0)).text_color(theme.ink_2).child(body))
            .child(
                div()
                    .flex()
                    .justify_end()
                    .gap(px(8.0))
                    .pt(px(12.0))
                    .child(
                        self.words_button("cancel", "Keep going", false)
                            .on_click(cx.listener(|this, _, window, cx| this.put_away(window, cx))),
                    )
                    .child(
                        self.words_button("agree", yes, true)
                            .on_click(cx.listener(|this, _, window, cx| this.agree(window, cx))),
                    ),
            )
    }
}

fn at(rect: Rect) -> Div {
    div().absolute().left(px(rect.x)).top(px(rect.y)).w(px(rect.w)).h(px(rect.h))
}

struct Carried {
    theme: Theme,
    name: SharedString,
    guest: Option<Guest>,
    /// Where in the row or header it was picked up. The chip goes to the pointer instead.
    offset: Point<Pixels>,
}

impl Render for Carried {
    fn render(&mut self, window: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        // By the right edge, where most things are dropped, it hangs to the left instead.
        const WIDEST: f32 = 200.0;
        let over = window.mouse_position().x + px(WIDEST + 8.0) - window.viewport_size().width;
        let aside = px(8.0) - over.max(px(0.0));
        div().ml(self.offset.x + aside).pt(self.offset.y + px(8.0)).flex().child(
            div()
                .flex()
                .items_center()
                .max_w(px(WIDEST))
                .gap(px(8.0))
                .px(px(12.0))
                .py(px(6.0))
                .rounded(px(10.0))
                .bg(theme.raised)
                .border_1()
                .border_color(theme.line)
                .shadow(vec![BoxShadow::new(px(0.0), px(8.0), theme.shadow).blur_radius(px(24.0))])
                .font_family(theme.font)
                .text_size(px(14.0))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.ink)
                .when_some(self.guest, |chip, guest| chip.child(buddy::guest(guest, Act::Cheer, 0, theme.dark)))
                .child(div().min_w_0().truncate().child(self.name.clone())),
        )
    }
}

fn move_window(event: &MouseDownEvent, window: &mut Window, _: &mut App) {
    if event.click_count == 2 {
        window.titlebar_double_click();
    } else {
        window.start_window_move();
    }
}

fn minutes_since(milliseconds: u64) -> u64 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as u64;
    now.saturating_sub(milliseconds) / 60_000
}

struct Tip {
    theme: Theme,
    words: SharedString,
    keys: Option<&'static str>,
}

impl Render for Tip {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        div().pl(px(10.0)).pt(px(8.0)).child(
            div()
                .flex()
                .gap(px(8.0))
                .px(px(9.0))
                .py(px(5.0))
                .rounded(px(7.0))
                .bg(theme.raised)
                .border_1()
                .border_color(theme.line)
                .shadow(vec![BoxShadow::new(px(0.0), px(4.0), theme.shadow.opacity(0.6)).blur_radius(px(14.0))])
                .font_family(theme.font)
                .text_size(px(12.5))
                .text_color(theme.ink)
                .child(self.words.clone())
                .when_some(self.keys, |tip, keys| tip.child(div().text_color(theme.ink_2).child(keys))),
        )
    }
}

fn tooltip(
    theme: Theme,
    words: String,
    keys: Option<&'static str>,
) -> impl Fn(&mut Window, &mut App) -> AnyView + 'static {
    let words: SharedString = words.into();
    move |_, cx| cx.new(|_| Tip { theme, words: words.clone(), keys }).into()
}

impl Render for Board {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let context = match &self.sheet {
            Some(Sheet::Ask(_)) => "Board Ask",
            None if self.voice.is_some() => "Board Voice",
            _ => "Board",
        };
        let sheet = self.sheet.as_ref().map(|sheet| match sheet {
            Sheet::Opener(opener, _) => opener.clone().into_any_element(),
            Sheet::Ask(ask) => self.ask(*ask, cx).into_any_element(),
        });
        div()
            .key_context(context)
            .track_focus(&self.focus)
            .relative()
            .flex()
            .size_full()
            .font_family(theme.font)
            .text_color(theme.ink)
            .on_action(cx.listener(|this, _: &NewSession, window, cx| this.show_opener(window, cx)))
            .on_action(cx.listener(|this, _: &CloseSession, window, cx| match this.selected {
                Selected::Row(key) if this.sheet.is_none() => this.ask_close(key, window, cx),
                _ => {}
            }))
            .on_action(cx.listener(|this, _: &ReopenSession, window, cx| {
                if let Some((at, saved)) = this.closed.pop() {
                    if !this.rows.iter().any(|row| row.saved.session_id == saved.session_id) {
                        this.add_row(saved.clone());
                        let last = this.rows.len() - 1;
                        this.rows[at.min(last)..].rotate_right(1);
                    }
                    this.open_saved(saved, window, cx);
                }
            }))
            .on_action(cx.listener(Self::next_waiting))
            .on_action(cx.listener(|this, _: &NextSession, window, cx| this.step(1, window, cx)))
            .on_action(cx.listener(|this, _: &PreviousSession, window, cx| this.step(-1, window, cx)))
            .on_action(cx.listener(|this, GoTo(index): &GoTo, window, cx| {
                if let Some(place) = this.places().get(*index) {
                    this.select(*place, window, cx);
                }
            }))
            .on_action(cx.listener(Self::lay_out_all))
            .on_action(cx.listener(Self::enlarge))
            .on_action(cx.listener(|this, _: &SplitRight, window, cx| this.split(Side::Right, window, cx)))
            .on_action(cx.listener(|this, _: &SplitDown, window, cx| this.split(Side::Below, window, cx)))
            .on_action(cx.listener(|this, _: &LookLeft, window, cx| this.look(Side::Left, window, cx)))
            .on_action(cx.listener(|this, _: &LookRight, window, cx| this.look(Side::Right, window, cx)))
            .on_action(cx.listener(|this, _: &LookUp, window, cx| this.look(Side::Above, window, cx)))
            .on_action(cx.listener(|this, _: &LookDown, window, cx| this.look(Side::Below, window, cx)))
            .on_action(cx.listener(|this, _: &TakeOutOfView, window, cx| {
                if let Selected::Row(key) = this.selected {
                    this.take_out_of_view(key, window, cx);
                }
            }))
            .on_action(cx.listener(|this, _: &Talk, window, cx| match this.selected {
                Selected::Row(key) if this.sheet.is_none() => this.talk(key, window, cx),
                _ => {}
            }))
            .on_action(cx.listener(|this, _: &SendSpoken, _, cx| this.finish_talking(true, cx)))
            .on_action(cx.listener(|this, _: &DropSpoken, _, cx| this.drop_words(cx)))
            .on_action(cx.listener(|this, _: &ToggleLook, window, cx| {
                this.look = this.look.other();
                this.retheme(window, cx);
                this.save();
            }))
            .on_action(cx.listener(|this, _: &ToggleSound, _, cx| {
                this.muted = !this.muted;
                this.tell(if this.muted { "The bell is silent." } else { "The bell is on." }.into(), cx);
                this.save();
            }))
            .on_action(cx.listener(|this, _: &ToggleBuddy, _, cx| {
                this.hide_buddy = !this.hide_buddy;
                this.save();
                cx.notify();
            }))
            .on_action(cx.listener(|this, _: &ZoomIn, _, cx| this.zoom(this.cell_width + 0.5, cx)))
            .on_action(cx.listener(|this, _: &ZoomOut, _, cx| this.zoom(this.cell_width - 0.5, cx)))
            .on_action(cx.listener(|this, _: &ZoomReset, _, cx| this.zoom(DEFAULT_CELL, cx)))
            .on_action(cx.listener(|this, _: &Copy, _, cx| {
                if let Some(terminal) = this.selected_terminal() {
                    terminal.update(cx, |terminal, cx| terminal.copy(cx));
                }
            }))
            .on_action(cx.listener(|this, _: &Paste, _, cx| {
                if let Some(terminal) = this.selected_terminal().filter(|_| this.sheet.is_none()) {
                    terminal.update(cx, |terminal, cx| terminal.paste(cx));
                }
            }))
            .on_action(cx.listener(|this, _: &Agree, window, cx| this.agree(window, cx)))
            .on_action(cx.listener(|this, _: &Cancel, window, cx| this.put_away(window, cx)))
            .on_action(cx.listener(|this, _: &Quit, window, cx| this.ask_quit(window, cx)))
            .on_action(cx.listener(|_, _: &Minimize, window, _| window.minimize_window()))
            .child(self.sidebar(window, cx))
            .child(div().flex_1().min_w_0().h_full().bg(theme.stage).child(self.stage(window, cx)))
            .when_some(self.notice.as_ref(), |board, (words, _)| {
                board.child(
                    div().absolute().bottom(px(20.0)).left(px(SIDEBAR)).right_0().flex().justify_center().child(
                        div()
                            .px(px(14.0))
                            .py(px(8.0))
                            .rounded(px(10.0))
                            .bg(theme.ink)
                            .text_color(theme.stage)
                            .text_size(px(13.0))
                            .child(words.clone()),
                    ),
                )
            })
            .when_some(sheet, |board, sheet| {
                board.child(
                    div()
                        .id("scrim")
                        .absolute()
                        .inset_0()
                        .occlude()
                        .bg(theme.scrim)
                        .flex()
                        .flex_col()
                        .items_center()
                        .pt(px(96.0))
                        .on_mouse_down(
                            MouseButton::Left,
                            cx.listener(|this, _, window, cx| this.put_away(window, cx)),
                        )
                        .child(
                            div()
                                .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
                                .child(sheet),
                        ),
                )
            })
    }
}

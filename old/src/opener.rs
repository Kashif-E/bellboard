//! The one sheet for starting, resuming and jumping to sessions.

use crate::claude::{self, History, Past};
use crate::flow::matches;
use crate::icons::{self, icon};
use crate::theme::Theme;
use gpui::prelude::*;
use gpui::*;
use std::ops::Range;
use std::path::PathBuf;

actions!(opener, [Up, Down, Accept, Dismiss, DeleteLetter, DeleteWord, DeleteAll, PasteText]);

#[derive(Clone, Debug, PartialEq)]
pub enum Pick {
    Go(u64),
    Folder(PathBuf),
    Resume(Past),
    Browse,
}

pub enum OpenerEvent {
    Picked(Pick),
    Dismissed,
}

#[derive(Clone)]
pub struct OpenNow {
    pub key: u64,
    pub name: String,
    pub detail: String,
}

struct Section {
    title: &'static str,
    picks: Vec<(Pick, String, String)>,
}

pub struct Opener {
    pub focus: FocusHandle,
    query: String,
    composing: String,
    chosen: usize,
    open_now: Vec<OpenNow>,
    history: History,
    pub theme: Theme,
    scroll: ScrollHandle,
}

impl EventEmitter<OpenerEvent> for Opener {}

/// What the sheet offers for a query. With nothing typed it stays short: the likely folders and
/// the latest conversations. Typing searches everything, open sessions first.
fn offer(query: &str, open_now: &[OpenNow], history: &History) -> Vec<Section> {
    let query = query.trim();
    let searching = !query.is_empty();
    let mut sections = Vec::new();
    if searching {
        let picks: Vec<_> = open_now
            .iter()
            .filter(|open| matches(query, &format!("{} {}", open.name, open.detail)))
            .map(|open| (Pick::Go(open.key), open.name.clone(), open.detail.clone()))
            .collect();
        sections.push(Section { title: "Open now", picks });
    }
    let mut folders = Vec::new();
    if let Some(path) = typed_folder(query) {
        folders.push(folder_pick(path));
    }
    folders.extend(
        history
            .folders
            .iter()
            .filter(|folder| matches(query, &claude::short_path(&folder.path)))
            .take(5)
            .map(|folder| folder_pick(folder.path.clone())),
    );
    folders.dedup_by(|a, b| a.0 == b.0);
    sections.push(Section { title: "Start new in", picks: folders });
    let picks = history
        .conversations
        .iter()
        .filter(|past| matches(query, &format!("{} {}", past.title, claude::short_path(&past.cwd))))
        .take(if searching { 12 } else { 6 })
        .map(|past| {
            (Pick::Resume(past.clone()), past.title.clone(), claude::folder_name(&past.cwd))
        })
        .collect();
    sections.push(Section { title: "Pick up again", picks });
    sections.retain(|section| !section.picks.is_empty());
    sections
}

fn folder_pick(path: PathBuf) -> (Pick, String, String) {
    let (name, short) = (claude::folder_name(&path), claude::short_path(&path));
    (Pick::Folder(path), name, short)
}

fn typed_folder(query: &str) -> Option<PathBuf> {
    let path = match query.strip_prefix('~') {
        Some(rest) => claude::home().join(rest.trim_start_matches('/')),
        None if query.starts_with('/') => PathBuf::from(query),
        None => return None,
    };
    path.is_dir().then_some(path)
}

impl Opener {
    pub fn new(open_now: Vec<OpenNow>, history: History, theme: Theme, cx: &mut Context<Self>) -> Self {
        Self {
            focus: cx.focus_handle(),
            query: String::new(),
            composing: String::new(),
            chosen: 0,
            open_now,
            history,
            theme,
            scroll: ScrollHandle::new(),
        }
    }

    pub fn set_history(&mut self, history: History, cx: &mut Context<Self>) {
        self.history = history;
        cx.notify();
    }

    fn picks(&self) -> Vec<Pick> {
        let mut picks: Vec<Pick> = offer(&self.query, &self.open_now, &self.history)
            .into_iter()
            .flat_map(|section| section.picks.into_iter().map(|(pick, ..)| pick))
            .collect();
        picks.push(Pick::Browse);
        picks
    }

    pub fn edit(&mut self, change: impl FnOnce(&mut String), cx: &mut Context<Self>) {
        change(&mut self.query);
        self.chosen = 0;
        self.scroll.scroll_to_item(0);
        cx.notify();
    }

    fn step(&mut self, by: isize, cx: &mut Context<Self>) {
        let count = self.picks().len() as isize;
        self.chosen = (self.chosen as isize + by).rem_euclid(count) as usize;
        self.scroll.scroll_to_item(self.child_index(self.chosen));
        cx.notify();
    }

    /// Section titles are children of the scrolling list too, so they shift the count.
    fn child_index(&self, chosen: usize) -> usize {
        let mut before = 0;
        for (titles, section) in offer(&self.query, &self.open_now, &self.history).iter().enumerate() {
            before += section.picks.len();
            if chosen < before {
                return chosen + titles + 1;
            }
        }
        usize::MAX
    }

    pub fn accept(&mut self, cx: &mut Context<Self>) {
        if let Some(pick) = self.picks().get(self.chosen) {
            cx.emit(OpenerEvent::Picked(pick.clone()));
        }
    }

    fn row(&self, index: usize, pick: Pick, name: String, detail: String, cx: &mut Context<Self>) -> impl IntoElement + use<> {
        let theme = self.theme;
        let chosen = self.chosen == index;
        let glyph = match pick {
            Pick::Go(_) => icons::WINDOW,
            Pick::Folder(_) | Pick::Browse => icons::FOLDER,
            Pick::Resume(_) => icons::TALK,
        };
        div()
            .id(("pick", index))
            .role(gpui::Role::Button)
            .aria_label(name.clone())
            .flex()
            .items_center()
            .gap(px(10.0))
            .h(px(36.0))
            .px(px(10.0))
            .rounded(px(8.0))
            .when(chosen, |row| row.bg(theme.selected_on_raised()))
            .child(icon(glyph, px(17.0), theme.ink_3))
            .child(div().flex_none().max_w(px(380.0)).truncate().text_color(theme.ink).child(name))
            .child(div().flex_1().min_w_0().truncate().text_size(px(12.5)).text_color(theme.ink_2).child(detail))
            .when(chosen, |row| row.child(div().text_size(px(12.0)).text_color(theme.ink_2).child("↩")))
            .on_mouse_move(cx.listener(move |this, _, _, cx| {
                if this.chosen != index {
                    this.chosen = index;
                    cx.notify();
                }
            }))
            .on_click(cx.listener(move |_, _, _, cx| cx.emit(OpenerEvent::Picked(pick.clone()))))
    }
}

impl Render for Opener {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = self.theme;
        let mut list = div()
            .id("picks")
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .px(px(8.0))
            .pb(px(8.0));
        let mut index = 0;
        for section in offer(&self.query, &self.open_now, &self.history) {
            list = list.child(
                div()
                    .flex_none()
                    .px(px(10.0))
                    .pt(px(12.0))
                    .pb(px(4.0))
                    .text_size(px(12.0))
                    .text_color(theme.ink_2)
                    .child(section.title),
            );
            for (pick, name, detail) in section.picks {
                list = list.child(self.row(index, pick, name, detail, cx));
                index += 1;
            }
        }
        let browse = self.row(index, Pick::Browse, "Choose a folder…".into(), String::new(), cx);

        let entity = cx.entity();
        let focus = self.focus.clone();
        let typed = format!("{}{}", self.query, self.composing);
        let caret = div().w(px(1.5)).h(px(20.0)).flex_none().bg(theme.ink);
        div()
            .key_context("Opener")
            .track_focus(&self.focus)
            .on_action(cx.listener(|this, _: &Up, _, cx| this.step(-1, cx)))
            .on_action(cx.listener(|this, _: &Down, _, cx| this.step(1, cx)))
            .on_action(cx.listener(|this, _: &Accept, _, cx| this.accept(cx)))
            .on_action(cx.listener(|_, _: &Dismiss, _, cx| cx.emit(OpenerEvent::Dismissed)))
            .on_action(cx.listener(|this, _: &DeleteLetter, _, cx| {
                this.edit(|query| _ = query.pop(), cx)
            }))
            .on_action(cx.listener(|this, _: &DeleteWord, _, cx| {
                this.edit(
                    |query| {
                        let kept = query.trim_end().rfind([' ', '/']).map_or(0, |at| at + 1);
                        query.truncate(kept);
                    },
                    cx,
                )
            }))
            .on_action(cx.listener(|this, _: &DeleteAll, _, cx| this.edit(String::clear, cx)))
            .on_action(cx.listener(|this, _: &PasteText, _, cx| {
                if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
                    this.edit(|query| query.push_str(text.lines().next().unwrap_or("")), cx);
                }
            }))
            .occlude()
            .flex()
            .flex_col()
            .w(px(600.0))
            .max_h(window.viewport_size().height - px(160.0))
            .rounded(px(14.0))
            .bg(theme.raised)
            .border_1()
            .border_color(theme.line)
            .shadow(vec![
                BoxShadow::new(px(0.0), px(18.0), theme.shadow).blur_radius(px(48.0)),
            ])
            .text_size(px(14.0))
            .child(
                div()
                    .relative()
                    .flex()
                    .flex_none()
                    .items_center()
                    .gap(px(10.0))
                    .h(px(54.0))
                    .px(px(18.0))
                    .border_b_1()
                    .border_color(theme.line)
                    .text_size(px(17.0))
                    .child(icon(icons::SEARCH, px(18.0), theme.ink_3))
                    .child(if typed.is_empty() {
                        div()
                            .flex()
                            .items_center()
                            .child(caret)
                            .child(div().text_color(theme.ink_3).child("Folder, conversation or open session"))
                    } else {
                        div().flex().items_center().text_color(theme.ink).child(typed).child(caret)
                    })
                    .child(
                        canvas(
                            |_, _, _| {},
                            move |bounds, _, window, cx| {
                                window.handle_input(&focus, ElementInputHandler::new(bounds, entity), cx)
                            },
                        )
                        .absolute()
                        .inset_0(),
                    ),
            )
            .child(list)
            .child(div().flex_none().p(px(8.0)).border_t_1().border_color(theme.line).child(browse))
    }
}

impl EntityInputHandler for Opener {
    fn text_for_range(
        &mut self,
        _: Range<usize>,
        _: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        None
    }

    fn selected_text_range(&mut self, _: bool, _: &mut Window, _: &mut Context<Self>) -> Option<UTF16Selection> {
        let end = self.query.encode_utf16().count();
        Some(UTF16Selection { range: end..end, reversed: false })
    }

    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        let start = self.query.encode_utf16().count();
        (!self.composing.is_empty()).then(|| start..start + self.composing.encode_utf16().count())
    }

    fn unmark_text(&mut self, _: &mut Window, _: &mut Context<Self>) {
        self.composing.clear();
    }

    fn replace_text_in_range(&mut self, _: Option<Range<usize>>, text: &str, _: &mut Window, cx: &mut Context<Self>) {
        self.composing.clear();
        self.edit(|query| query.push_str(text), cx);
    }

    fn replace_and_mark_text_in_range(
        &mut self,
        _: Option<Range<usize>>,
        text: &str,
        _: Option<Range<usize>>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.composing = text.to_string();
        cx.notify();
    }

    fn bounds_for_range(
        &mut self,
        _: Range<usize>,
        bounds: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        Some(bounds)
    }

    fn character_index_for_point(&mut self, _: Point<Pixels>, _: &mut Window, _: &mut Context<Self>) -> Option<usize> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::{OpenNow, Pick, Section, offer};
    use crate::claude::{Folder, History, Past};

    fn history() -> History {
        History {
            folders: (0..9)
                .map(|n| Folder { path: format!("/work/project{n}").into(), last_used: 100 - n })
                .collect(),
            conversations: vec![Past {
                session_id: "s".into(),
                cwd: "/work/project3".into(),
                title: "Fix the login".into(),
                last_used: 5,
            }],
        }
    }

    fn titles(sections: &[Section]) -> Vec<&'static str> {
        sections.iter().map(|section| section.title).collect()
    }

    #[test]
    fn untouched_it_offers_a_short_list() {
        let open = [OpenNow { key: 1, name: "orchard".into(), detail: String::new() }];
        let sections = offer("", &open, &history());
        assert_eq!(titles(&sections), vec!["Start new in", "Pick up again"]);
        assert_eq!(sections[0].picks.len(), 5);
    }

    #[test]
    fn typing_reaches_open_sessions_and_everything_else() {
        let open = [OpenNow { key: 7, name: "project3".into(), detail: "Working".into() }];
        let sections = offer("project3", &open, &history());
        assert_eq!(titles(&sections), vec!["Open now", "Start new in", "Pick up again"]);
        assert_eq!(sections[0].picks[0].0, Pick::Go(7));
    }

    #[test]
    fn a_typed_path_that_exists_is_offered_first() {
        let sections = offer("/usr", &[], &history());
        assert_eq!(sections[0].picks[0].0, Pick::Folder("/usr".into()));
        assert!(offer("/no/such/place", &[], &history()).is_empty());
    }
}

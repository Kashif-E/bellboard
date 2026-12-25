//! Turns what Claude sends, and what it wrote down earlier, into the conversation on the page.
//!
//! Nothing here touches a file, a process or the clock: lines go in, items and facts come out. The
//! same code reads the live stream and the transcript, because both hold the same messages.

use crate::changes::{self, Before, Edited};
use crate::protocol::{FileNote, Item, Job, JobState, PlanState, PlanStep};
use crate::steps::{self, Call, End, Group, Kind};
use crate::words;
use crate::work::{self, Over, Task, Work};
use serde_json::Value;
use std::collections::HashMap;

/// Claude reads these as the answer to its request, and they are how a refusal is known again in a
/// transcript.
pub const NO: &str = "The person said no. Ask what to do instead.";
const NO_BUT: &str = "The person said no and wrote: ";

/// How the last turn ended.
#[derive(Debug, Clone, PartialEq)]
pub enum Ending {
    Fine,
    Stopped,
    Refused,
    CommandFailed,
    Problem(String),
}

/// Written by the person and not yet taken up by Claude. It stays at the end of the conversation
/// until Claude gets to it, which is also where the transcript will have it.
#[derive(Debug, Clone)]
struct Waiting {
    /// Exactly as sent, so Claude's echo can be matched to it.
    sent: String,
    /// The request it answers, when it was written instead of a yes.
    answers: Option<String>,
    /// A process has been given it.
    given: bool,
}

/// What never reached Claude, for the message box: the words, and the files that went with them.
pub type Unsent = (String, Vec<String>);

#[derive(Debug, Clone, Default)]
struct Turn {
    open: bool,
    interrupted: bool,
    refused: bool,
    command_failed: bool,
    problem: Option<String>,
    /// The last thing Claude said in it.
    said: String,
}

/// Where the result of a tool call belongs.
#[derive(Debug, Clone)]
enum Place {
    Step {
        item: usize,
        group: usize,
        call: usize,
    },
    /// `TaskCreate`, with the task's words.
    Task(String),
    /// `ExitPlanMode`, with the plan.
    Plan(String),
    Nowhere,
}

/// Text that is still arriving: which item, and where in it this piece began.
#[derive(Debug, Clone, Copy)]
struct Live {
    item: usize,
    from: usize,
}

#[derive(Debug, Clone, Default)]
pub struct Chat {
    items: Vec<Item>,
    /// What stands behind each `Item::Steps`.
    groups: HashMap<usize, Vec<Group>>,
    places: HashMap<String, Place>,
    waiting: Vec<Waiting>,
    /// Why the last message could not be delivered, until it is tried again.
    stuck: Option<String>,
    changed: Option<usize>,
    live: Option<Live>,
    /// The reply the last `say` belongs to.
    reply: String,
    streaming: String,
    turn: Turn,
    turns: u64,
    doing: String,
    title: Option<String>,
    named: bool,
    plan: Vec<PlanStep>,
    /// Task numbers, side by side with `plan`, when it was made with `TaskCreate`.
    tasks: Vec<String>,
    edited: Vec<Edited>,
    work: Work,
}

impl Chat {
    /// Reads a transcript. `cut` says that its beginning is missing.
    pub fn read(lines: impl Iterator<Item = Value>, cut: bool) -> Self {
        let mut chat = Self::default();
        if cut {
            chat.push(Item::Note { text: "Earlier messages are not shown".into() });
        }
        for line in lines {
            chat.hear(&line);
        }
        chat.settle();
        chat.turn.open = false;
        // What it left running ended with its process.
        chat.end_calls(End::Background);
        chat.work = Work::default();
        chat
    }

    /// Everything the person wrote that Claude has not taken up moves into `self`, which was read afresh.
    pub fn take_waiting(&mut self, old: &mut Chat) {
        self.waiting.append(&mut old.waiting);
        self.touch(0);
    }

    // What the board asks

    pub fn len(&self) -> usize {
        self.items.len() + self.waiting.len() + usize::from(self.stuck.is_some())
    }

    /// The first item that changed since the last time, and everything from there on.
    pub fn take_changed(&mut self) -> Option<(usize, Vec<Item>)> {
        let from = self.changed.take()?.min(self.items.len());
        let waiting = self.waiting.iter().map(|waiting| you(&waiting.sent));
        let stuck = self.stuck.iter().map(|text| Item::Problem { text: text.clone() });
        Some((from, self.items[from..].iter().cloned().chain(waiting).chain(stuck).collect()))
    }

    pub fn has_changed(&self) -> bool {
        self.changed.is_some()
    }

    /// Claude has something to do, or will as soon as it reads what was written.
    pub fn working(&self) -> bool {
        self.turn.open || !self.waiting.is_empty()
    }

    /// How many turns have ended. A change in it is the end of one.
    pub fn turns(&self) -> u64 {
        self.turns
    }

    /// Something it started goes on although the turn is over.
    pub fn runs_something(&self) -> bool {
        self.work.any()
    }

    /// A few words for that, or None while everything it started belongs to the turn.
    pub fn background(&self) -> Option<String> {
        let going = |(task, job): &(&Task, &Job)| job.state == JobState::Running && (task.beside || !self.turn.open);
        let mut going = self.work.shown().filter(going);
        let first = going.next().map(|(task, _)| self.errand(task))?;
        Some(match going.count() {
            0 => first,
            more => format!("{first} and {more} more"),
        })
    }

    fn call_at(&self, id: &str) -> Option<&Call> {
        let Some(Place::Step { item, group, call }) = self.places.get(id) else { return None };
        self.groups.get(item)?.get(*group)?.calls.get(*call)
    }

    /// What it was started for, in Claude's words where there are any.
    fn errand(&self, task: &Task) -> String {
        let words = self.call_at(&task.call).and_then(Call::errand).unwrap_or_else(|| words::capital(&task.about));
        if words.is_empty() { "Work in the background".into() } else { words::cut(&words, 80) }
    }

    /// Agents, workflows and commands in the background, with what has ended since the person last wrote.
    pub fn work(&self) -> Vec<Job> {
        self.work.shown().map(|(task, job)| Job { name: self.errand(task), ..job.clone() }).collect()
    }

    pub fn stamp(&mut self, now: u64) {
        self.work.stamp(now);
    }

    /// Something in the background is over: its step says so too.
    fn over(&mut self, Over { call, state, report }: Over) {
        let end = match state {
            JobState::Failed => End::Failed,
            JobState::Stopped => End::Stopped,
            _ => End::Fine,
        };
        let waited_for = |call: &Call| call.end != End::Background;
        if self.call_at(&call).is_none_or(waited_for) {
            return;
        }
        self.finish(&call, |call| {
            call.end = end;
            // What a workflow gives back is data for Claude.
            if !report.is_empty() && matches!(call.tool.as_str(), "Agent" | "Task") {
                call.lines = tail(&report);
            }
        });
    }

    /// What Claude has not taken up yet.
    pub fn undelivered(&self) -> impl Iterator<Item = &str> {
        self.waiting.iter().map(|waiting| waiting.sent.as_str())
    }

    /// All of that once more, for a new process. It does not know the old one's requests, so an
    /// answer to one of those is now a message like any other.
    pub fn deliver(&mut self) -> Vec<String> {
        self.unstick();
        self.waiting.iter_mut().for_each(|waiting| (waiting.answers, waiting.given) = (None, true));
        self.undelivered().map(String::from).collect()
    }

    /// The process that was given messages is gone, or none will come: they leave the conversation, as
    /// one. `next` says that another process is on its way, which gets what the last one was not given.
    pub fn take_back(&mut self, next: bool) -> Option<Unsent> {
        let (kept, back) = std::mem::take(&mut self.waiting).into_iter().partition(|waiting| next && !waiting.given);
        self.waiting = kept;
        let back: Vec<Waiting> = back;
        if back.is_empty() {
            return None;
        }
        self.touch(self.items.len());
        let (texts, files): (Vec<String>, Vec<Vec<String>>) = back.iter().map(|waiting| parts(&waiting.sent)).unzip();
        let texts: Vec<String> = texts.into_iter().filter(|text| !text.is_empty()).collect();
        Some((texts.join("\n\n"), files.concat()))
    }

    /// What the person said first, for naming a conversation that Claude has not.
    pub fn first_words(&self) -> Option<String> {
        let waiting = self.waiting.iter().map(|waiting| you(&waiting.sent));
        self.items.iter().cloned().chain(waiting).find_map(|item| match item {
            Item::You { text, .. } => text.lines().next().map(|line| words::cut(line, 120)),
            _ => None,
        })
    }

    pub fn doing(&self) -> &str {
        &self.doing
    }

    pub fn title(&self) -> Option<&str> {
        self.title.as_deref()
    }

    pub fn plan(&self) -> &[PlanStep] {
        &self.plan
    }

    pub fn edited(&self) -> &[Edited] {
        &self.edited
    }

    pub fn files(&self) -> Vec<FileNote> {
        let note = |file: &Edited| FileNote {
            path: file.path.clone(),
            name: steps::name(&file.path).into(),
            added: file.added,
            removed: file.removed,
        };
        self.edited.iter().map(note).collect()
    }

    /// Counted against the file itself, which is right even when one line was edited twice.
    pub fn recount(&mut self, path: &str, added: usize, removed: usize) {
        if let Some(file) = self.edited.iter_mut().find(|file| file.path == path) {
            (file.added, file.removed) = (added, removed);
        }
    }

    pub fn ending(&self) -> Ending {
        match &self.turn {
            Turn { problem: Some(text), .. } => Ending::Problem(text.clone()),
            Turn { interrupted: true, .. } => Ending::Stopped,
            Turn { refused: true, .. } => Ending::Refused,
            Turn { command_failed: true, .. } => Ending::CommandFailed,
            _ => Ending::Fine,
        }
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    fn last_reply(&self) -> &str {
        let reply = |item: &Item| matches!(item, Item::Say { text, .. } if !text.trim().is_empty());
        match self.items.iter().rfind(|item| reply(item)) {
            Some(Item::Say { text, .. }) => text,
            _ => "",
        }
    }

    pub fn headline(&self) -> String {
        words::headline(self.last_reply())
    }

    pub fn gist(&self) -> String {
        words::opening(self.last_reply(), 2, 220)
    }

    // What the board tells

    /// The person wrote something. The text to send comes back. `given` says that a process gets it now.
    pub fn say(&mut self, text: &str, files: &[String], given: bool) -> String {
        self.unstick();
        let sent = with_files(text, files);
        self.waiting.push(Waiting { sent: sent.clone(), answers: None, given });
        if !self.turn.open {
            self.doing = "Reading your message".into();
        }
        self.touch(self.items.len());
        sent
    }

    /// The person wrote something instead of agreeing to the tool call `call`. The words for Claude come back.
    pub fn say_instead(&mut self, call: &str, text: &str, files: &[String]) -> String {
        let sent = with_files(text, files);
        self.waiting.push(Waiting { sent: sent.clone(), answers: Some(call.into()), given: true });
        self.doing = "Reading your message".into();
        self.touch(self.items.len());
        sent
    }

    pub fn refusal(words: &str) -> String {
        format!("{NO_BUT}{words}")
    }

    /// The process is gone or the turn is over: nothing is being written or run any more.
    pub fn settle(&mut self) {
        self.quiet_live();
        self.end_calls(End::Running);
    }

    fn end_calls(&mut self, which: End) {
        let open: Vec<usize> = self.groups.keys().copied().collect();
        for item in open {
            let Some(groups) = self.groups.get_mut(&item) else { continue };
            let mut any = false;
            for call in groups.iter_mut().flat_map(|group| &mut group.calls) {
                if call.end == which {
                    call.end = End::Stopped;
                    any = true;
                }
            }
            if any {
                self.retell(item);
            }
        }
    }

    /// The process ended when it should not have, or never came. `unsent` says that a message was taken
    /// back for it: then the reason is only worth reading until that is sent again.
    pub fn fail(&mut self, reason: &str, unsent: bool) {
        self.settle();
        self.let_go();
        self.turn.open = false;
        self.turn.problem = Some(reason.into());
        if unsent {
            self.stuck = Some(reason.into());
            self.touch(self.items.len());
        } else {
            self.push(Item::Problem { text: reason.into() });
        }
    }

    /// Whatever it had started went with the process.
    fn let_go(&mut self) {
        for call in self.work.cut_off() {
            self.over(Over { call, state: JobState::Stopped, report: String::new() });
        }
    }

    fn unstick(&mut self) {
        if self.stuck.take().is_some() {
            self.touch(self.items.len());
        }
    }

    /// The process ended as asked.
    pub fn end(&mut self) {
        self.settle();
        self.let_go();
        self.turn.open = false;
    }

    /// It did not stop when it was asked to, so it was ended.
    pub fn cut_off(&mut self) {
        self.end();
        self.turn.interrupted = true;
        self.note("Stopped");
    }

    pub fn hear(&mut self, line: &Value) {
        // Helpers' own conversations, and what Claude notes for itself.
        let aside = line["isSidechain"] == true || line["isMeta"] == true || line["parent_tool_use_id"].is_string();
        if aside {
            return;
        }
        match line["type"].as_str().unwrap_or_default() {
            "stream_event" => self.piece(&line["event"]),
            "assistant" => self.reply(line),
            "user" => self.user(line),
            "system" => self.system(line),
            "result" => self.result(line),
            "attachment" => self.attachment(&line["attachment"]),
            "custom-title" => {
                if let Some(title) = line["customTitle"].as_str().filter(|title| !title.is_empty()) {
                    self.title = Some(title.into());
                    self.named = true;
                }
            }
            "ai-title" => {
                if let Some(title) = line["aiTitle"].as_str().filter(|title| !title.is_empty() && !self.named) {
                    self.title = Some(title.into());
                }
            }
            _ => {}
        }
    }

    // Items

    fn touch(&mut self, item: usize) {
        self.changed = Some(self.changed.map_or(item, |first| first.min(item)));
    }

    fn push(&mut self, item: Item) {
        self.quiet_live();
        self.touch(self.items.len());
        self.items.push(item);
    }

    pub fn note(&mut self, text: &str) {
        if !matches!(self.items.last(), Some(Item::Note { text: last }) if last == text) {
            self.push(Item::Note { text: text.into() });
        }
    }

    fn quiet_live(&mut self) {
        if let Some(Live { item, .. }) = self.live.take()
            && let Some(Item::Say { live, .. }) = self.items.get_mut(item)
        {
            *live = false;
            self.touch(item);
        }
    }

    // What Claude says

    fn open_turn(&mut self) {
        // A command such as /context is carried out without being echoed.
        if !self.turn.open && self.waiting.first().is_some_and(|waiting| waiting.sent.starts_with('/')) {
            self.take_up(0);
        }
        if !self.turn.open {
            self.turn = Turn { open: true, ..Turn::default() };
        }
    }

    /// Where a piece of `reply` goes: on to what it said just before, or into an item of its own.
    fn begin(&mut self, reply: &str) -> Live {
        let last = self.items.len().saturating_sub(1);
        let live = match self.items.last_mut() {
            Some(Item::Say { text, live }) if self.reply == reply && !reply.is_empty() => {
                text.push_str("\n\n");
                *live = true;
                Live { item: last, from: text.len() }
            }
            _ => {
                self.push(Item::Say { text: String::new(), live: true });
                Live { item: self.items.len() - 1, from: 0 }
            }
        };
        self.reply = reply.into();
        self.live = Some(live);
        live
    }

    fn piece(&mut self, event: &Value) {
        match event["type"].as_str().unwrap_or_default() {
            "message_start" => {
                self.open_turn();
                self.streaming = event["message"]["id"].as_str().unwrap_or_default().into();
            }
            "content_block_start" => {
                let block = &event["content_block"];
                match block["type"].as_str() {
                    Some("thinking") => self.doing = "Thinking".into(),
                    // A long edit takes a while to write, and says nothing until it is whole.
                    Some("tool_use") if block["name"].as_str().and_then(steps::kind) == Some(Kind::Edit) => {
                        self.doing = "Editing a file".into();
                    }
                    _ => {}
                }
            }
            "content_block_delta" => {
                let Some(more) = event["delta"]["text"].as_str() else { return };
                let live = match self.live {
                    Some(live) => live,
                    None if more.trim().is_empty() => return,
                    None => {
                        let reply = self.streaming.clone();
                        self.begin(&reply)
                    }
                };
                if let Some(Item::Say { text, .. }) = self.items.get_mut(live.item) {
                    text.push_str(if text.len() == live.from { more.trim_start() } else { more });
                    self.touch(live.item);
                }
                self.doing = "Writing".into();
            }
            _ => {}
        }
    }

    fn reply(&mut self, line: &Value) {
        let message = &line["message"];
        self.open_turn();
        let id = message["id"].as_str().unwrap_or_default();
        let went_wrong = line["isApiErrorMessage"] == true || line["error"].is_string();
        for block in message["content"].as_array().map(Vec::as_slice).unwrap_or_default() {
            match block["type"].as_str().unwrap_or_default() {
                "text" => {
                    let text = block["text"].as_str().unwrap_or_default().trim();
                    if went_wrong {
                        self.problem(&words::problem(text));
                    } else if !matches!(text, "" | "(no content)" | "No response requested.") {
                        self.said(id, text);
                    }
                }
                "tool_use" | "server_tool_use" => {
                    let id = block["id"].as_str().unwrap_or_default();
                    self.call(id, block["name"].as_str().unwrap_or_default(), &block["input"]);
                }
                "web_search_tool_result" | "web_fetch_tool_result" => {
                    let id = block["tool_use_id"].as_str().unwrap_or_default();
                    self.finish(id, |call| call.end = End::Fine);
                }
                _ => {}
            }
        }
    }

    fn said(&mut self, reply: &str, whole: &str) {
        let live = match self.live.take() {
            Some(live) => live,
            None => self.begin(reply),
        };
        if let Some(Item::Say { text, live: writing }) = self.items.get_mut(live.item) {
            text.truncate(live.from);
            text.push_str(whole);
            *writing = false;
        }
        self.live = None;
        self.touch(live.item);
        self.turn.said = whole.into();
        self.doing = "Thinking".into();
    }

    fn problem(&mut self, text: &str) {
        if self.turn.problem.as_deref() != Some(text) {
            self.push(Item::Problem { text: text.into() });
            self.turn.problem = Some(text.into());
        }
    }

    // What Claude does

    fn call(&mut self, id: &str, tool: &str, input: &Value) {
        self.quiet_live();
        if self.places.contains_key(id) {
            return;
        }
        let call = Call::new(tool, input);
        self.doing = call.doing();
        self.turn.refused = false;
        let Some(kind) = steps::kind(tool) else {
            let place = self.quiet_call(tool, input);
            self.places.insert(id.into(), place);
            return;
        };
        if !matches!(self.items.last(), Some(Item::Steps { .. })) {
            self.push(Item::Steps { steps: Vec::new() });
        }
        let item = self.items.len() - 1;
        let groups = self.groups.entry(item).or_default();
        match groups.last_mut() {
            Some(group) if group.takes(&call) => group.calls.push(call),
            _ => groups.push(Group { id: id.into(), kind, calls: vec![call] }),
        }
        let group = groups.len() - 1;
        let call = groups[group].calls.len() - 1;
        self.places.insert(id.into(), Place::Step { item, group, call });
        self.retell(item);
    }

    /// Tools that keep the plan have no step of their own.
    fn quiet_call(&mut self, tool: &str, input: &Value) -> Place {
        let state = |status: &Value| match status.as_str() {
            Some("completed") => PlanState::Done,
            Some("in_progress") => PlanState::Now,
            _ => PlanState::Todo,
        };
        match tool {
            "TodoWrite" => {
                let todos = input["todos"].as_array().map(Vec::as_slice).unwrap_or_default();
                let step = |todo: &Value| PlanStep {
                    text: todo["content"].as_str().unwrap_or_default().into(),
                    state: state(&todo["status"]),
                };
                self.plan = todos.iter().map(step).collect();
                self.tasks.clear();
                let now = todos.iter().find(|todo| todo["status"] == "in_progress");
                if let Some(form) = now.and_then(|todo| todo["activeForm"].as_str()) {
                    self.doing = words::cut(form, 80);
                }
                Place::Nowhere
            }
            "TaskCreate" => Place::Task(input["subject"].as_str().unwrap_or_default().into()),
            "TaskUpdate" => {
                let id = match &input["taskId"] {
                    Value::Number(id) => id.to_string(),
                    id => id.as_str().unwrap_or_default().into(),
                };
                if let Some(at) = self.tasks.iter().position(|task| *task == id) {
                    if input["status"] == "deleted" {
                        self.tasks.remove(at);
                        self.plan.remove(at);
                        return Place::Nowhere;
                    }
                    if input["status"].is_string() {
                        self.plan[at].state = state(&input["status"]);
                    }
                    if let Some(text) = input["subject"].as_str() {
                        self.plan[at].text = text.into();
                    }
                    if let Some(form) = input["activeForm"].as_str() {
                        self.doing = words::cut(form, 80);
                    }
                }
                Place::Nowhere
            }
            "ExitPlanMode" => Place::Plan(input["plan"].as_str().unwrap_or_default().into()),
            _ => Place::Nowhere,
        }
    }

    fn retell(&mut self, item: usize) {
        if let (Some(groups), Some(Item::Steps { steps })) = (self.groups.get(&item), self.items.get_mut(item)) {
            *steps = groups.iter().map(Group::step).collect();
            self.touch(item);
        }
    }

    fn finish(&mut self, id: &str, change: impl FnOnce(&mut Call)) {
        if let Some(Place::Step { item, group, call }) = self.places.get(id).cloned()
            && let Some(call) = self.groups.get_mut(&item).and_then(|groups| groups.get_mut(group)?.calls.get_mut(call))
        {
            change(call);
            self.retell(item);
        }
    }

    fn tool_result(&mut self, block: &Value, line: &Value) {
        let id = block["tool_use_id"].as_str().unwrap_or_default().to_string();
        let more = if line["tool_use_result"].is_null() { &line["toolUseResult"] } else { &line["tool_use_result"] };
        let metas = line["tool_result_meta"].as_array().map(Vec::as_slice).unwrap_or_default();
        let meta = metas.iter().find(|meta| meta["id"] == id.as_str()).unwrap_or(&Value::Null);
        let text = text_of(&block["content"]);
        let failed = block["is_error"] == true;
        let end = match () {
            _ if !failed && in_background(more) => End::Background,
            _ if !failed => End::Fine,
            _ if meta["call_ended"].is_string() || text.starts_with("The user doesn't want to") => End::Stopped,
            _ if text == NO || text.starts_with(NO_BUT) => End::Refused,
            _ if meta["permission_decision"]["decision"] == "reject" => End::Refused,
            _ if text.starts_with("Permission to use ") => End::Refused,
            _ => End::Failed,
        };
        if end != End::Background {
            let state = match end {
                End::Fine => JobState::Done,
                End::Failed => JobState::Failed,
                _ => JobState::Stopped,
            };
            self.work.returned(&id, state);
        } else {
            self.work.beside(&id);
        }
        match self.places.get(&id).cloned() {
            Some(Place::Step { item, group, call: at }) => {
                let call = self.groups.get(&item).and_then(|groups| groups.get(group)?.calls.get(at)).cloned();
                if let Some(mut call) = call {
                    self.close_call(&mut call, end, &text, more);
                    self.finish(&id, |place| *place = call);
                }
            }
            Some(Place::Task(subject)) if end == End::Fine => {
                let number = match &more["task"]["id"] {
                    Value::String(id) => id.clone(),
                    Value::Number(id) => id.to_string(),
                    // "Task #3 created successfully: …"
                    _ => text.split('#').nth(1).unwrap_or("").chars().take_while(char::is_ascii_digit).collect(),
                };
                if self.tasks.is_empty() {
                    self.plan.clear();
                }
                self.tasks.push(number);
                self.plan.push(PlanStep { text: subject, state: PlanState::Todo });
            }
            Some(Place::Plan(plan)) => {
                if !plan.is_empty() {
                    self.push(Item::Say { text: plan, live: false });
                    self.reply.clear();
                }
                if end == End::Fine {
                    self.note("You agreed to the plan");
                } else if text == NO {
                    self.note("You said no to the plan");
                }
            }
            _ => {}
        }
        self.turn.refused = text == NO || (self.turn.refused && end != End::Fine);
        // Others may still be running beside it.
        let mut calls = self.groups.values().flatten().flat_map(|group| &group.calls);
        self.doing = calls.find(|call| call.end == End::Running).map_or("Thinking".into(), Call::doing);
        // What was written instead of a yes.
        let words = text.strip_prefix(NO_BUT).or(more["response"].as_str()).filter(|words| !words.is_empty());
        if let Some(at) = self.waiting.iter().position(|waiting| waiting.answers.as_ref() == Some(&id)) {
            self.take_up(at);
        } else if let Some(words) = words {
            self.push(you(words));
        }
    }

    fn close_call(&mut self, call: &mut Call, end: End, text: &str, more: &Value) {
        call.end = end;
        // What comes back then is written for Claude.
        if matches!(end, End::Refused | End::Stopped) {
            return;
        }
        match steps::kind(&call.tool) {
            Some(Kind::Run) => {
                self.turn.command_failed = end == End::Failed;
                call.lines = tail(text);
            }
            // Its report without what Claude Code writes around it for Claude. One that goes on has none yet.
            Some(Kind::Helper) if end == End::Fine => {
                let report = text_of(&more["content"]);
                call.lines = tail(if report.is_empty() { text } else { &report });
            }
            Some(Kind::Read) if end == End::Fine => {
                call.found =
                    more["numFiles"].as_u64().filter(|n| *n > 0).or(more["numMatches"].as_u64()).map(|n| n as usize);
            }
            Some(Kind::Edit) if end == End::Fine => self.edit(call, more),
            Some(Kind::Asked) if end == End::Fine => {
                let answer = |asked: &str| more["answers"][asked].as_str().unwrap_or_default().to_string();
                call.lines = call.subject.lines().map(answer).filter(|answer| !answer.is_empty()).collect();
            }
            _ => {}
        }
    }

    fn edit(&mut self, call: &mut Call, more: &Value) {
        let path = more["filePath"].as_str().or(more["notebook_path"].as_str()).unwrap_or(&call.subject).to_string();
        let original = more["originalFile"].as_str().or(more["original_file"].as_str());
        call.created = more["type"] == "create";
        let hunks = match more["content"].as_str().filter(|_| call.created) {
            Some(content) => vec![changes::whole(content)],
            None => changes::hunks(&more["structuredPatch"]),
        };
        for hunk in &hunks {
            let (added, removed) = changes::count(hunk);
            call.added += added;
            call.removed += removed;
        }
        let why = words::opening(&self.turn.said, 3, 300);
        let file = match self.edited.iter_mut().position(|file| file.path == path) {
            Some(at) => &mut self.edited[at],
            None => {
                let before = match original {
                    Some(text) => Before::Was(text.into()),
                    None if call.created => Before::Nothing,
                    None => Before::Unknown,
                };
                self.edited.push(Edited { path, before, hunks: Vec::new(), added: 0, removed: 0, why: String::new() });
                let last = self.edited.len() - 1;
                &mut self.edited[last]
            }
        };
        file.hunks.extend(hunks);
        file.added += call.added;
        file.removed += call.removed;
        if !why.is_empty() {
            file.why = why;
        }
    }

    // What the person says, and what the machine says in the person's name

    fn user(&mut self, line: &Value) {
        if line["isCompactSummary"] == true || line["isVisibleInTranscriptOnly"] == true {
            return;
        }
        let content = &line["message"]["content"];
        let blocks = content.as_array().map(Vec::as_slice).unwrap_or_default();
        for block in blocks.iter().filter(|block| block["type"] == "tool_result") {
            self.tool_result(block, line);
        }
        let mut text = text_of(content);
        if text.trim().is_empty() && blocks.iter().any(|block| block["type"] == "image") {
            text = "[Image]".into();
        }
        // Messages from other sessions and from tasks that ended say where they came from.
        let machine = line["origin"]["kind"].as_str().is_some_and(|kind| kind != "human");
        if machine && let Some(over) = work::notice(&text) {
            self.over(over);
        }
        // What was written here is the person's, whatever it looks like.
        if line["isReplay"] == true && self.echoed(&text) {
            return;
        }
        match spoken(&text) {
            Spoken::Stopped => {
                self.settle();
                self.turn.interrupted = true;
                self.note("Stopped");
            }
            Spoken::Words(words) if !machine => self.heard(words, line["isReplay"] == true),
            _ => {}
        }
    }

    /// Takes up the message this is, or the several that came back as one.
    fn echoed(&mut self, text: &str) -> bool {
        let from = |at: usize| {
            let mut rest = text.trim();
            for (n, waiting) in self.waiting[at..].iter().enumerate() {
                rest = rest.strip_prefix(waiting.sent.trim())?;
                if rest.is_empty() {
                    return Some((at, n + 1));
                }
                rest = rest.strip_prefix('\n')?.trim_start();
            }
            None
        };
        let Some((at, count)) = (0..self.waiting.len()).find_map(from) else { return false };
        (0..count).for_each(|_| self.take_up(at));
        true
    }

    fn heard(&mut self, words: String, echo: bool) {
        let equal = self.waiting.iter().position(|waiting| waiting.sent.trim() == words);
        if let Some(at) = equal {
            return self.take_up(at);
        }
        // Several messages written while it worked can come back as one.
        let within = |waiting: &Waiting| !waiting.sent.trim().is_empty() && words.contains(waiting.sent.trim());
        let mut any = false;
        while let Some(at) = self.waiting.iter().position(within) {
            self.take_up(at);
            any = true;
        }
        let shown = echo && matches!(self.items.last(), Some(last) if *last == you(&words));
        if !any && !shown {
            self.push(you(&words));
            self.work.tidy();
            self.turn = Turn { open: true, ..Turn::default() };
        }
    }

    /// Claude has read it: it takes its place in the conversation.
    fn take_up(&mut self, at: usize) {
        let taken = self.waiting.remove(at);
        self.push(you(&taken.sent));
        if taken.answers.is_none() {
            self.work.tidy();
            self.turn = Turn { open: true, ..Turn::default() };
            self.doing = "Reading your message".into();
        }
    }

    fn attachment(&mut self, attachment: &Value) {
        // Written while Claude worked, in a transcript. The live stream echoes those as messages.
        let plain = attachment["commandMode"].as_str().is_none_or(|mode| mode == "prompt");
        let human = attachment["origin"]["kind"].as_str().is_none_or(|kind| kind == "human");
        let queued = attachment["type"] == "queued_command" && attachment["isMeta"] != true;
        if queued
            && !(plain && human)
            && let Some(over) = work::notice(&text_of(&attachment["prompt"]))
        {
            self.over(over);
        }
        if queued
            && plain
            && human
            && let Spoken::Words(words) = spoken(&text_of(&attachment["prompt"]))
        {
            self.heard(words, true);
        }
    }

    // The rest

    fn system(&mut self, line: &Value) {
        match line["subtype"].as_str().unwrap_or_default() {
            "compact_boundary" => self.note("Earlier messages were summed up"),
            "status" if line["status"] == "compacting" => self.doing = "Summing up earlier messages".into(),
            "task_started" => {
                let call = line["tool_use_id"].as_str().unwrap_or_default();
                self.work.start(line, self.places.contains_key(call));
            }
            "task_progress" => self.work.go_on(line),
            change @ ("task_updated" | "task_notification") => {
                let over = if change == "task_updated" { self.work.change(line) } else { self.work.end(line) };
                if let Some(over) = over {
                    self.over(over);
                }
            }
            _ => {}
        }
    }

    fn result(&mut self, line: &Value) {
        self.open_turn();
        self.settle();
        let reason = line["terminal_reason"].as_str().unwrap_or_default();
        if self.turn.interrupted || reason.starts_with("aborted") {
            self.turn.interrupted = true;
            self.note("Stopped");
        } else if line["is_error"] == true && self.turn.problem.is_none() {
            let told = line["result"].as_str().or(line["errors"][0].as_str()).unwrap_or_default();
            let text = match line["subtype"].as_str() {
                Some("error_max_turns") => "Claude stopped after too many steps. Write to go on.".into(),
                _ => words::problem(told),
            };
            self.problem(&text);
        }
        // Claude has had the answers to its questions, whether or not it said so.
        while let Some(at) = self.waiting.iter().position(|waiting| waiting.answers.is_some()) {
            self.take_up(at);
        }
        self.turn.open = false;
        self.turns += 1;
    }
}

fn in_background(more: &Value) -> bool {
    more["backgroundTaskId"].is_string() || more["isAsync"] == true || more["status"] == "async_launched"
        // What it watches for goes on being watched.
        || more["persistent"].is_boolean()
}

/// The last lines a command wrote, without what Claude Code adds for Claude.
fn tail(text: &str) -> Vec<String> {
    const SHOWN: usize = 12;
    let text = text.split("<system-reminder>").next().unwrap_or(text).trim_end();
    let mut lines = words::output(text);
    if lines.first().is_some_and(|line| line.starts_with("Exit code ")) {
        lines.remove(0);
    }
    if lines.len() == 1 && lines[0].starts_with("(Bash completed with no output") {
        lines.clear();
    }
    let first = lines.iter().position(|line| !line.is_empty()).unwrap_or(lines.len());
    lines.drain(..first.max(lines.len().saturating_sub(SHOWN)));
    lines
}

fn text_of(content: &Value) -> String {
    match content {
        Value::String(text) => text.clone(),
        Value::Array(blocks) => {
            let texts =
                blocks.iter().filter(|block| block["type"] == "text").filter_map(|block| block["text"].as_str());
            texts.collect::<Vec<_>>().join("\n")
        }
        _ => String::new(),
    }
}

#[derive(Debug, PartialEq)]
enum Spoken {
    Words(String),
    Stopped,
    Nothing,
}

/// Tells what the person wrote from what Claude Code writes in the person's name.
fn spoken(text: &str) -> Spoken {
    let mut rest = text.trim();
    // Notes for Claude stand before or after the words.
    const ASIDE: [&str; 5] =
        ["system-reminder", "ide_opened_file", "ide_selection", "ide_diagnostics", "user-prompt-submit-hook"];
    while let Some(shorter) = ASIDE.iter().find_map(|tag| without(rest, tag)) {
        rest = shorter;
    }
    if rest.starts_with("[Request interrupted") {
        return Spoken::Stopped;
    }
    if rest.starts_with("<command-name>") || rest.starts_with("<command-message>") {
        let name = inside(rest, "command-name").unwrap_or_default();
        let name = if name.is_empty() || name.starts_with('/') { name } else { format!("/{name}") };
        let args = inside(rest, "command-args").unwrap_or_default();
        return match format!("{name} {args}").trim() {
            "" => Spoken::Nothing,
            words => Spoken::Words(words.into()),
        };
    }
    if let Some(command) = inside(rest, "bash-input").filter(|_| rest.starts_with("<bash-input>")) {
        return Spoken::Words(format!("! {command}"));
    }
    const MACHINE: [&str; 9] = [
        "<local-command-",
        "<bash-stdout>",
        "<bash-stderr>",
        "<task-notification",
        "<teammate-message",
        "<cross-session-message",
        "<channel ",
        "Caveat: The messages below were generated by the user while running local commands",
        "This session is being continued from a previous conversation",
    ];
    if rest.is_empty() || MACHINE.iter().any(|start| rest.starts_with(start)) {
        return Spoken::Nothing;
    }
    Spoken::Words(rest.into())
}

/// `text` without a leading or a trailing `<tag>…</tag>`.
fn without<'a>(text: &'a str, tag: &str) -> Option<&'a str> {
    let (open, close) = (format!("<{tag}>"), format!("</{tag}>"));
    if text.starts_with(&open) {
        return Some(text.find(&close).map_or("", |at| text[at + close.len()..].trim_start()));
    }
    let start = text.ends_with(&close).then(|| text.rfind(&open)).flatten()?;
    Some(text[..start].trim_end())
}

fn inside(text: &str, tag: &str) -> Option<String> {
    let (_, rest) = text.split_once(&format!("<{tag}>"))?;
    rest.split_once(&format!("</{tag}>")).map(|(inside, _)| inside.trim().to_string())
}

/// Whether a transcript can be read from this line on: something the person said, not in the middle of things.
pub fn begins(line: &Value) -> bool {
    let aside = line["isSidechain"] == true || line["isMeta"] == true || line["isCompactSummary"] == true;
    line["type"] == "user" && !aside && matches!(spoken(&text_of(&line["message"]["content"])), Spoken::Words(_))
}

/// Files go along as mentions, which Claude Code opens for Claude, pictures included.
fn with_files(text: &str, files: &[String]) -> String {
    let mentions: Vec<String> = files.iter().map(|path| format!("@\"{path}\"")).collect();
    [text.trim(), &mentions.join("\n")].into_iter().filter(|part| !part.is_empty()).collect::<Vec<_>>().join("\n\n")
}

fn you(sent: &str) -> Item {
    let (text, files) = parts(sent);
    Item::You { text, files }
}

/// The other way round.
fn parts(sent: &str) -> (String, Vec<String>) {
    let mut text = sent.trim();
    let mut files = Vec::new();
    loop {
        let (before, last) = text.rsplit_once('\n').unwrap_or(("", text));
        let Some(path) = last.strip_prefix("@\"/").and_then(|path| path.strip_suffix('"')) else { break };
        files.insert(0, format!("/{path}"));
        text = before.trim_end();
    }
    (text.into(), files)
}

#[cfg(test)]
#[path = "chat_tests.rs"]
mod tests;

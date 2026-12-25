//! Everything the window and the engine say to each other: one JSON object at a time.
//!
//! `app/Sources/Board/Protocol.swift` mirrors this file, and both are tested against the samples in
//! `contract/`. Change all three together.

use serde::{Deserialize, Serialize};
use serde_json::Value;

/// A session is named by Claude's own session id everywhere, so there is nothing to translate.
pub type Id = String;

// ── From the window ──────────────────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "do", rename_all = "snake_case")]
pub enum Command {
    /// A new session, or an earlier one when `resume` is true. The window makes up the id of a new one.
    /// `copy` gives it a git worktree of its own. `say` is its first message, and
    /// `mode` what it may do from the start. None leaves that to Claude Code's settings, or to how it was.
    Open { id: Id, folder: String, resume: bool, copy: bool, say: Option<String>, mode: Option<Mode> },
    /// Someone began to write: start a sleeping session now, so the answer comes sooner.
    Warm { id: Id },
    Say { id: Id, text: String, files: Vec<String> },
    Answer { id: Id, ask: String, reply: Reply },
    Stop { id: Id },
    /// End one thing that Claude started, named by `Job.id`, and leave the rest to go on.
    StopJob { id: Id, job: String },
    /// What it may do without asking, from now on. Also while it works.
    Mode { id: Id, mode: Mode },
    /// Everything up to the last item has been looked at.
    Seen { id: Id },
    /// Off the board. The conversation is kept.
    Close { id: Id },
    /// Sidebar order.
    Order { ids: Vec<Id> },
    /// Ask for `folders`.
    Folders,
    /// Ask for `changes`.
    Changes { id: Id },
    /// Swap between the conversation and Claude's own screen.
    Terminal { id: Id, on: bool, dark: bool, columns: u16, lines: u16 },
    Resize { id: Id, columns: u16, lines: u16 },
    /// Typed text, or a paste.
    Type { id: Id, text: String, paste: bool },
    /// A key that is not text. `key` is one of: enter tab escape backspace delete up down left right
    /// home end pageup pagedown, or a single character held with control or option.
    Key { id: Id, key: String, shift: bool, control: bool, option: bool, command: bool },
    Mouse { id: Id, act: MouseAct, column: u16, line: u16, clicks: u8, shift: bool, option: bool, control: bool },
    /// Lines to move, up is positive.
    Scroll { id: Id, lines: i32, column: u16, line: u16 },
    /// Ask for `copied`, with what is selected on Claude's own screen.
    Copy { id: Id },
    /// Light or dark, for Claude's own screens.
    Dark { on: bool },
    /// Anything the window wants back in the next `hello`: pane layout, text size and so on.
    Remember { ui: Value },
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MouseAct {
    Press,
    Drag,
    Release,
    Move,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Reply {
    Allow,
    /// Allow, and do not ask again for what `Ask.always` says.
    Always,
    /// `words` is what to do instead, when something was written.
    Deny { words: Option<String> },
    /// One list of chosen labels for each question, in order. Written answers are labels too.
    Choose { answers: Vec<Vec<String>> },
    /// Something else was written instead of answering the questions.
    Said { words: String },
}

// ── From the engine ──────────────────────────────────────────────────────────────────────────────

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "is", rename_all = "snake_case")]
pub enum Event {
    /// The first event, once. `closed` were taken off the board earlier and can be opened again, the last one first.
    Hello { sessions: Vec<Session>, closed: Vec<Session>, ui: Value },
    /// A session is new or has changed.
    Session { session: Session },
    Closed { id: Id },
    /// Written, but it never reached Claude and is not in the conversation any more. It belongs back in the
    /// message box: only the person sends it again.
    Back { id: Id, text: String, files: Vec<String> },
    /// Another copy of the app has this board. The only event then, and nothing is saved or started.
    Busy,
    /// The conversation from item `from` on. What came after it before is replaced.
    Items { id: Id, from: usize, items: Vec<Item> },
    /// What was known comes at once, and again when it has been looked up: then it is `fresh`.
    Folders { folders: Vec<Folder>, fresh: bool },
    Changes { id: Id, files: Vec<Change> },
    Screen { id: Id, screen: Screen },
    Copied { text: String },
    /// Something the person should know went wrong. In plain words, with what to do about it.
    Trouble { id: Option<Id>, words: String },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub id: Id,
    /// The folder's own name; with a number after it when several sessions share the folder.
    pub name: String,
    /// The whole path.
    pub folder: String,
    pub branch: Option<String>,
    /// It works in a copy of its own.
    pub copy: bool,
    /// What Claude calls the conversation.
    pub title: Option<String>,
    pub buddy: Buddy,
    pub state: State,
    /// A few words: what it is doing, or how it ended. "Running every test", "Found why the list is slow".
    pub line: String,
    /// One or two sentences for catching up: the start of the last thing Claude said.
    pub gist: String,
    /// When `state` began, and when anything last happened. Milliseconds since 1970.
    pub since: u64,
    pub touched: u64,
    /// Finished, or stopped by itself, and not looked at since.
    pub unread: bool,
    /// How many items had been looked at. The first one after it is new.
    pub seen: usize,
    /// A few words for work it started that goes on after its turn. Ending its process ends that too.
    pub background: Option<String>,
    /// Agents, workflows and commands in the background, the oldest first. What has ended stays until the
    /// person writes again.
    pub work: Vec<Job>,
    pub ask: Option<Ask>,
    pub plan: Vec<PlanStep>,
    pub files: Vec<FileNote>,
    /// Showing Claude's own screen.
    pub terminal: bool,
    /// None until Claude has said it: its settings decide, and nobody chose anything else.
    pub mode: Option<Mode>,
}

/// What Claude may do without asking.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    /// Claude Code's own default.
    Ask,
    /// Changes files without asking.
    Edits,
    /// Looks and plans, and changes nothing.
    Plan,
    /// A second check by Claude decides instead of the person.
    Auto,
    /// Whatever would need asking is refused. The window shows it, and does not offer it.
    Never,
    /// Nothing is asked or checked. The window shows it, and does not offer it.
    Unchecked,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    /// No process. Writing to it wakes it.
    Asleep,
    Starting,
    Working,
    /// Waiting for `ask`.
    Asking,
    /// Claude finished its turn.
    Ready,
    /// The person stopped it, or said no.
    Stopped,
    /// The turn ended with an error, or its last command failed. `line` says which.
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Buddy {
    Cat,
    Rabbit,
    Bear,
    Frog,
    Robot,
    Ghost,
    Dog,
    Fox,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Ask {
    Permission {
        id: String,
        /// "Run this command?", "Change Merge.kt?"
        title: String,
        /// Claude's own words for it, if it gave any.
        why: Option<String>,
        /// The exact command, address or path. Never shortened.
        detail: String,
        /// For an edit: what would change.
        lines: Vec<Line>,
        /// The whole phrase for saying yes to more than this once: what it covers, with code in backticks,
        /// and for how long. None when it cannot be offered.
        always: Option<String>,
    },
    /// A plan to agree to before Claude starts. Allow or deny.
    Plan { id: String, text: String },
    Questions { id: String, questions: Vec<Question> },
    /// Claude has never worked in this folder. Allow or deny; nothing runs before that.
    Trust { id: String, folder: String },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Question {
    pub title: String,
    pub options: Vec<Choice>,
    pub several: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Choice {
    pub label: String,
    pub note: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlanStep {
    pub text: String,
    pub state: PlanState,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlanState {
    Todo,
    Now,
    Done,
}

/// Something Claude started that goes on beside its own turn.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Job {
    /// The same for as long as it is shown. Within a workflow only its agents are told apart by it.
    pub id: String,
    pub kind: JobKind,
    /// What it is for: "Count the words in the notes"
    pub name: String,
    pub state: JobState,
    /// What it does now, or how it ended: "Reading notes.md". Empty when there is nothing to add.
    pub line: String,
    /// Milliseconds since 1970. 0 for what has not begun.
    pub since: u64,
    pub until: Option<u64>,
    /// The parts of a workflow, in order. Those still to come have no jobs yet.
    pub phases: Vec<Phase>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum JobKind {
    /// Another Claude working for this one.
    Agent,
    /// Several of them, following a script.
    Workflow,
    Command,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum JobState {
    /// Only within a workflow: it begins when there is room.
    Waiting,
    Running,
    Done,
    Failed,
    Stopped,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Phase {
    /// Empty when the workflow gave it none.
    pub title: String,
    pub jobs: Vec<Job>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FileNote {
    pub path: String,
    pub name: String,
    pub added: usize,
    pub removed: usize,
}

/// One piece of a conversation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Item {
    You { text: String, files: Vec<String> },
    /// Markdown. `live` while it is still being written.
    Say { text: String, live: bool },
    Steps { steps: Vec<Step> },
    /// A quiet line across the page: "Stopped", "Earlier messages were summed up".
    Note { text: String },
    /// Something went wrong, in plain words.
    Problem { text: String },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Step {
    /// The same for as long as the step exists, so an opened one stays open.
    pub id: String,
    pub icon: StepIcon,
    /// "Edited 2 files", "Run every test"
    pub label: String,
    /// "+20 −3", "3 results"; empty when there is nothing to add.
    pub note: String,
    pub running: bool,
    pub failed: bool,
    /// What opens underneath: file names, or the command and the end of its output.
    pub lines: Vec<String>,
    /// Edited files, so the step can open the changes.
    pub paths: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StepIcon {
    Read,
    Edit,
    Run,
    Web,
    /// Another Claude working for this one.
    Helper,
    Tool,
    /// Stopped, or not allowed.
    Halted,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Folder {
    pub path: String,
    pub name: String,
    /// Milliseconds since 1970.
    pub used: u64,
    /// A session on the board works here now, so a new one is offered a copy.
    pub open: bool,
    /// It is a git repository with at least one commit, so a copy can be made.
    pub git: bool,
    pub earlier: Vec<Earlier>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Earlier {
    pub id: Id,
    pub title: String,
    /// The first thing the person wrote in it. Empty when it is the title, or not known.
    pub said: String,
    pub used: u64,
    /// It is running in another app, such as Terminal, and must not be opened twice.
    pub elsewhere: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Change {
    pub path: String,
    pub name: String,
    pub added: usize,
    pub removed: usize,
    /// What Claude said just before the change. Empty when it said nothing.
    pub why: String,
    pub lines: Vec<Line>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Line {
    pub mark: Mark,
    /// The line's number in the new file, or in the old one for a removed line. 0 for a gap.
    pub number: usize,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mark {
    Same,
    Added,
    Removed,
    /// Lines were left out here.
    Gap,
}

/// Claude's own screen, whole. Only sent while someone is looking, at most 60 times a second.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Screen {
    pub columns: u16,
    pub lines: u16,
    pub rows: Vec<Vec<Run>>,
    pub cursor: Option<Cursor>,
    /// Scrolled back this many lines.
    pub back: usize,
}

/// Neighbouring cells that look the same.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Run {
    /// First column.
    pub at: u16,
    /// Columns covered: two for each wide character.
    pub cells: u16,
    pub text: String,
    /// 0xRRGGBB. None is the theme's own.
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub ink: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none", default)]
    pub paper: Option<u32>,
    /// Bits: 1 bold, 2 italic, 4 underline, 8 strike, 16 dim, 32 selected.
    #[serde(skip_serializing_if = "is_zero", default)]
    pub style: u8,
}

fn is_zero(n: &u8) -> bool {
    *n == 0
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Cursor {
    pub column: u16,
    pub line: u16,
    pub shape: CursorShape,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CursorShape {
    Block,
    Beam,
    Underline,
}

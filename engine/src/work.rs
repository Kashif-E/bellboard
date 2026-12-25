//! What Claude started beside its own turn: agents, workflows, and commands that go on in the background.
//!
//! Like the conversation, this only takes lines in and gives facts out. `stamp` tells it the time.

use crate::protocol::{Job, JobKind, JobState, Phase};
use crate::steps::Call;
use crate::words;
use serde_json::{Value, json};

#[derive(Debug, Clone)]
pub struct Task {
    /// The tool call it came from.
    pub call: String,
    /// What Claude Code calls it.
    pub about: String,
    /// Claude does not wait for it.
    pub beside: bool,
    /// The agent that started it.
    parent: Option<String>,
    /// Housekeeping that Claude Code asks not to show.
    quiet: bool,
    job: Job,
}

impl Task {
    fn runs(&self) -> bool {
        self.job.state == JobState::Running
    }
}

#[derive(Debug, Clone, Default)]
pub struct Work {
    tasks: Vec<Task>,
}

/// How something ended, for the step it came from.
#[derive(Debug, PartialEq)]
pub struct Over {
    pub call: String,
    pub state: JobState,
    /// What an agent reported.
    pub report: String,
}

impl Work {
    /// `known` says that the conversation has the call it came from.
    pub fn start(&mut self, line: &Value, known: bool) {
        let text = |key: &str| line[key].as_str().unwrap_or_default().to_string();
        let (id, about) = (text("task_id"), text("description"));
        let kind = match line["task_type"].as_str().unwrap_or_default() {
            kind if kind.contains("workflow") => JobKind::Workflow,
            kind if kind.contains("agent") || kind.contains("teammate") => JobKind::Agent,
            _ => JobKind::Command,
        };
        self.tasks.retain(|other| other.job.id != id);
        self.tasks.push(Task {
            call: text("tool_use_id"),
            beside: !known || line["is_backgrounded"] == true,
            parent: line["parent_task_id"].as_str().map(String::from),
            quiet: line["ambient"] == true || line["skip_transcript"] == true,
            job: Job {
                id,
                kind,
                name: words::cut(&words::capital(&about), 80),
                state: JobState::Running,
                line: String::new(),
                since: 0,
                until: None,
                phases: Vec::new(),
            },
            about,
        });
    }

    fn task(&mut self, line: &Value) -> Option<&mut Task> {
        let id = line["task_id"].as_str()?;
        self.tasks.iter_mut().find(|task| task.job.id == id)
    }

    pub fn go_on(&mut self, line: &Value) {
        let Some(task) = self.task(line).filter(|task| task.runs()) else { return };
        if task.job.kind == JobKind::Workflow {
            // Some lines only say that it is still alive.
            if let Some(progress) = line["workflow_progress"].as_array() {
                task.job.phases = phases(progress);
            }
            task.job.line = standing(&task.job.phases);
        } else if let Some(doing) = line["description"].as_str() {
            // "Running Look for the word", around Claude's own words for the command.
            let own = doing.strip_prefix("Running ").filter(|_| line["last_tool_name"] == "Bash");
            task.job.line = words::cut(&own.map_or_else(|| words::capital(doing), words::doing), 80);
        }
    }

    /// Someone, or Claude Code, let it go on by itself. Or it is over: for one that waited for its own agents
    /// this can be all that says so.
    pub fn change(&mut self, line: &Value) -> Option<Over> {
        let patch = &line["patch"];
        let task = self.task(line)?;
        task.beside |= patch["is_backgrounded"] == true;
        if patch["status"] != "killed" || !task.runs() {
            return None;
        }
        close(&mut task.job, JobState::Stopped);
        task.job.line.clear();
        Some(Over { call: task.call.clone(), state: JobState::Stopped, report: String::new() })
    }

    pub fn end(&mut self, line: &Value) -> Option<Over> {
        let task = self.task(line)?;
        if line["waiting_on_agents"] == true {
            task.job.line = "Waiting for its agents".into();
            return None;
        }
        let state = ended(line["status"].as_str().unwrap_or_default());
        let summary = line["summary"].as_str().unwrap_or_default();
        let told = if summary == task.about { "" } else { summary };
        if let Some(progress) = line["workflow_progress"].as_array() {
            task.job.phases = phases(progress);
        }
        close(&mut task.job, state);
        task.job.line = match (task.job.kind, state) {
            (_, JobState::Stopped) => String::new(),
            (JobKind::Workflow, JobState::Done) => standing(&task.job.phases),
            (JobKind::Command, JobState::Done) => String::new(),
            _ => words::headline(told),
        };
        let report = if task.job.kind == JobKind::Agent { told.into() } else { String::new() };
        Some(Over { call: task.call.clone(), state, report })
    }

    pub fn beside(&mut self, call: &str) {
        self.tasks.iter_mut().filter(|task| task.call == call).for_each(|task| task.beside = true);
    }

    /// The call Claude waited for has come back, whether or not anyone said that the task is over. One in the
    /// background goes on after its call, unless that failed.
    pub fn returned(&mut self, call: &str, state: JobState) {
        self.tasks
            .iter_mut()
            .filter(|task| task.call == call && task.runs() && !(task.beside && state == JobState::Done))
            .for_each(|task| close(&mut task.job, state));
    }

    /// The process is gone, and everything it ran with it. Says which calls that ended.
    pub fn cut_off(&mut self) -> Vec<String> {
        let going = self.tasks.iter_mut().filter(|task| task.runs());
        let cut = |task: &mut Task| {
            close(&mut task.job, JobState::Stopped);
            task.job.line.clear();
            task.call.clone()
        };
        going.map(cut).collect()
    }

    /// What is over has been there to be seen until the person wrote again.
    pub fn tidy(&mut self) {
        self.tasks.retain(Task::runs);
    }

    /// Also what is not shown: a watcher someone asked for would end with the process.
    pub fn any(&self) -> bool {
        self.tasks.iter().any(Task::runs)
    }

    /// Fills in when things began and ended, where Claude Code did not say.
    pub fn stamp(&mut self, now: u64) {
        for job in self.tasks.iter_mut().map(|task| &mut task.job) {
            if job.since == 0 {
                job.since = now;
            }
            if job.state != JobState::Running && job.until.is_none() {
                job.until = Some(now);
            }
            for one in job.phases.iter_mut().flat_map(|phase| &mut phase.jobs) {
                if one.state == JobState::Stopped && one.since > 0 && one.until.is_none() {
                    one.until = Some(now);
                }
            }
        }
    }

    /// Everything worth a line of its own. What an agent runs is part of what that agent does, and
    /// a command that Claude waits for is a step in the conversation.
    pub fn shown(&self) -> impl Iterator<Item = (&Task, &Job)> {
        let led = |task: &Task| {
            let lead = |id: &String| self.tasks.iter().any(|other| other.job.id == *id && other.runs());
            task.parent.as_ref().is_some_and(|id| !task.runs() || lead(id))
        };
        let own = move |task: &&Task| !task.quiet && (task.job.kind != JobKind::Command || (task.beside && !led(task)));
        self.tasks.iter().filter(own).map(|task| (task, &task.job))
    }
}

fn close(job: &mut Job, state: JobState) {
    job.state = state;
    for one in job.phases.iter_mut().flat_map(|phase| &mut phase.jobs) {
        if matches!(one.state, JobState::Running | JobState::Waiting) {
            (one.state, one.line) = (JobState::Stopped, String::new());
        }
    }
}

fn ended(status: &str) -> JobState {
    match status {
        "failed" | "error" => JobState::Failed,
        "stopped" | "killed" | "cancelled" => JobState::Stopped,
        _ => JobState::Done,
    }
}

fn phases(progress: &[Value]) -> Vec<Phase> {
    let title = |value: &Value| value.as_str().unwrap_or_default().to_string();
    let of = |kind: &'static str| progress.iter().filter(move |entry| entry["type"] == kind);
    let mut phases: Vec<(u64, Phase)> = of("workflow_phase")
        .map(|phase| {
            (phase["index"].as_u64().unwrap_or_default(), Phase { title: title(&phase["title"]), jobs: Vec::new() })
        })
        .collect();
    for entry in of("workflow_agent") {
        let index = entry["phaseIndex"].as_u64().unwrap_or_default();
        let at = phases.iter().position(|(own, _)| *own == index).unwrap_or_else(|| {
            phases.push((index, Phase { title: title(&entry["phaseTitle"]), jobs: Vec::new() }));
            phases.len() - 1
        });
        phases[at].1.jobs.push(member(entry));
    }
    phases.into_iter().map(|(_, phase)| phase).collect()
}

/// One agent of a workflow.
fn member(entry: &Value) -> Job {
    let text = |key: &str| entry[key].as_str().unwrap_or_default();
    let state = match text("state") {
        "done" => JobState::Done,
        "error" if entry["endedWithRun"].is_string() => JobState::Stopped,
        "error" => JobState::Failed,
        _ if entry["startedAt"].is_u64() => JobState::Running,
        _ => JobState::Waiting,
    };
    let line = match state {
        JobState::Running if text("lastToolName").is_empty() => "Thinking".into(),
        JobState::Running => {
            // Long ones come cut off, and half a path names nothing.
            let subject = Some(text("lastToolSummary")).filter(|subject| !subject.ends_with('…')).unwrap_or_default();
            let mut call = Call::new(text("lastToolName"), &json!({}));
            call.subject = subject.into();
            call.doing()
        }
        JobState::Failed => words::headline(text("error")),
        // Some answer with data for the workflow, which is not for reading.
        JobState::Done if !text("resultPreview").trim_start().starts_with(['{', '[']) => {
            words::headline(text("resultPreview"))
        }
        _ => String::new(),
    };
    let since = entry["startedAt"].as_u64().unwrap_or_default();
    let took = entry["durationMs"].as_u64().map(|took| since + took);
    let name = Some(text("label")).filter(|label| !label.is_empty()).unwrap_or(text("promptPreview"));
    Job {
        id: format!("{}", entry["index"].as_u64().unwrap_or_default()),
        kind: JobKind::Agent,
        name: words::cut(&label(name), 80),
        state,
        line,
        since,
        until: match state {
            JobState::Running | JobState::Waiting => None,
            _ => took.or(entry["lastProgressAt"].as_u64()),
        },
        phases: Vec::new(),
    }
}

/// `review:bugs` is "Review: bugs".
fn label(name: &str) -> String {
    match name.split_once(':') {
        Some((kind, rest)) if !kind.contains(char::is_whitespace) && !rest.starts_with([' ', '/']) => {
            format!("{}: {}", words::capital(kind), rest.trim())
        }
        _ => words::capital(name),
    }
}

/// Where a workflow stands. How many agents are still to come is not known, so it does not say.
fn standing(phases: &[Phase]) -> String {
    let count = |jobs: &[Job], state: JobState| jobs.iter().filter(|job| job.state == state).count();
    let going = |job: &Job| matches!(job.state, JobState::Running | JobState::Waiting);
    if let Some(phase) = phases.iter().find(|phase| phase.jobs.iter().any(going)) {
        let over = phase.jobs.len() - phase.jobs.iter().filter(|job| going(job)).count();
        let done = format!("{over} of {} done", phase.jobs.len());
        return if phase.title.is_empty() { done } else { format!("{}, {done}", phase.title) };
    }
    let all: Vec<Job> = phases.iter().flat_map(|phase| phase.jobs.clone()).collect();
    match (all.len(), count(&all, JobState::Failed)) {
        (0, _) => String::new(),
        (all, 0) => words::count(all, "agent", "agents"),
        (all, failed) => format!("{failed} of {} failed", words::count(all, "agent", "agents")),
    }
}

/// How something in the background ended, as a transcript has it: written to Claude, in tags.
pub fn notice(text: &str) -> Option<Over> {
    let text = text.split_once("<task-notification>")?.1;
    let tag = |name: &str| {
        let inside = text.split_once(&format!("<{name}>"))?.1.split_once(&format!("</{name}>"))?.0;
        Some(inside.trim().to_string())
    };
    Some(Over { call: tag("tool-use-id")?, state: ended(&tag("status")?), report: tag("result").unwrap_or_default() })
}

#[cfg(test)]
#[path = "work_tests.rs"]
mod tests;

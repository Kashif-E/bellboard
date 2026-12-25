use super::*;

fn started(id: &str, kind: &str, about: &str) -> Value {
    json!({"task_id": id, "tool_use_id": format!("call-{id}"), "task_type": kind, "description": about})
}

fn ended_as(id: &str, status: &str, summary: &str) -> Value {
    json!({"task_id": id, "status": status, "summary": summary})
}

fn agent(index: u64, phase: u64, state: &str, more: Value) -> Value {
    let mut entry = json!({"type": "workflow_agent", "index": index, "phaseIndex": phase, "label": format!("read:{index}"), "state": state});
    entry.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
    entry
}

fn names(work: &Work) -> Vec<&str> {
    work.shown().map(|(_, job)| job.name.as_str()).collect()
}

fn only(work: &Work) -> Job {
    work.shown().next().unwrap().1.clone()
}

#[test]
fn an_agent_says_what_it_does_and_how_it_ended() {
    let mut work = Work::default();
    work.start(&started("a", "local_agent", "count the words"), true);
    work.stamp(1000);
    assert_eq!((only(&work).name.as_str(), only(&work).since, only(&work).until), ("Count the words", 1000, None));
    work.go_on(&json!({"task_id": "a", "description": "Reading notes.md", "last_tool_name": "Read"}));
    assert_eq!(only(&work).line, "Reading notes.md");
    work.go_on(&json!({"task_id": "a", "description": "Running Look for the word", "last_tool_name": "Bash"}));
    assert_eq!(only(&work).line, "Looking for the word");
    let over = work.end(&ended_as("a", "completed", "There are **two** words. Both are short.")).unwrap();
    assert_eq!((over.call.as_str(), over.state), ("call-a", JobState::Done));
    assert_eq!(over.report, "There are **two** words. Both are short.");
    work.stamp(9000);
    work.stamp(12000);
    let job = only(&work);
    assert_eq!((job.state, job.line.as_str(), job.until), (JobState::Done, "There are two words", Some(9000)));
    // What comes late does not start it again.
    work.go_on(&json!({"task_id": "a", "description": "Reading notes.md"}));
    assert_eq!(only(&work).line, "There are two words");
    assert!(!work.any());
}

#[test]
fn one_that_was_stopped_reports_nothing() {
    let mut work = Work::default();
    work.start(&started("a", "local_agent", "Wait"), true);
    let over = work.end(&ended_as("a", "stopped", "Wait")).unwrap();
    assert_eq!((over.state, over.report.as_str()), (JobState::Stopped, ""));
    work.start(&started("b", "local_agent", "Look"), true);
    work.end(&ended_as("b", "failed", "The connection was lost."));
    let jobs: Vec<(JobState, String)> = work.shown().map(|(_, job)| (job.state, job.line.clone())).collect();
    assert_eq!(jobs, [(JobState::Stopped, String::new()), (JobState::Failed, "The connection was lost".into())]);
}

#[test]
fn a_command_is_only_shown_when_claude_does_not_wait_for_it() {
    let mut work = Work::default();
    work.start(&started("waited", "local_bash", "Build"), true);
    assert!(names(&work).is_empty() && work.any());
    work.start(&started("server", "local_bash", "Serve the page"), true);
    work.beside("call-server");
    work.start(&started("later", "local_bash", "Test"), true);
    work.change(&json!({"task_id": "later", "patch": {"is_backgrounded": true}}));
    assert_eq!(names(&work), ["Serve the page", "Test"]);
}

#[test]
fn what_an_agent_runs_belongs_to_it_until_it_is_gone() {
    let mut work = Work::default();
    work.start(&started("a", "local_agent", "Look"), true);
    let mut own = started("c", "local_bash", "Serve");
    own["parent_task_id"] = json!("a");
    work.start(&own, false);
    assert_eq!(names(&work), ["Look"]);
    work.end(&ended_as("a", "completed", "Done."));
    assert_eq!(names(&work), ["Look", "Serve"], "nobody else says that it still runs");
    work.end(&ended_as("c", "completed", ""));
    assert_eq!(names(&work), ["Look"]);
}

#[test]
fn housekeeping_is_not_shown() {
    let mut work = Work::default();
    let mut quiet = started("q", "local_agent", "Tidy up");
    quiet["ambient"] = json!(true);
    work.start(&quiet, false);
    assert!(names(&work).is_empty());
}

#[test]
fn a_workflow_shows_its_phases() {
    let mut work = Work::default();
    work.start(&started("w", "local_workflow", "Check both files"), true);
    let phase = |index: u64, title: &str| json!({"type": "workflow_phase", "index": index, "title": title});
    let running = json!({"startedAt": 5, "lastToolName": "Read", "lastToolSummary": "/work/a/notes.md"});
    work.go_on(&json!({"task_id": "w", "workflow_progress": [
        phase(1, "Read"), phase(2, "Judge"),
        agent(1, 1, "done", json!({"startedAt": 5, "durationMs": 20, "resultPreview": "Two words. Short."})),
        agent(2, 1, "progress", running),
        agent(3, 1, "start", json!({"queuedAt": 5})),
    ]}));
    let job = only(&work);
    assert_eq!(job.line, "Read, 1 of 3 done");
    assert_eq!(job.phases.iter().map(|phase| phase.jobs.len()).collect::<Vec<_>>(), [3, 0]);
    let told = |job: &Job| (job.name.clone(), job.state, job.line.clone(), job.until);
    let read: Vec<_> = job.phases[0].jobs.iter().map(told).collect();
    assert_eq!(read[0], ("Read: 1".into(), JobState::Done, "Two words".into(), Some(25)));
    assert_eq!(read[1], ("Read: 2".into(), JobState::Running, "Reading notes.md".into(), None));
    assert_eq!(read[2], ("Read: 3".into(), JobState::Waiting, String::new(), None));

    // A line without the agents only says that it is alive.
    work.go_on(&json!({"task_id": "w", "description": "Read: read:2"}));
    assert_eq!(only(&work), job);

    work.end(&ended_as("w", "stopped", "Check both files"));
    let states: Vec<JobState> = only(&work).phases[0].jobs.iter().map(|job| job.state).collect();
    assert_eq!(states, [JobState::Done, JobState::Stopped, JobState::Stopped]);
}

#[test]
fn a_workflow_says_what_failed() {
    let mut work = Work::default();
    work.start(&started("w", "local_workflow", "Check"), true);
    let mut end = ended_as("w", "completed", "Dynamic workflow \"Check\" completed");
    end["workflow_progress"] = json!([
        agent(1, 1, "error", json!({"startedAt": 5, "error": "There is no such model. Choose another."})),
        agent(2, 1, "error", json!({"startedAt": 5, "error": "Stopped", "endedWithRun": "stopped"})),
        agent(3, 1, "done", json!({"startedAt": 5, "resultPreview": "{\"ok\": true}"})),
    ]);
    work.end(&end);
    let job = only(&work);
    assert_eq!((job.state, job.line.as_str()), (JobState::Done, "1 of 3 agents failed"));
    let told: Vec<_> = job.phases[0].jobs.iter().map(|job| (job.state, job.line.as_str())).collect();
    assert_eq!(told, [(JobState::Failed, "There is no such model"), (JobState::Stopped, ""), (JobState::Done, "")]);
}

#[test]
fn half_a_path_is_not_a_name() {
    let entry = json!({"startedAt": 5, "lastToolName": "Read", "lastToolSummary": "/work/a/very/long/pa…"});
    assert_eq!(member(&agent(1, 1, "progress", entry)).line, "Reading a file");
}

#[test]
fn labels_read_as_words() {
    let read = [
        ("review:bugs", "Review: bugs"),
        ("judge", "Judge"),
        ("Look at http://a.b", "Look at http://a.b"),
        ("a: b", "A: b"),
    ];
    read.iter().for_each(|(from, to)| assert_eq!(label(from), *to));
}

#[test]
fn a_notice_in_a_transcript_says_how_it_ended() {
    let text = "<task-notification>\n<task-id>a</task-id>\n<tool-use-id>t1</tool-use-id>\n<status>failed</status>\n<summary>Gone</summary>\n<result>Half of it</result>\n</task-notification>";
    assert_eq!(notice(text), Some(Over { call: "t1".into(), state: JobState::Failed, report: "Half of it".into() }));
    // Something it watches for has happened, and it goes on.
    assert_eq!(notice("<task-notification><tool-use-id>t1</tool-use-id><event>x</event></task-notification>"), None);
    assert_eq!(notice("What is a <status>?"), None);
}

#[test]
fn one_that_was_written_to_again_goes_on_after_that_call() {
    let mut work = Work::default();
    let mut again = started("a", "local_agent", "Look");
    again["is_backgrounded"] = json!(true);
    work.start(&again, true);
    work.returned("call-a", JobState::Done);
    assert!(work.any() && only(&work).state == JobState::Running);
    // It never came to that.
    work.returned("call-a", JobState::Failed);
    assert!(!work.any() && only(&work).state == JobState::Failed);
    // Claude waited for this one.
    work.start(&started("b", "local_agent", "Look"), true);
    work.returned("call-b", JobState::Done);
    assert!(!work.any());
}

#[test]
fn an_agent_that_waits_for_its_own_is_not_over() {
    let mut work = Work::default();
    work.start(&started("a", "local_agent", "Look"), true);
    let mut waits = ended_as("a", "completed", "I have sent two others.");
    waits["waiting_on_agents"] = json!(true);
    assert_eq!(work.end(&waits), None);
    assert_eq!((only(&work).state, only(&work).line.as_str()), (JobState::Running, "Waiting for its agents"));
    assert_eq!(work.change(&json!({"task_id": "a", "patch": {"status": "completed"}})), None);
    // This can be all that a stop says.
    let killed = json!({"task_id": "a", "patch": {"status": "killed"}});
    let over = Over { call: "call-a".into(), state: JobState::Stopped, report: String::new() };
    assert_eq!(work.change(&killed), Some(over));
    assert_eq!((only(&work).state, only(&work).line.as_str()), (JobState::Stopped, ""));
    assert_eq!(work.change(&killed), None);
}

#[test]
fn an_agent_cut_off_inside_a_workflow_stops_counting() {
    let mut work = Work::default();
    work.start(&started("w", "local_workflow", "Check"), true);
    let progress = json!([agent(1, 1, "progress", json!({"startedAt": 5})), agent(2, 1, "start", json!({}))]);
    work.go_on(&json!({"task_id": "w", "workflow_progress": progress}));
    work.stamp(50);
    assert_eq!(only(&work).phases[0].jobs[0].until, None);
    work.cut_off();
    work.stamp(100);
    work.stamp(200);
    let until: Vec<_> = only(&work).phases[0].jobs.iter().map(|job| (job.state, job.until)).collect();
    assert_eq!(until, [(JobState::Stopped, Some(100)), (JobState::Stopped, None)], "the other never began");
}

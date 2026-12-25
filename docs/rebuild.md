# Bellboard, rebuilt: SwiftUI in front, Rust underneath

Paths under `src/` and `ear/` below mean the app before this one, now in `old/`.

One line: a calm place to read and steer many Claude Code sessions, quiet until one needs you.

Approved on 25 Dec 2026: rebuild the window in SwiftUI to match the design in `design/`, keep Rust underneath to run the
sessions, drop the Bell board look. Split panes, voice and the pixel buddies stay.

## Shape

    engine/     Rust, no drawing. Runs sessions, turns what Claude sends into a conversation, saves the board.
    app/        Swift package. Buddies, Screen (terminal), Board (model and views), Bellboard (the app itself).
    contract/   Samples of every message between them. Both sides are tested against these files.
    design/     The approved design. Open Main.dc.html and Pane.dc.html: sizes, colours, words and behaviour are in them.
    src/, ear/  The old app. Read it, reuse it, do not change it. It goes once the new one works.

The two halves share four C functions (`app/Sources/CEngine/include/engine.h`) that pass JSON. `engine/src/protocol.rs`
defines every message; `app/Sources/Board/Protocol.swift` mirrors it. Neither changes without the other and `contract/`.

## Engine

**Two ways to run a session, never both at once.**

1. *Conversation* (normal): `claude -p --input-format stream-json --output-format stream-json --verbose
   --include-partial-messages --replay-user-messages --permission-prompt-tool stdio` with `--session-id <id>` (new) or
   `--resume <id>`. Started through the person's login shell as `src/term.rs` `command()` does, because apps opened from
   the Dock have almost no PATH. Remove `CLAUDE*` variables except `CLAUDE_CONFIG_DIR` from its environment. Its
   folder is the session's. Lines that are not JSON (a chatty `.zshrc`) are skipped. The first thing written is
   `{"type":"control_request","request_id":…,"request":{"subtype":"initialize","hooks":null}}`.
2. *Claude's own screen* (`terminal`): `claude --resume <id>` (or `--session-id` when it has no transcript yet) in a
   pseudo-terminal with alacritty_terminal, as `src/term.rs` does. Going over: close the first one's input, wait for it
   to end, start the other. Not while it is working or asking: answer with `trouble`. Coming back: end the terminal, read the
   transcript again.

Recorded real traffic is in `engine/tests/recordings/*.txt` (`>` written, `<` read): allow, deny, ask (a question),
edit, stop (interrupt). Facts from them:
- `can_use_tool` arrives as a `control_request`; answer with a `control_response` whose `response.response` is
  `{"behavior":"allow","updatedInput":<input unchanged>}`, or `{"behavior":"deny","message":…}`. "Always" adds
  `"updatedPermissions":[<the suggestions of type addRules>]`; for an edit whose only suggestion is `setMode`, that one.
- `AskUserQuestion` is answered with allow and `updatedInput: {questions, answers: {<question>: <label>}}`; several labels are
  joined with ", ". Something else written: `{questions, answers: {}, response: <words>}`.
- `ExitPlanMode` carries `input.plan`. It becomes `Ask::Plan`.
- Claude echoes our `control_response` back. `control_cancel_request` withdraws a question.
- Several requests can wait at once (parallel tools, helpers). Queue them; show one at a time.
- An interrupt is a `control_request` with subtype `interrupt`. The turn then ends with a `result` and an exit code of 1 is normal.
- `tool_use_result.structuredPatch` holds an edit's hunks, `originalFile` what the file was. In a transcript the same
  field is `toolUseResult`. Otherwise transcripts (`~/.claude/projects/<slug>/<id>.jsonl`, path in `src/claude.rs`) and the live
  stream have the same `user` and `assistant` messages, so one reducer reads both. Skip `isSidechain`, `isMeta`, and
  messages with a `parent_tool_use_id`. Transcripts can be hundreds of megabytes: read the last 4 MB, start at a whole line and at a
  message of the person's, and say "Earlier messages are not shown" in a `note` when something was left out.
- Plans come from `TodoWrite {todos:[{content,status,activeForm}]}` or from `TaskCreate {subject,…}` (its result has `task.id`)
  and `TaskUpdate {taskId,status}`. Most sessions have none.

**The conversation** (`chat.rs`, pure: lines in, items and changes to the session out). Text in one reply is one `say`; while
partial pieces arrive it is `live`. Tool calls gather in one `steps` item until something is said. Neighbours of the
same kind join: "Read 6 files" (Read, Grep, Glob, LSP), "Edited 2 files" with "+20 −3". Each Bash is its own step, labelled with
its `description` (first letter large), with the command and the last 12 lines of output underneath. A tool nobody
planned for reads naturally: `mcp__prism__query_metric` is "Query metric". Thinking is not shown. Text the machine wrote
as if it were the person (`<system-reminder>`, `<command-name>`, local command output, "[Request interrupted…") is never shown as `you`;
a slash command shows as what was typed, an interruption as the note "Stopped", compaction as "Earlier messages were summed up".

**Sessions.** Reading a transcript is instant and starting Claude is not, so a session opens from its transcript, asleep, and
its process starts on `warm` or `say`. It goes back to sleep after 30 quiet minutes unless something it started still runs. `say` while
it works is written straight away; Claude takes it when it can. `say` while a permission waits is `deny` with those
words. A crash or a failed start is `failed`, with the reason in plain words, and writing starts it again. A message that never reached Claude (stopped before it was
ready, no start, open elsewhere, folder refused, app quit) goes back into the message box (`back`), once, and is never sent by itself.
Work Claude started that outlives its turn is named in `background`; closing, quitting and Claude's own screen end it, so the window asks first.
When a transcript changed since it was read (someone went on in Terminal), it is read again before the session starts or comes into view.
When Claude deleted it, title and summary stay and a note says that writing starts a new conversation. New sessions stand first.

**Modes.** What Claude may do without asking is `Session.mode`: None until Claude has said it (its `initialize` answer), because its
own settings decide until someone chooses. A choice is sent with `set_permission_mode`, also while it works, and again before the
first message of every later start. What is shown is always what Claude answered: when it refuses, the last agreed mode comes back and
its reason is told. After an agreed plan Claude goes back to the mode before, says so in a `status` line, and that holds after
sleep too. Never asking (`dontAsk`) and no checks (`bypassPermissions`) are shown when someone's settings start with them, and not offered.

**Work beside the turn** (`work.rs`, pure as well). `Session.work` lists agents, workflows and commands in the background, from the `system`
lines `task_started`, `task_progress`, `task_updated` and `task_notification`. A workflow's phases and agents come in `workflow_progress`,
which some lines leave out: then the last one holds. Not listed: a command Claude waits for (it is a step), what an agent runs while
that agent runs, and what Claude Code marks `ambient`. What has ended stays until Claude takes up the person's next message. `stop_job` sends
`stop_task` for one of them. A step that said "In the background" says how it ended; in a transcript that is in a `<task-notification>`, and one
without an end was stopped with its process. An agent with `waiting_on_agents` is not over. One that was written to again goes on after that call has returned.

- A step says "Edit x" until the edit is done. One that was stopped or refused has the icon `halted`.
- `always` is the whole phrase on the button and says exactly what is covered and for how long. The window adds nothing.
- `state` and `line`: see `protocol.rs`. Say only what is known: "Last command failed", never "2 tests failed".
- `line` when ready is the first sentence of the last reply without its markdown, 80 letters at most, ended at a word; `gist` is
  the first two sentences, 220 at most.
- `name` is the folder's; the second in one folder is "tide-tables 2".
- `buddy`: the folder decides, as `Guest::choose` in `src/guest.rs`, and no two on the board look alike until there are more than eight.
- Trust: `-p` skips Claude's own question about trusting a folder, so the engine asks. A folder is trusted when it, or one
  above it below the home folder, has `hasTrustDialogAccepted` in `~/.claude.json` (read only, never written), or was allowed here before
  (kept in our own state). Until allowed nothing starts, not even git.
- `copy`: `git worktree add -b bellboard/<name>-<n> <board folder>/copies/<name>-<n>`, run with git's hooks off. Never removed by us.
- `elsewhere`: a live process in `~/.claude/sessions` that is not ours holds that session (`src/claude.rs`, `src/mac.rs` `host_of`).
  Opening one is refused with `trouble`.
- `changes`: for each file edited in this conversation, `/usr/bin/diff -U3` of what it was before the first edit against what
  it is now; when that is not known, the edits' own hunks in order. At most 4000 lines a file.
- Saved in `~/Library/Application Support/Bellboard/board.json`, or `BELLBOARD_HOME`. The old app's `state.json` is read once, while there is
  no `board.json`, and never written. Write beside, sync and swap. `board.lock` is held as long as the engine runs; a second copy gets `busy`,
  shows the first one and ends. A damaged file is set aside under a dated name, and the person is told, as when saving fails.
- `hello` also names the last 20 closed sessions, so ⇧⌘T works after a restart. Drafts, their files and the first task of a new session are
  kept by the window in its own notes (`remember`).
- Sending: at most one `items` for a session every 33 ms, always from the first item that changed, always the last word in the end.
- Folders: `claude.rs` `folders`, 200 folders with their earlier conversations, 500 in all, the newest first. Read transcripts for titles off the
  main loop. What was listed last goes out at once, then the new list with `fresh`.
  A closed copy is listed with the folder it was made of, and goes on in its copy.
- Resume (⌘O, or `/resume` in a message box) searches them all by title, first words, folder and id. Continue Latest (⇧⌘O) waits for the `fresh`
  list and opens the newest that is not on the board or running elsewhere; on the new session page, the newest in the folder chosen there.

One thread owns all state and takes everything from one channel; readers and timers only send to it. No async runtime. Rust that panics must not take the app with it: catch at
the C edge, log, send `trouble`.

## App

- `BoardModel` (`@MainActor @Observable`): takes `Event`s through `hear(_:)`, sends `Command`s through a closure. Everything the views do goes
  through it. Views hold only what dies with them (hover, which menu is open).
- `Sample` plays the design's own sessions (SESSIONS, DIFFS, FOLDERS in Main.dc.html) through the same `hear`, so each design
  screen can be drawn and compared, and the app can be tried with `--sample` without touching Claude.
- Panes: port `src/layout.rs` and its tests to Swift (`Panes.swift`), with `SessionID` in place of numbers.
- The grid (⌘G) shows every session in the sidebar's order, down to 240 by 150 each; past that the ones asleep longest stay out and
  the slip says how many. ⇧⌘E does the same with the running ones, only as many as can be read. Either one again goes back to the
  arrangement from before the first, which is also what the next launch opens with. The grid is laid out again when the window changes
  size, unless someone moved it by hand and it still fits. ⌥⌘1 to 4 make a new arrangement, with no way back.
- A pane under 300 either way is small (`GlancePane.swift`): who it is, how it is, and the last thing that matters. It does not count
  as read, and what is typed at it enlarges it when it has no box. It offers Allow only when everything that would be allowed is
  there to read. Otherwise it says Answer, and Answer, ⌘⏎, the digits and Escape enlarge it.
- The mode and what is at work stand in quiet words at the right of the buddy, and open a menu and a list (`Modes.swift`, `Work.swift`). The
  list is also at the top of the side panel. Every agent has a buddy of its own, never the session's. The running phase of a
  workflow is open and the others are closed, until someone turns one.
- A question never outgrows its pane. When there is too little room its text scrolls and the buttons stay in view. An answer taken
  back is no longer marked as chosen, and a session closed while enlarged comes back enlarged.
- Voice: port `ear/ear.swift` to an actor inside the app (`Ear.swift`); no helper process. Same engines, same downloads, same
  end-of-recording behaviour. Sound from a file must still work, for tests.
- Real Liquid Glass (`.glassEffect`, `GlassEffectContainer`) on the sidebar, the button cluster, the message box and "Latest"; never behind reading
  text. The design's `lift` shadows and `glass` colours are stand-ins for it. SF Symbols in place of the drawn icons.
- Real menus, real text fields (`TextField(axis: .vertical)` or an NSTextView where return, shift-return, paste of files and undo need
  it), real window buttons in the sidebar (`.windowStyle(.hiddenTitleBar)`).
- Text can be selected and copied everywhere in a conversation.
- The keyboard belongs to the pane in front. A question never takes it from someone who is typing, and words begun before a request came
  are not taken as its answer for two seconds; the line above the box then says what sending does.
- Listening ends when its session is no longer in front; the words go into its box, unsent.
- Follow the system's light and dark, Reduce Motion, Reduce Transparency, Increase Contrast. VoiceOver labels as in the design.
- Speed: a 2000-item conversation scrolls without a hitch and typing never waits for it. Only the views whose data changed redraw.

## Rules for everyone

- Write tests first, on real data where there is any. Run them. A failing test is right until shown otherwise.
- Never swallow an error: log it (`eprintln!`, `os.Logger`), naming the operation and never the person's text or paths, then fall back.
- Swift 6 strict concurrency without escapes; no force unwrap, `try!`, `as!`. Rust: no `unwrap` outside tests, clippy clean.
- Comments only for what the code cannot show. Plain words, no em dashes in the app's text except in code.
- The Mac is small and busy: `cargo` with `-j4`, `swift build --jobs 4`, each worker with its own `--scratch-path`/`CARGO_TARGET_DIR` under the
  scratch folder, one build at a time. Nothing may take the keyboard or bring a window to the front. No simulators.
- Never touch the person's running sessions, `~/.claude`, `~/.claude.json` or `~/Library/Application Support/Bellboard`. Tests use temporary
  folders and a pretend `claude` (a script that plays a recording). Real `claude` calls cost the person's allowance (81% used this week):
  only where the brief allows them, and with `--model haiku`.
- No commits.

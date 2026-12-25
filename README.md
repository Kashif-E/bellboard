<p align="center"><img src="assets/icon.png" width="112" alt=""></p>

<h1 align="center">Bellboard</h1>

<p align="center">Every Claude Code session in one window, and a pixel buddy for each.</p>

<p align="center">
  <a href="https://github.com/Kashif-E/bellboard/releases/latest"><img src="docs/film.webp" width="880" alt="Bellboard through a day: eight sessions in a grid, one dragged beside another, one spoken to, and everyone asleep at night"></a>
</p>

<p align="center">
  <a href="https://github.com/Kashif-E/bellboard/releases/latest"><b>Download for Mac</b></a> &nbsp; <a href="https://github.com/Kashif-E/bellboard/releases/latest/download/Bellboard-film.mp4">Watch the whole film, with sound (1:45, 69 MB)</a>
</p>

A work tool: calm enough to read in all day, quiet until a session needs you, then impossible to misread.

- **See everyone at once.** ⌘G lays every session out in a grid. Answer from there, or enlarge one.
- **Never hunt for the one that is stuck.** ⌘J goes to whoever is waiting. ⌘E is everything you missed, on one page.
- **Know who else is at work.** Agents and workflows each have a line: what they do now, how long it has taken, how it
  ended. Stop one and the others go on.
- **Choose how much it asks.** Ask first, accept edits, plan, or auto, for each session. ⇧Tab goes through them.
- **Say it.** ⌘R turns speech into a message, worked out on your Mac.
- **Read what changed** line by line, and ask for a change on the spot.
- **Close the wrong one?** Undo brings it back.
- **Claude Code is still there.** Its own screen is one key away, for anything Bellboard does not show.

## Install

You need a Mac with Apple silicon, macOS 26 or later, and [Claude Code](https://code.claude.com/docs) installed and signed in.

1. Download the `.dmg` from [Releases](https://github.com/Kashif-E/bellboard/releases/latest), open it and drag Bellboard onto Applications.
2. Open Bellboard. macOS says it cannot check it, because this build is not notarized by Apple. Choose Done.
3. Go to System Settings, Privacy & Security, scroll down and choose Open Anyway. This is only needed once for each version.

## Build it yourself

    tools/build.sh           # makes dist/Bellboard.app, signed for this Mac only
    tools/dmg.sh             # makes dist/Bellboard-<version>.dmg, the one on Releases

It needs Xcode and the rustup toolchain (`brew install rustup`); the disk image also needs `uv`. To look at the window with
made-up sessions and no Claude: `dist/Bellboard.app/Contents/MacOS/Bellboard --sample`.

Tests, with rustup's `cargo` first on the PATH. The engine library has to be built first, so run `tools/build.sh` once:

    cd engine && cargo test
    tools/test.sh

The window's tests can save what they draw; see `app/Tests/BoardTests`.

## Keys

| | |
|---|---|
| ⌘N | New session: choose a folder, or carry on an earlier conversation |
| ⌘O | Resume: search every earlier conversation in every folder, like `claude --resume`. Typing `/resume` does the same |
| ⇧⌘O | Continue the latest conversation that is not open yet, like `claude --continue`. On the new session page, the latest in the chosen folder |
| ⌘E | Catch up: everything that waits for you, on one page |
| ⌘J | Go to whoever is waiting |
| ⌘⏎, esc, 1 to 9 | Allow, don't allow, choose an answer |
| ⌘R | Speak. ⌘R again puts the words in the message box to change first |
| ⌘. | Stop Claude |
| ⇧Tab | In the message box: the next mode |
| ⌘D, ⇧⌘D | Open another session to the right, or below |
| ⌘G | Grid of all sessions, sleeping ones too, and back |
| ⇧⌘E | Show the running sessions at once, as many as can be read, and put it back |
| ⌥⌘1 to ⌥⌘4 | One, two, three or four at once, the one in front first |
| ⌥⌘ and an arrow, ⇧⌘[ and ⇧⌘] | Move between panes, or sessions |
| ⇧⌘⏎, ⌥⌘W | Enlarge a pane (a double click does it too in a small one), take it out of view |
| ⌥⌘P | What is running, the plan and the changed files |
| ⌥⌘T | Claude's own screen, for anything Bellboard does not show, and back |
| ⌘W, ⇧⌘T | Close a session, bring it back |
| ⌘F | Find a session |
| ⌘+, ⌘−, ⌘0 | Text size |

Drag a session from the sidebar, or a pane by its header, onto the edge of another pane to put it there, or onto the
middle to swap. Drop files on a session to give them to Claude.

## How it works

- `engine/` (Rust) runs the sessions and draws nothing. It starts `claude` through your login shell and speaks its
  JSON protocol, the one Claude Code's own SDKs use, turns what comes back into a conversation, and saves the board in
  `~/Library/Application Support/Bellboard/`. For Claude's own screen it ends that process and resumes the same
  conversation in a real terminal (alacritty's engine). It only ever reads Claude Code's own files.
- `app/` (Swift) is the window. `Board` is what it knows and shows, `Buddies` the characters, `Screen` the terminal
  view, `Bellboard` the app itself with its menus and alerts. `Board/Ear.swift` uses Apple's on-device speech model;
  sound is never saved or sent anywhere.
- They talk through four C functions and JSON (`app/Sources/CEngine/include/engine.h`). `contract/` holds one sample of
  every message, and both sides are tested against it.
- `film/` makes the film: the app's real window plays a script with made-up sessions. `film/film.sh` runs the steps and says
  what each needs. The moving picture above is `docs/film.webp`, seven pieces of it. Music: "Morning Coffee" by HoliznaCC0 (CC0).
- `docs/rebuild.md` is the specification, `design/` the design it was built from. `old/` is the app before this one;
  nothing uses it.

Quitting ends the sessions running here, and asks first while one still works. Their conversations are kept, and they
wake when you write to them. Only one copy of Bellboard opens a board at a time.

For trying things without touching your own board, `BELLBOARD_HOME=<folder>` keeps it separate.
`engine/examples/drive.rs` runs the engine by hand.

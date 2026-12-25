//! Speaking to a session. The words show over its pane as they are heard, and land in its prompt.

use super::*;
use crate::voice::{Ear, Heard};
use futures::StreamExt;
use std::collections::VecDeque;

pub(super) enum Hearing {
    Starting,
    Downloading(f32),
    Listening,
    /// The microphone is closed and the last words are being settled.
    Finishing { send: bool },
}

pub(super) struct Voice {
    pub key: u64,
    pub hearing: Hearing,
    pub settled: String,
    pub guess: String,
    /// How loud it was lately, newest last.
    pub levels: VecDeque<f32>,
    ear: Ear,
    _listening: Task<()>,
}

pub(super) const LEVELS: usize = 14;

impl Board {
    pub(super) fn talk(&mut self, key: u64, window: &mut Window, cx: &mut Context<Self>) {
        if self.voice.is_some() {
            return self.finish_talking(false, cx);
        }
        let Some(row) = self.row(key).filter(|row| row.terminal.is_some()) else {
            return self.tell("Open a session first, then speak to it.".into(), cx);
        };
        let mut names = vec!["Claude".to_string(), claude::folder_name(&row.saved.cwd)];
        names.extend(row.saved.name.clone());
        let (ear, mut incoming) = match Ear::open(&names) {
            Ok(opened) => opened,
            Err(err) => {
                eprintln!("bellboard: starting the speech helper failed: {err}");
                return self.tell("Speech could not start. Build the app again with tools/bundle.sh.".into(), cx);
            }
        };
        let listening = cx.spawn(async move |this, cx| {
            while let Some(news) = incoming.next().await {
                if this.update(cx, |this, cx| this.hear(news, cx)).is_err() {
                    return;
                }
            }
            // Reached only if it went without a last word: hearing one ends this task.
            this.update(cx, |this, cx| {
                this.voice = None;
                this.tell("Listening stopped by itself. Press ⌘R to try again.".into(), cx);
            })
            .ok();
        });
        self.voice = Some(Voice {
            key,
            hearing: Hearing::Starting,
            settled: String::new(),
            guess: String::new(),
            levels: VecDeque::from([0.0; LEVELS]),
            ear,
            _listening: listening,
        });
        self.select(Selected::Row(key), window, cx);
    }

    #[cfg(test)]
    pub(super) fn pretend_to_listen(&mut self, key: u64, settled: &str, guess: &str) {
        self.voice = Some(Voice {
            key,
            hearing: Hearing::Listening,
            settled: settled.into(),
            guess: guess.into(),
            levels: (0..LEVELS).map(|n| (n as f32 * 0.9).sin().abs()).collect(),
            ear: Ear::pretend().expect("cat runs"),
            _listening: Task::ready(()),
        });
    }

    pub(super) fn hear(&mut self, news: Heard, cx: &mut Context<Self>) {
        let Some(voice) = &mut self.voice else { return };
        match news {
            Heard::Listening => voice.hearing = Hearing::Listening,
            Heard::Downloading(progress) => voice.hearing = Hearing::Downloading(progress),
            Heard::Level(level) => {
                voice.levels.pop_front();
                voice.levels.push_back(level);
            }
            Heard::Words { settled, guess } => (voice.settled, voice.guess) = (settled, guess),
            Heard::Done(words) => {
                let (key, send) = (voice.key, matches!(voice.hearing, Hearing::Finishing { send: true }));
                self.voice = None;
                let terminal = self.row(key).and_then(|row| row.terminal.clone());
                match terminal {
                    _ if words.is_empty() => self.tell("No words were heard.".into(), cx),
                    Some(terminal) => terminal.update(cx, |terminal, cx| terminal.dictate(&words, send, cx)),
                    // The session ended while you spoke. The words are still yours.
                    None => {
                        cx.write_to_clipboard(ClipboardItem::new_string(words));
                        self.tell("That session has ended. Your words are on the clipboard.".into(), cx);
                    }
                }
            }
            Heard::Failed(problem) => {
                self.voice = None;
                let words = if problem == "microphone" {
                    "Allow the microphone for Bellboard in System Settings, under Privacy & Security.".into()
                } else {
                    format!("Listening stopped: {problem}")
                };
                self.tell(words, cx);
            }
        }
        cx.notify();
    }

    pub(super) fn finish_talking(&mut self, send: bool, cx: &mut Context<Self>) {
        if let Some(voice) = &mut self.voice
            && !matches!(voice.hearing, Hearing::Finishing { .. })
        {
            voice.hearing = Hearing::Finishing { send };
            voice.ear.finish();
            cx.notify();
        }
    }

    pub(super) fn drop_words(&mut self, cx: &mut Context<Self>) {
        self.voice = None;
        self.settle(cx);
    }
}

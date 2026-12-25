//! The decisions behind the board, kept apart from drawing so they can be tested: what counts as
//! news, who is next, what the bellhop says.

use crate::claude::Activity;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum News {
    NeedsYou,
    Finished,
}

/// What changed between two looks at a session. The first look is never news, or every launch
/// would open with a burst of alerts about things that were already so.
pub fn news(before: Option<Activity>, after: Activity) -> Option<News> {
    let before = before?;
    if after.needs_you() && before != after {
        Some(News::NeedsYou)
    } else if after == Activity::Ready && before == Activity::Working {
        Some(News::Finished)
    } else {
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Pull {
    None,
    Finished,
    NeedsYou,
}

/// Where Command-J goes: the next session that is blocked, and only when none is, the next that
/// finished unseen. Goes round in board order from the current one so repeated presses visit all.
pub fn next_to_visit(pulls: &[Pull], current: Option<usize>) -> Option<usize> {
    let count = pulls.len();
    let start = current.map_or(0, |index| index + 1);
    [Pull::NeedsYou, Pull::Finished].into_iter().find_map(|wanted| {
        (0..count)
            .map(|step| (start + step) % count)
            .find(|index| Some(*index) != current && pulls[*index] == wanted)
    })
}

pub fn state_words(activity: Activity, unseen: bool, minutes: Option<u64>) -> String {
    let lasting = |words: &str| match minutes {
        None | Some(0) => words.to_string(),
        Some(m @ 1..=59) => format!("{words} for {m} min"),
        Some(m @ 60..=1439) => format!("{words} for {} h", m / 60),
        Some(m) => format!("{words} for {} d", m / 1440),
    };
    match activity {
        Activity::NeedsOk => "Needs your OK".into(),
        Activity::NeedsAnswer => "Has a question".into(),
        Activity::Working => lasting("Working"),
        Activity::Ready if unseen => "Finished".into(),
        Activity::Ready => "Ready".into(),
    }
}

/// The one line beside the bellhop. It names the session when there is one to go to.
pub fn summary(needing: &[&str], finished: &[&str], working: usize, ready: usize) -> String {
    match (needing, finished, working) {
        ([one], ..) => format!("{one} needs you"),
        ([_, _, ..], ..) => format!("{} sessions need you", needing.len()),
        ([], [one], _) => format!("{one} finished"),
        ([], [_, _, ..], _) => format!("{} sessions finished", finished.len()),
        ([], [], 1) => "1 session working".into(),
        ([], [], 2..) => format!("{working} sessions working"),
        ([], [], 0) if ready > 0 => "All quiet".into(),
        _ => "Nothing running".into(),
    }
}

/// How far a struck bell leans, in radians. It dies away the way a sprung bell does.
pub fn swing(seconds: f32) -> Option<f32> {
    const LASTS: f32 = 5.0;
    (0.0..LASTS)
        .contains(&seconds)
        .then(|| 0.42 * (-seconds / 1.3).exp() * (seconds * std::f32::consts::TAU * 1.7).sin())
}

/// Every word typed has to appear somewhere, in any order.
pub fn matches(query: &str, text: &str) -> bool {
    let text = text.to_lowercase();
    query.to_lowercase().split_whitespace().all(|word| text.contains(word))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_look_is_never_news() {
        assert_eq!(news(None, Activity::NeedsOk), None);
        assert_eq!(news(None, Activity::Ready), None);
    }

    #[test]
    fn blocking_and_finishing_are_news_and_nothing_else_is() {
        assert_eq!(news(Some(Activity::Working), Activity::NeedsOk), Some(News::NeedsYou));
        assert_eq!(news(Some(Activity::NeedsOk), Activity::NeedsOk), None);
        assert_eq!(news(Some(Activity::Working), Activity::Ready), Some(News::Finished));
        assert_eq!(news(Some(Activity::Ready), Activity::Working), None);
        assert_eq!(news(Some(Activity::NeedsOk), Activity::Ready), None);
    }

    #[test]
    fn blocked_sessions_come_before_finished_ones() {
        let pulls = [Pull::Finished, Pull::None, Pull::NeedsYou, Pull::NeedsYou];
        assert_eq!(next_to_visit(&pulls, Some(1)), Some(2));
        assert_eq!(next_to_visit(&pulls, Some(2)), Some(3));
        assert_eq!(next_to_visit(&pulls, Some(3)), Some(2));
        assert_eq!(next_to_visit(&[Pull::Finished, Pull::None], Some(1)), Some(0));
    }

    #[test]
    fn nowhere_to_go_stays_put() {
        assert_eq!(next_to_visit(&[], None), None);
        assert_eq!(next_to_visit(&[Pull::None], Some(0)), None);
        assert_eq!(next_to_visit(&[Pull::NeedsYou], Some(0)), None);
        assert_eq!(next_to_visit(&[Pull::NeedsYou], None), Some(0));
    }

    #[test]
    fn the_summary_puts_the_blocked_first() {
        assert_eq!(summary(&["orchard"], &["Beacon"], 2, 0), "orchard needs you");
        assert_eq!(summary(&["a", "b"], &[], 0, 0), "2 sessions need you");
        assert_eq!(summary(&[], &["Beacon"], 1, 0), "Beacon finished");
        assert_eq!(summary(&[], &[], 1, 3), "1 session working");
        assert_eq!(summary(&[], &[], 0, 1), "All quiet");
        assert_eq!(summary(&[], &[], 0, 0), "Nothing running");
    }

    #[test]
    fn durations_read_naturally() {
        assert_eq!(state_words(Activity::Working, false, Some(0)), "Working");
        assert_eq!(state_words(Activity::Working, false, Some(4)), "Working for 4 min");
        assert_eq!(state_words(Activity::Working, false, Some(125)), "Working for 2 h");
        assert_eq!(state_words(Activity::Ready, true, Some(4)), "Finished");
    }

    #[test]
    fn a_bell_settles() {
        assert_eq!(swing(-0.1), None);
        assert_eq!(swing(5.0), None);
        let early = (0..60).map(|i| swing(i as f32 / 60.0).unwrap().abs()).fold(0.0, f32::max);
        let late = (0..60).map(|i| swing(3.9 + i as f32 / 60.0).unwrap().abs()).fold(0.0, f32::max);
        assert!(early > 0.3 && late < 0.03, "{early} {late}");
    }

    #[test]
    fn search_ignores_order_and_case() {
        assert!(matches("beacon fix", "Fix the login ~/Desktop/Beacon"));
        assert!(matches("", "anything"));
        assert!(!matches("beacon orchard", "Beacon"));
    }
}

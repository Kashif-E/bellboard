//! Plain words: the first sentence of a reply, what is being done now, and errors a person can act on.

/// Cut at the end of a word so that at most `most` letters are left, the "…" included.
pub fn cut(text: &str, most: usize) -> String {
    if text.chars().count() <= most {
        return text.to_string();
    }
    let kept: String = text.chars().take(most.saturating_sub(1)).collect();
    let whole = match text.chars().nth(most.saturating_sub(1)) {
        Some(next) if next.is_whitespace() => kept.as_str(),
        _ => match kept.rfind(char::is_whitespace) {
            Some(end) => &kept[..end],
            // One endless word, such as a path.
            None => &kept,
        },
    };
    format!("{}…", whole.trim_end_matches(|c: char| c.is_whitespace() || ",;:.".contains(c)))
}

/// The start of a reply without its markdown: `count` sentences, at most `most` letters.
pub fn opening(markdown: &str, count: usize, most: usize) -> String {
    let text = plain(markdown);
    let mut found: Vec<&str> = Vec::new();
    for paragraph in text.lines() {
        let mut rest = paragraph;
        while !rest.is_empty() && found.len() < count {
            let end = sentence_end(rest);
            found.push(rest[..end].trim());
            rest = rest[end..].trim_start();
        }
        if found.len() == count {
            break;
        }
    }
    cut(&found.join(" "), most)
}

/// What a session row says when Claude is done: one sentence, without its full stop.
pub fn headline(markdown: &str) -> String {
    let line = opening(markdown, 1, usize::MAX);
    cut(line.strip_suffix(['.', ':']).unwrap_or(&line), 80)
}

fn sentence_end(text: &str) -> usize {
    let mut chars = text.char_indices().peekable();
    while let Some((at, c)) = chars.next() {
        if !".!?…".contains(c) {
            continue;
        }
        let mut end = at + c.len_utf8();
        while let Some((next, closer)) = chars.peek().copied().filter(|(_, c)| ".!?…)\"”’'".contains(*c)) {
            end = next + closer.len_utf8();
            chars.next();
        }
        let after = &text[end..];
        let ends = after.is_empty() || after.starts_with(char::is_whitespace);
        let short = ["e.g.", "i.e.", "etc.", "vs.", "Mr.", "Mrs.", "Dr.", "approx.", "No."];
        let abbreviated = short
            .iter()
            .any(|word| text[..end].strip_suffix(word).is_some_and(|before| !before.ends_with(char::is_alphanumeric)));
        if ends && !abbreviated && !after.trim_start().starts_with(char::is_lowercase) {
            return end;
        }
    }
    text.len()
}

/// Reads markdown aloud: one line for each paragraph, heading or point; code and tables left out.
fn plain(markdown: &str) -> String {
    let mut lines: Vec<String> = Vec::new();
    let (mut in_code, mut joins) = (false, false);
    for line in markdown.lines() {
        let line = line.trim();
        if line.starts_with("```") || line.starts_with("~~~") {
            in_code = !in_code;
            joins = false;
            continue;
        }
        let rule = line.len() >= 3 && line.chars().all(|c| "-*_= ".contains(c));
        if in_code || line.is_empty() || line.starts_with('|') || rule {
            joins = false;
            continue;
        }
        let (starts, words) = unmarked(line);
        let words = inline(words);
        if words.is_empty() {
            continue;
        }
        match lines.last_mut().filter(|_| joins && !starts) {
            Some(last) => {
                last.push(' ');
                last.push_str(&words);
            }
            None => lines.push(words),
        }
        joins = !line.starts_with('#');
    }
    lines.join("\n")
}

/// A line without its heading, quote or list mark, and whether it had one.
fn unmarked(line: &str) -> (bool, &str) {
    let heading = line.trim_start_matches('#');
    if heading.len() < line.len() && heading.starts_with(' ') {
        return (true, heading.trim());
    }
    if let Some(rest) = ["- ", "* ", "+ ", "> "].iter().find_map(|mark| line.strip_prefix(mark)) {
        return (true, rest.trim());
    }
    let digits = line.trim_start_matches(|c: char| c.is_ascii_digit());
    if digits.len() < line.len()
        && let Some(rest) = digits.strip_prefix(". ").or(digits.strip_prefix(") "))
    {
        return (true, rest.trim());
    }
    (false, line)
}

fn inline(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(c) = rest.chars().next() {
        if rest.starts_with('[')
            && let Some(middle) = rest.find("](")
            && let Some(end) = rest[middle..].find(')')
            && !rest[1..middle].contains('[')
        {
            out.push_str(&rest[1..middle]);
            rest = &rest[middle + end + 1..];
            continue;
        }
        let word_before = out.ends_with(char::is_alphanumeric);
        let word_after = rest[c.len_utf8()..].starts_with(char::is_alphanumeric);
        let mark = match c {
            '`' => true,
            '*' => word_before || word_after || rest.starts_with("**") || out.ends_with(['.', '!', '?', ')', '”', '"']),
            // snake_case keeps its underscores.
            '_' => word_before != word_after,
            _ => false,
        };
        if !mark {
            out.push(c);
        }
        rest = &rest[c.len_utf8()..];
    }
    out.trim().to_string()
}

/// The first letter large, the rest as it is.
pub fn capital(text: &str) -> String {
    let mut chars = text.trim().chars();
    chars.next().map(|first| first.to_uppercase().chain(chars).collect()).unwrap_or_default()
}

/// Words Claude starts its descriptions with. Anything else is left alone: "Git status" is not "Gitting status".
const VERBS: &str = " add analyze apply archive ask build bump call change check clean clear clone close collect combine \
    commit compare compile compute confirm convert copy count create delete deploy detect diff display download dump \
    edit enable ensure examine execute explore export extract fetch filter find fix format generate get grep identify \
    import initialize inspect install investigate kill launch lint list load locate look make measure merge migrate \
    monitor move open parse patch ping prepare print probe publish pull push query read rebuild regenerate remove \
    rename render replace reproduce request reset resolve restart restore revert review rewrite run save scan search \
    see send serve set show sleep sort split start stash stop summarize switch sync test touch track train trigger try \
    undo uninstall unpack unzip update upgrade upload use validate verify view wait watch wipe write ";
const DOUBLED: &str = " commit cut get grep plan put reset run scan set split stop submit trim unzip zip ";

/// "Run every test" is "Running every test" while it lasts.
pub fn doing(description: &str) -> String {
    let (first, rest) = description.trim().split_once(' ').unwrap_or((description.trim(), ""));
    let verb = first.to_lowercase();
    if verb.is_empty() || !VERBS.contains(&format!(" {verb} ")) {
        return capital(description);
    }
    let stem = if DOUBLED.contains(&format!(" {verb} ")) {
        format!("{verb}{}", &verb[verb.len() - 1..])
    } else if verb.ends_with('e') && !verb.ends_with("ee") {
        verb[..verb.len() - 1].to_string()
    } else {
        verb
    };
    capital(&format!("{stem}ing {rest}"))
}

/// `mcp__prism__query_metric` is "Query metric", `NotebookEdit` is "Notebook edit".
pub fn tool_name(name: &str) -> String {
    let own = name.strip_prefix("mcp__").and_then(|rest| rest.split_once("__")).map_or(name, |(_, own)| own);
    let mut words = String::new();
    let mut before = ' ';
    for c in own.chars() {
        let c = if "_-.".contains(c) { ' ' } else { c };
        if c.is_uppercase() && before.is_lowercase() {
            words.push(' ');
        }
        if !(c == ' ' && words.ends_with(' ')) {
            words.push(c);
        }
        before = c;
    }
    let shouted = |word: &str| word.len() > 1 && word.chars().all(|c| c.is_uppercase() || c.is_numeric());
    let words: Vec<String> =
        words.split_whitespace().map(|word| if shouted(word) { word.into() } else { word.to_lowercase() }).collect();
    capital(&words.join(" "))
}

pub fn count(n: usize, one: &str, many: &str) -> String {
    if n == 1 { format!("1 {one}") } else { format!("{n} {many}") }
}

/// Output as it would have looked: no colour codes, and of a progress bar only its last state.
pub fn output(text: &str) -> Vec<String> {
    let mut clean = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\u{1b}' {
            if c == '\n' || c == '\r' || c == '\t' || !c.is_control() {
                clean.push(c);
            }
            continue;
        }
        match chars.next() {
            Some('[') => while chars.next().is_some_and(|c| !('@'..='~').contains(&c)) {},
            Some(']') => {
                while let Some(c) = chars.next() {
                    if c == '\u{7}' || (c == '\u{1b}' && chars.next_if_eq(&'\\').is_some()) {
                        break;
                    }
                }
            }
            _ => {}
        }
    }
    clean
        .lines()
        .map(|line| line.trim_end().rsplit('\r').next().unwrap_or_default().trim_end())
        .map(|line| cut(line, 400))
        .collect()
}

/// An error from Claude or its service, in words that say what to do.
pub fn problem(text: &str) -> String {
    let text = text.trim();
    let low = text.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|word| low.contains(word));
    if has(&["hit your", "limit reached", "usage limit", "out of extra usage"]) {
        let which = ["weekly", "session"].into_iter().find(|kind| low.contains(kind)).unwrap_or("usage");
        let resets = low.find("resets ").map(|at| text[at + 7..].lines().next().unwrap_or("").trim_end_matches('.'));
        let when = resets.map(|when| format!(" It starts again {when}.")).unwrap_or_default();
        return format!("Claude’s {which} limit is used up.{when}");
    }
    if has(&["/login", "invalid api key", "authentication", "oauth token", "not logged in", "401"]) {
        return "Claude is not signed in. Open its own screen and type /login.".into();
    }
    if has(&["credit balance"]) {
        return "The account has no credit left.".into();
    }
    if has(&["overloaded", "529"]) {
        return "Claude is very busy right now. Try again in a minute.".into();
    }
    if has(&["prompt is too long", "context limit", "context window"]) {
        return "This conversation has grown too long. Write /compact to sum it up.".into();
    }
    if has(&["connection error", "fetch failed", "unable to connect", "enotfound", "econnre", "timed out", "network"]) {
        return "Claude could not be reached. Check the internet connection, then write to go on.".into();
    }
    let bare = text.strip_prefix("API Error:").unwrap_or(text).trim();
    match bare.lines().next().filter(|line| !line.is_empty() && !line.starts_with("[ede_diagnostic]")) {
        Some(line) => cut(line, 300),
        None => "Something went wrong on Claude’s side. Write to go on.".into(),
    }
}

pub const NOT_FOUND: &str = "Claude Code was not found. Install it first.";

/// Why the process itself ended, from its exit code and the last it wrote to its error output.
pub fn ended(code: Option<i32>, last_words: &str) -> String {
    let low = last_words.to_lowercase();
    if code == Some(127) || low.contains("command not found: claude") || low.contains("claude: not found") {
        return NOT_FOUND.into();
    }
    if low.contains("/login") || low.contains("invalid api key") {
        return problem(last_words);
    }
    let last = output(last_words).into_iter().rev().find(|line| !line.trim().is_empty());
    match last {
        Some(line) => format!("Claude stopped by itself. Write to go on. It said: “{}”", cut(line.trim(), 200)),
        None => "Claude stopped by itself. Write to go on.".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_sentence_without_its_markdown() {
        assert_eq!(headline("Done. **41** tests passed."), "Done");
        assert_eq!(headline("## Why it is slow\n\nThe list loads twice."), "Why it is slow");
        assert_eq!(
            headline("The `touch never.txt` command was declined, so I didn't run it.  More."),
            "The touch never.txt command was declined, so I didn't run it"
        );
        assert_eq!(
            headline("I changed [Merge.kt](src/Merge.kt), e.g. the snake_case part, in v1.2. Next?"),
            "I changed Merge.kt, e.g. the snake_case part, in v1.2"
        );
        assert_eq!(headline("```\ncode\n```\n- *First* point\n- Second"), "First point");
        assert_eq!(headline("Shall I fix that too?"), "Shall I fix that too?");
        assert_eq!(headline("2 * 3 is 6"), "2 * 3 is 6");
        assert_eq!(headline(""), "");
        assert_eq!(headline("| a | b |\n|---|---|"), "");
    }

    #[test]
    fn a_paragraph_broken_over_lines_is_one_paragraph() {
        assert_eq!(
            opening("One thing\nleads to another. And\nmore. Last.", 2, 220),
            "One thing leads to another. And more."
        );
    }

    #[test]
    fn long_sentences_end_at_a_word() {
        let long = "The timer now remembers when it should end instead of counting down, so locking the phone no longer stops it.";
        let line = headline(long);
        assert_eq!(line, "The timer now remembers when it should end instead of counting down, so locking…");
        assert!(line.chars().count() <= 80);
        assert_eq!(cut("abcdefghij", 5), "abcd…");
        assert_eq!(cut("日本語の文字", 4), "日本語…");
        assert_eq!(cut("one two", 7), "one two");
    }

    #[test]
    fn descriptions_say_what_is_going_on() {
        assert_eq!(doing("Run every test"), "Running every test");
        assert_eq!(doing("create empty file"), "Creating empty file");
        assert_eq!(doing("Install it"), "Installing it");
        assert_eq!(doing("Look around"), "Looking around");
        assert_eq!(doing("See what is there"), "Seeing what is there");
        assert_eq!(doing("Git status"), "Git status");
        assert_eq!(doing("List"), "Listing");
        assert_eq!(doing(""), "");
    }

    #[test]
    fn unknown_tools_read_naturally() {
        assert_eq!(tool_name("mcp__prism__query_metric"), "Query metric");
        assert_eq!(tool_name("mcp__claude_ai_Gmail__search_threads"), "Search threads");
        assert_eq!(tool_name("NotebookEdit"), "Notebook edit");
        assert_eq!(tool_name("LSP"), "LSP");
    }

    #[test]
    fn output_loses_colours_and_old_progress() {
        assert_eq!(output("\u{1b}[31mred\u{1b}[0m\r\n10%\r50%\r100%\nend"), ["red", "100%", "end"]);
        assert_eq!(output("\u{1b}]8;;https://a.b\u{7}link\u{1b}]8;;\u{1b}\\ on"), ["link on"]);
    }

    #[test]
    fn errors_say_what_to_do() {
        assert_eq!(
            problem("You've hit your weekly limit · resets Dec 28 at 9am (Asia/Karachi)"),
            "Claude’s weekly limit is used up. It starts again Dec 28 at 9am (Asia/Karachi)."
        );
        assert_eq!(
            problem("Invalid API key · Please run /login"),
            "Claude is not signed in. Open its own screen and type /login."
        );
        assert_eq!(problem("API Error: Strange thing\nstack"), "Strange thing");
        assert!(problem("[ede_diagnostic] result_type=user").starts_with("Something went wrong"));
        assert_eq!(ended(Some(127), "zsh:1: command not found: claude"), NOT_FOUND);
        assert_eq!(ended(Some(1), ""), "Claude stopped by itself. Write to go on.");
        assert_eq!(
            ended(None, "noise\nout of memory\n\n"),
            "Claude stopped by itself. Write to go on. It said: “out of memory”"
        );
    }
}

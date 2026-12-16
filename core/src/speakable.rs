//! Turning an assistant's written reply into something worth hearing.
//!
//! Replies are written to be scanned: code blocks, tables, paths, links,
//! markdown furniture. Read aloud, all of that is noise. This strips it and
//! keeps the prose, the same rules the macOS voice hook has always used, so a
//! reply sounds the same on every platform.
//!
//! A reply may also carry its own spoken version in an HTML comment —
//! `<!-- say: ... -->` — which a terminal does not render. When it is there,
//! that is what gets said, because no amount of stripping turns fragments into
//! sentences.
//!
//! Kokoro speaks English only, so a German reply is not read out: it would come
//! out as English phonemes over German words. `prepare` says so instead.

use once_cell::sync::Lazy;
use regex::Regex;

/// Longest text spoken for one reply. Long answers are cut at a sentence end;
/// nobody wants to listen to four minutes of an answer they can read.
pub const MAX_CHARS: usize = 700;

/// What is said when a reply is in German.
pub const GERMAN_NOTICE: &str = "That reply is in German, so it's on screen.";

static SAY: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?is)<!--\s*say:\s*(.*?)\s*-->").unwrap());
static COMMENT: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<!--.*?-->").unwrap());
static FENCE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)```.*?```").unwrap());
static TABLE_ROW: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?m)^\s*\|.*$").unwrap());
static LINK: Lazy<Regex> = Lazy::new(|| Regex::new(r"\[([^\]]+)\]\([^)]+\)").unwrap());
static URL: Lazy<Regex> = Lazy::new(|| Regex::new(r"https?://\S+").unwrap());
static INLINE_CODE: Lazy<Regex> = Lazy::new(|| Regex::new(r"`([^`]+)`").unwrap());
static CODE_LIKE: Lazy<Regex> = Lazy::new(|| Regex::new(r"[/\\._@]|^-{1,2}\w").unwrap());
static HEADING: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?m)^#{1,6}\s*").unwrap());
static BULLET: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?m)^\s*[-*+]\s+").unwrap());
static NUMBERED: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?m)^\s*\d+\.\s+").unwrap());
static UNDERSCORE_EMPHASIS: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(^|[^\w])_([^_\n]+)_([^\w]|$)").unwrap());
static SPACES: Lazy<Regex> = Lazy::new(|| Regex::new(r"[ \t]+").unwrap());
static BLANK_LINES: Lazy<Regex> = Lazy::new(|| Regex::new(r"\n{2,}").unwrap());
static DOUBLE_STOP: Lazy<Regex> = Lazy::new(|| Regex::new(r"([.!?:])\s*\.").unwrap());
static WHITESPACE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s{2,}").unwrap());
static WORD: Lazy<Regex> = Lazy::new(|| Regex::new(r"[\p{L}]+").unwrap());

/// What to say for a reply, or `None` when there is nothing worth saying.
pub fn prepare(reply: &str) -> Option<String> {
    let trimmed = reply.trim_matches(|c: char| c.is_whitespace() || c == '\u{200b}' || c == '\u{feff}');
    if trimmed.is_empty() {
        return None;
    }

    let authored = authored_line(trimmed);
    let text = if authored.is_empty() { spoken_form(trimmed) } else { authored };
    if text.is_empty() {
        return None;
    }
    if looks_german(&text) {
        return Some(GERMAN_NOTICE.to_string());
    }
    Some(clip(&text, MAX_CHARS))
}

/// The reply's own spoken version, if it carries one. Several are joined.
pub fn authored_line(text: &str) -> String {
    SAY.captures_iter(text)
        .filter_map(|c| c.get(1))
        .map(|m| m.as_str().trim())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// The reply with everything stripped that is meaningless read aloud.
pub fn spoken_form(text: &str) -> String {
    let text = SAY.replace_all(text, " ");
    let text = COMMENT.replace_all(&text, " ");
    let text = FENCE.replace_all(&text, " ");
    let text = TABLE_ROW.replace_all(&text, "");

    // Links keep their label and lose the address.
    let text = LINK.replace_all(&text, "$1");
    let text = URL.replace_all(&text, "");

    // Inline code is worth hearing only when it is a word rather than a path,
    // a flag or a call: "the popup" survives, "~/Library/foo.json" does not.
    let text = INLINE_CODE.replace_all(&text, |c: &regex::Captures| {
        let inner = &c[1];
        if CODE_LIKE.is_match(inner) { String::new() } else { inner.to_string() }
    });

    let text = HEADING.replace_all(&text, "");
    let text = BULLET.replace_all(&text, "");
    let text = NUMBERED.replace_all(&text, "");
    let text = text.replace("**", "").replace("__", "").replace('*', "");
    let text = UNDERSCORE_EMPHASIS.replace_all(&text, "$1$2$3");

    let text = SPACES.replace_all(&text, " ");
    let text = BLANK_LINES.replace_all(&text, ". ");
    let text = text.replace('\n', ". ");
    let text = DOUBLE_STOP.replace_all(&text, "$1");
    WHITESPACE.replace_all(&text, " ").trim().trim_start_matches(['.', ' ']).to_string()
}

/// Cuts on a sentence end so speech never stops mid-word.
pub fn clip(text: &str, max_chars: usize) -> String {
    if text.chars().count() <= max_chars {
        return text.to_string();
    }
    let clipped: String = text.chars().take(max_chars).collect();
    let cut = [". ", "! ", "? "]
        .iter()
        .filter_map(|end| clipped.rfind(end))
        .max();
    match cut {
        Some(at) if at > clipped.len() / 3 => clipped[..=at].to_string(),
        _ => clipped,
    }
}

/// Splits text into sentences, so the first can play while the next is made.
pub fn sentences(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    let chars: Vec<char> = text.chars().collect();
    for (i, &c) in chars.iter().enumerate() {
        current.push(c);
        let at_end = matches!(c, '.' | '!' | '?' | ';' | ':');
        let next_is_space = chars.get(i + 1).map_or(true, |n| n.is_whitespace());
        if at_end && next_is_space && current.trim().chars().count() > 1 {
            out.push(current.trim().to_string());
            current.clear();
        }
    }
    if !current.trim().is_empty() {
        out.push(current.trim().to_string());
    }
    out
}

/// A cheap guess at whether text is German rather than English: common short
/// words of each language are counted, and German letters tip the balance.
pub fn looks_german(text: &str) -> bool {
    const GERMAN: &[&str] = &[
        "der", "die", "das", "und", "ist", "nicht", "ich", "du", "sie", "mit", "für", "auf",
        "ein", "eine", "einen", "zu", "den", "dem", "sich", "auch", "wir", "noch", "wie",
        "aber", "oder", "wenn", "dann", "jetzt", "schon", "mal", "kann", "wird", "sind",
        "bitte", "hier", "dass", "von", "im", "es", "bei", "nur", "nach",
    ];
    const ENGLISH: &[&str] = &[
        "the", "and", "is", "not", "you", "with", "for", "on", "a", "to", "of", "it", "this",
        "that", "are", "was", "be", "can", "will", "have", "has", "in", "your", "i", "we",
        "they", "or", "if", "then", "now", "just", "here", "from", "at", "by", "only", "after",
    ];

    let mut german = 0usize;
    let mut english = 0usize;
    for word in WORD.find_iter(text) {
        let word = word.as_str().to_lowercase();
        if GERMAN.contains(&word.as_str()) {
            german += 1;
        }
        if ENGLISH.contains(&word.as_str()) {
            english += 1;
        }
        if word.contains(['ä', 'ö', 'ü', 'ß']) {
            german += 1;
        }
    }
    german > english && german >= 2
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn authored_line_wins() {
        let reply = "- **Fix** → done\n\n<!-- say: The fix is in. -->";
        assert_eq!(prepare(reply).as_deref(), Some("The fix is in."));
    }

    #[test]
    fn code_tables_and_urls_are_dropped() {
        let reply = "Here it is.\n\n```rust\nfn main() {}\n```\n\n| a | b |\n|---|---|\n\nSee https://example.com for more.";
        let spoken = prepare(reply).unwrap();
        assert!(!spoken.contains("fn main"));
        assert!(!spoken.contains('|'));
        assert!(!spoken.contains("https"));
        assert!(spoken.starts_with("Here it is."));
    }

    #[test]
    fn inline_code_kept_only_when_it_is_a_word() {
        assert_eq!(spoken_form("Open `the popup` now."), "Open the popup now.");
        assert_eq!(spoken_form("Edit `~/Library/foo.json` now."), "Edit now.");
    }

    #[test]
    fn link_keeps_its_label() {
        assert_eq!(spoken_form("Read [the guide](https://x.y/z) first."), "Read the guide first.");
    }

    #[test]
    fn markdown_furniture_goes() {
        let spoken = spoken_form("## Result\n- **one** thing\n- _two_ things");
        assert_eq!(spoken, "Result. one thing. two things");
    }

    #[test]
    fn german_reply_gets_the_notice() {
        let reply = "Das ist jetzt fertig und die Datei liegt im Ordner.";
        assert_eq!(prepare(reply).as_deref(), Some(GERMAN_NOTICE));
        assert!(!looks_german("The file is in the folder and it is done."));
    }

    #[test]
    fn empty_reply_says_nothing() {
        assert_eq!(prepare("\u{200b}"), None);
        assert_eq!(prepare("```\ncode only\n```"), None);
    }

    #[test]
    fn long_text_is_cut_at_a_sentence() {
        let long = "This is one sentence. ".repeat(60);
        let clipped = clip(long.trim(), MAX_CHARS);
        assert!(clipped.chars().count() <= MAX_CHARS);
        assert!(clipped.ends_with('.'));
    }

    #[test]
    fn sentences_split_on_ends() {
        assert_eq!(
            sentences("One. Two! Three? Version 1.5 works"),
            vec!["One.", "Two!", "Three?", "Version 1.5 works"]
        );
    }
}

//! The transcript pipeline, ported from `TextProcessing.swift`.
//!
//! Every step is a pure string operation: no model, no network, no clock. That
//! is what makes it portable, and it is why the whole pipeline can be tested
//! from a table of strings.
//!
//! The order of the steps is load-bearing and is preserved exactly. So is the
//! reasoning behind several rules that look arbitrary until you know why:
//! see the comments on each, which are carried over from the Swift source
//! because they record decisions that were arrived at the hard way.

use crate::config::{Config, Replacement};
use once_cell::sync::Lazy;
use regex::Regex;
use std::collections::HashMap;
use std::sync::Mutex;

pub const FORCE_LOWERCASE: u32 = 1 << 0;
pub const FORCE_REMOVE_PUNCTUATION: u32 = 1 << 1;

/// A fragment this short is a word being dropped into existing text, not a
/// sentence, so it gets no leading capital and no trailing full stop.
const FRAGMENT_WORD_LIMIT: usize = 2;

/// Fillers that are not real words in any language we dictate in.
const NEUTRAL_FILLERS: &[&str] = &[
    "u+h+", "u+h+m+", "e+r+m+", "ä+h+m*", "ö+h+m*", "h+m+", "m+h+m+",
];

/// English fillers that are ordinary German words — "um" (at/around), "er"
/// (he), "ah". Removing these from German dictation silently eats words, so
/// they only apply when the language is explicitly English.
const ENGLISH_ONLY_FILLERS: &[&str] = &["u+m+", "e+r+", "a+h+"];

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

pub fn process(raw: &str, config: &Config, flags: u32) -> String {
    let mut text = raw.to_string();

    if config.remove_fillers {
        text = remove_fillers(&text, &config.language);
    }
    // Dictionary rules match whole words, case-insensitively.
    text = apply_replacements(&text, &config.dictionary);
    // Snippets expand a cue phrase anywhere it appears, word boundaries or not.
    let (expanded, snippet_fired) = apply_snippets(&text, &config.snippets);
    text = expanded;
    if config.smart_formatting {
        text = apply_formatting(&text, config);
    }

    text = tidy(&text);

    // A fired snippet is literal text the user wrote out by hand. Stripping its
    // capital or its full stop would corrupt an address or a signature, so the
    // short-fragment rule stands down.
    if config.plain_short_fragments && !snippet_fired {
        text = plainify_fragment(&text, word_count(raw));
    }

    if config.remove_punctuation || flags & FORCE_REMOVE_PUNCTUATION != 0 {
        static PUNCT: Lazy<Regex> = Lazy::new(|| Regex::new(r"[.,!?;:]").unwrap());
        static RUNS: Lazy<Regex> = Lazy::new(|| Regex::new(r"[ \t]{2,}").unwrap());
        text = PUNCT.replace_all(&text, "").into_owned();
        text = RUNS.replace_all(&text, " ").into_owned();
    }
    if config.lowercase_output || flags & FORCE_LOWERCASE != 0 {
        text = text.to_lowercase();
    }

    text
}

/// Strips whisper artifacts: bracketed non-speech annotations such as
/// `[BLANK_AUDIO]` or `(wind blowing)`, then collapses the leftover spacing.
/// Runs before `process`, on whisper's raw output.
pub fn clean_transcript(raw: &str) -> String {
    static BRACKETED: Lazy<Regex> =
        Lazy::new(|| Regex::new(r"\[[^\]]*\]|\([^)]*\)").unwrap());
    static SPACES: Lazy<Regex> = Lazy::new(|| Regex::new(r"[ \t]+").unwrap());

    let text = BRACKETED.replace_all(raw, "");
    let text = SPACES.replace_all(&text, " ");
    text.split('\n')
        .map(|line| line.trim_matches(|c: char| c.is_whitespace()))
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

// ---------------------------------------------------------------------------
// Filler removal
// ---------------------------------------------------------------------------

/// Compiling the filler pattern costs more than running it, and the language
/// rarely changes, so the compiled form is kept per language.
static FILLER_CACHE: Lazy<Mutex<HashMap<String, Regex>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

fn filler_regex(language: &str) -> Regex {
    if let Some(found) = FILLER_CACHE.lock().unwrap().get(language) {
        return found.clone();
    }

    let mut alternatives: Vec<&str> = NEUTRAL_FILLERS.to_vec();
    if language == "en" {
        alternatives.extend_from_slice(ENGLISH_ONLY_FILLERS);
    }
    // Only a trailing comma is swallowed. Taking a full stop here is what used
    // to strip the sentence end off "I think so, um."
    let pattern = format!(r"(?i)\b({})\b,?", alternatives.join("|"));
    let regex = Regex::new(&pattern).expect("filler pattern is a literal");
    FILLER_CACHE
        .lock()
        .unwrap()
        .insert(language.to_string(), regex.clone());
    regex
}

fn remove_fillers(text: &str, language: &str) -> String {
    let mut result = filler_regex(language).replace_all(text, "").into_owned();
    // A filler at the very start ("Uh, we should go") leaves the next word
    // lowercased once it is gone.
    if text.chars().next().map_or(false, |c| c.is_uppercase()) {
        result = capitalize_first_letter(&result);
    }
    result
}

fn capitalize_first_letter(text: &str) -> String {
    let Some((index, letter)) = text.char_indices().find(|(_, c)| c.is_alphabetic()) else {
        return text.to_string();
    };
    if !letter.is_lowercase() {
        return text.to_string();
    }
    let mut result = String::with_capacity(text.len());
    result.push_str(&text[..index]);
    result.extend(letter.to_uppercase());
    result.push_str(&text[index + letter.len_utf8()..]);
    result
}

// ---------------------------------------------------------------------------
// Dictionary and snippets
// ---------------------------------------------------------------------------

fn apply_replacements(text: &str, rules: &[Replacement]) -> String {
    let mut result = text.to_string();
    for rule in rules.iter().filter(|r| !r.from.is_empty()) {
        let pattern = format!(r"(?i)\b{}\b", regex::escape(&rule.from));
        let Ok(re) = Regex::new(&pattern) else { continue };
        // A closure keeps the replacement literal: a user rule containing `$1`
        // must insert those characters, not a capture group.
        result = re
            .replace_all(&result, |_: &regex::Captures| rule.to.clone())
            .into_owned();
    }
    result
}

/// Returns the expanded text, and whether any cue actually matched.
///
/// Two passes per snippet. The first matches only when the cue is the entire
/// utterance, and swallows the full stop whisper puts on the end of everything
/// it hears — so "AI email." inserts an address with nothing hanging off it.
/// The second pass handles the cue inside a sentence, where the full stop
/// belongs to the sentence and must survive: "Send it to my address." keeps it.
fn apply_snippets(text: &str, snippets: &[Replacement]) -> (String, bool) {
    let mut result = text.to_string();
    let mut fired = false;

    for snippet in snippets.iter().filter(|s| !s.from.is_empty()) {
        let cue = regex::escape(&snippet.from);

        let trailing = format!(r"(?i)^[ \t]*{}\.?[ \t]*$", cue);
        if let Ok(re) = Regex::new(&trailing) {
            if re.is_match(&result) {
                result = re
                    .replace_all(&result, |_: &regex::Captures| snippet.to.clone())
                    .into_owned();
                fired = true;
            }
        }

        let anywhere = format!("(?i){}", cue);
        if let Ok(re) = Regex::new(&anywhere) {
            if re.is_match(&result) {
                result = re
                    .replace_all(&result, |_: &regex::Captures| snippet.to.clone())
                    .into_owned();
                fired = true;
            }
        }
    }

    (result, fired)
}

// ---------------------------------------------------------------------------
// Smart formatting: spoken words that become structure
// ---------------------------------------------------------------------------

const NUMBER_WORDS: &[(&str, u32)] = &[
    ("one", 1), ("two", 2), ("three", 3), ("four", 4), ("five", 5),
    ("six", 6), ("seven", 7), ("eight", 8), ("nine", 9), ("ten", 10),
];

fn apply_formatting(text: &str, config: &Config) -> String {
    let mut t = text.to_string();

    // "enter" is the paragraph break and is spoken far more often as a command
    // than written as prose, so it stays unconditional. The cost is that
    // "I will enter the building" splits in two; switching smart formatting off
    // is the escape hatch.
    if config.is_command_enabled("enter") {
        t = replace_phrase(&t, "enter", "\n\n");
    }
    if config.is_command_enabled("newParagraph") {
        t = replace_phrase(&t, "new paragraph", "\n\n");
    }
    if config.is_command_enabled("newLine") {
        t = replace_phrase(&t, "new line", "\n");
    }
    if config.is_command_enabled("numberedList") {
        t = apply_numbered_list(&t);
    }
    if config.is_command_enabled("bullets") {
        t = apply_bullets(&t);
    }
    t
}

fn replace_phrase(text: &str, phrase: &str, replacement: &str) -> String {
    let pattern = format!(r"(?i)\s*\b{}\b[,.]?\s*", regex::escape(phrase));
    let Ok(re) = Regex::new(&pattern) else {
        return text.to_string();
    };
    re.replace_all(text, |_: &regex::Captures| replacement.to_string())
        .into_owned()
}

/// "Number one … number two …" becomes a numbered list, but only when there
/// are at least two cues. Position and ordering gates were tried and removed:
/// they broke lists dictated mid-sentence, which is how they are actually
/// spoken.
fn apply_numbered_list(text: &str) -> String {
    static LIST: Lazy<Regex> = Lazy::new(|| {
        let words: Vec<&str> = NUMBER_WORDS.iter().map(|(w, _)| *w).collect();
        Regex::new(&format!(r"(?i)\bnumber (\d+|{})\b[,.]?", words.join("|"))).unwrap()
    });

    let matches: Vec<_> = LIST.captures_iter(text).collect();
    if matches.len() < 2 {
        return text.to_string();
    }

    let mut out = String::with_capacity(text.len() + matches.len() * 4);
    let mut last = 0usize;
    for caps in matches {
        let whole = caps.get(0).unwrap();
        let token = caps.get(1).unwrap().as_str().to_lowercase();
        let value = token.parse::<u32>().unwrap_or_else(|_| {
            NUMBER_WORDS
                .iter()
                .find(|(w, _)| *w == token)
                .map(|(_, v)| *v)
                .unwrap_or(0)
        });
        out.push_str(&text[last..whole.start()]);
        out.push_str(&format!("\n{}. ", value));
        last = whole.end();
    }
    out.push_str(&text[last..]);
    out
}

fn apply_bullets(text: &str) -> String {
    static CUE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?i)bullet point").unwrap());
    if !CUE.is_match(text) {
        return text.to_string();
    }
    replace_phrase(text, "bullet point", "\n- ")
}

// ---------------------------------------------------------------------------
// Short fragments
// ---------------------------------------------------------------------------

/// One or two words dictated into the middle of existing text. Whisper always
/// returns them as a sentence — "Test." — which then has to be hand-fixed.
fn plainify_fragment(text: &str, spoken_words: usize) -> String {
    if text.contains('\n') {
        return text.to_string();
    }
    // Judge what was actually said, not what survived filler removal —
    // otherwise "That works, uh." shrinks to two words and loses its stop.
    if spoken_words > FRAGMENT_WORD_LIMIT {
        return text.to_string();
    }
    let words: Vec<&str> = text.split(' ').filter(|w| !w.is_empty()).collect();
    if words.is_empty() || words.len() > FRAGMENT_WORD_LIMIT {
        return text.to_string();
    }

    // Only a full stop is stripped. Whisper ends every utterance with one, so it
    // carries no intent — but "?" and "!" it writes only when it heard the
    // intonation, so those mark a complete utterance and are left alone.
    let Some(body) = text.strip_suffix('.') else {
        return text.to_string();
    };
    if body.contains(['.', '!', '?']) {
        return text.to_string();
    }

    let mut result = body.to_string();
    // Leave acronyms and names that are already mixed case ("NASA", "iPhone").
    if result.chars().next().map_or(false, |c| c.is_uppercase()) {
        let first_word = result.split(' ').next().unwrap_or(&result).to_string();
        if !first_word.chars().skip(1).any(|c| c.is_uppercase()) {
            let mut chars = result.chars();
            let first = chars.next().unwrap();
            result = first.to_lowercase().collect::<String>() + chars.as_str();
        }
    }
    // A fragment is being dropped into the middle of a sentence, so it needs the
    // space that would otherwise be typed by hand straight afterwards.
    result.push(' ');
    result
}

fn word_count(text: &str) -> usize {
    text.split(|c| c == ' ' || c == '\n' || c == '\t')
        .filter(|w| !w.is_empty())
        .count()
}

// ---------------------------------------------------------------------------
// Tidy
// ---------------------------------------------------------------------------

fn tidy(text: &str) -> String {
    static SPACE_RUNS: Lazy<Regex> = Lazy::new(|| Regex::new(r"[ \t]{2,}").unwrap());
    static AROUND_NEWLINE: Lazy<Regex> = Lazy::new(|| Regex::new(r" *\n *").unwrap());
    static MANY_NEWLINES: Lazy<Regex> = Lazy::new(|| Regex::new(r"\n{3,}").unwrap());
    static ORPHAN_COMMA: Lazy<Regex> = Lazy::new(|| Regex::new(r",(\s*[,.!?;:])").unwrap());
    static SPACE_BEFORE_PUNCT: Lazy<Regex> = Lazy::new(|| Regex::new(r" +([,.!?;:])").unwrap());
    static LEADING_COMMA: Lazy<Regex> = Lazy::new(|| Regex::new(r"^[ \t]*,[ \t]*").unwrap());

    let t = SPACE_RUNS.replace_all(text, " ");
    let t = AROUND_NEWLINE.replace_all(&t, "\n");
    let t = MANY_NEWLINES.replace_all(&t, "\n\n");
    // A comma orphaned by filler removal, now sitting before the real sentence
    // punctuation: "I think so, ." becomes "I think so."
    let t = ORPHAN_COMMA.replace_all(&t, "${1}");
    let t = SPACE_BEFORE_PUNCT.replace_all(&t, "${1}");
    // Leading comma left where a filler opened the sentence. Deliberately does
    // not touch newlines — a spoken "new line" at the very start must survive.
    let t = LEADING_COMMA.replace_all(&t, "");
    // Trim only spaces and tabs, so a leading or trailing newline from a spoken
    // "new line" survives.
    t.trim_matches(|c| c == ' ' || c == '\t').to_string()
}

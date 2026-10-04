//! Spoken phrases that mean something other than their words, ported from
//! `ConversationController.swift`.
//!
//! Conversation mode transcribes a short rolling window while you are still
//! talking, purely so it can watch for these. Whisper punctuates that window
//! inconsistently, so matching is done on letters only.
//!
//! Some phrases act the moment they are heard. Others must wait for silence,
//! because they are ordinary words and only count as a command when nothing
//! follows them. That distinction is returned rather than decided here: the
//! core has no microphone, so the host applies the silence test.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Command {
    None = 0,
    /// Finish the dictation and submit it.
    Send = 1,
    /// Throw away what was said.
    Discard = 2,
    /// Leave conversation mode altogether.
    Exit = 3,
    /// Finish the dictation but put the text on screen instead of sending it.
    Review = 4,
    /// Reopen the microphone and add to text already on screen.
    Resume = 5,
}

/// A command, plus how long the room must have been quiet for it to count.
/// Zero means act immediately.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Detection {
    pub command: Command,
    pub silence_seconds: f64,
}

impl Detection {
    const NONE: Detection = Detection { command: Command::None, silence_seconds: 0.0 };

    fn now(command: Command) -> Detection {
        Detection { command, silence_seconds: 0.0 }
    }

    fn after(command: Command, silence_seconds: f64) -> Detection {
        Detection { command, silence_seconds }
    }
}

/// Ends a dictation and sends it. Matched anywhere in the window, because none
/// of these occurs in ordinary speech by accident.
pub const SEND_PHRASES: &[&str] = &[
    "stop dictation",
    "stop diction",
    "end dictation",
    "dictation end",
];

pub const DISCARD_PHRASES: &[&str] = &["scratch that", "forget that", "cancel dictation"];

/// Leaves conversation mode rather than ending one dictation.
pub const EXIT_PHRASES: &[&str] = &["stop conversation", "conversation stop", "end conversation"];

/// "send" is an ordinary word, so it counts only as the last thing said.
pub const TRAILING_SEND_PHRASES: &[&str] = &["send", "send it", "send that"];

/// Said while reading the text back, to go on dictating.
pub const RESUME_PHRASES: &[&str] = &["continue", "keep going", "carry on", "add to that"];

/// Bare "stop" ends the dictation but does not submit: the text goes on screen
/// to be read first.
pub const REVIEW_WORD: &str = "stop";

/// How long the room must stay quiet after "stop" before it counts. Longer than
/// the send rule, so it is not caught mid-sentence.
pub const STOP_SILENCE_SECONDS: f64 = 1.0;

/// Lowercased, letters and whitespace only, trimmed. Whisper's punctuation in a
/// rolling window is not dependable enough to match against.
pub fn normalize(text: &str) -> String {
    text.to_lowercase()
        .chars()
        .filter(|c| c.is_alphabetic() || c.is_whitespace())
        .collect::<String>()
        .trim()
        .to_string()
}

/// True when the window ends on `word` — said last, not in passing.
pub fn ends_with_word(letters: &str, word: &str) -> bool {
    letters.split_whitespace().last() == Some(word)
}

/// True when the window ends on "send", including "send it" and "send that",
/// which also read as finished.
pub fn ends_with_send(letters: &str) -> bool {
    let words: Vec<&str> = letters.split_whitespace().collect();
    let Some(last) = words.last() else { return false };
    if *last == "send" {
        return true;
    }
    words.len() >= 2 && words[words.len() - 2] == "send" && (*last == "it" || *last == "that")
}

/// Decides what a rolling window means.
///
/// `reviewing` changes the answer entirely: with the text already on screen the
/// only things left to hear are the word that submits it and the word that
/// reopens the microphone. Nothing else applies, and neither needs silence —
/// the text is visible, so acting on it immediately is safe.
pub fn detect(window: &str, reviewing: bool) -> Detection {
    let letters = normalize(window);
    if letters.is_empty() {
        return Detection::NONE;
    }

    // Leaving the mode is tested first, so "stop conversation" never reads as
    // the "stop" that merely asks for a review.
    if EXIT_PHRASES.iter().any(|p| letters.contains(p)) {
        return Detection::now(Command::Exit);
    }

    if reviewing {
        if RESUME_PHRASES.iter().any(|p| letters.contains(p)) {
            return Detection::now(Command::Resume);
        }
        if ends_with_send(&letters) {
            return Detection::now(Command::Send);
        }
        return Detection::NONE;
    }

    if DISCARD_PHRASES.iter().any(|p| letters.contains(p)) {
        return Detection::now(Command::Discard);
    }
    if SEND_PHRASES.iter().any(|p| letters.contains(p)) {
        return Detection::now(Command::Send);
    }
    // "send" only ends a dictation once the speaker has actually stopped after
    // it. Without the silence rule, "send me the file" submits on the word
    // itself, because it is the last thing in the window so far.
    if ends_with_send(&letters) {
        return Detection::after(Command::Send, crate::audio::TAIL_SECONDS);
    }
    if ends_with_word(&letters, REVIEW_WORD) {
        return Detection::after(Command::Review, STOP_SILENCE_SECONDS);
    }
    Detection::NONE
}

/// Whisper hears the command phrase too, so it has to come back off the text
/// before it is inserted. Each phrase is removed at its LAST occurrence, which
/// is where a command is said.
pub fn strip_command_phrases(text: &str) -> String {
    let mut out = text.to_string();
    let all = SEND_PHRASES
        .iter()
        .chain(DISCARD_PHRASES)
        .chain(EXIT_PHRASES)
        .chain(TRAILING_SEND_PHRASES);

    for phrase in all {
        if let Some(start) = rfind_ignoring_case(&out, phrase) {
            out.replace_range(start..start + phrase.len(), "");
        }
    }
    out.trim()
        .trim_matches(|c| c == ',' || c == '.' || c == ';' || c == ':' || c == ' ')
        .to_string()
}

/// Removes a command word from the END only, so an ordinary use of the same
/// word earlier in the sentence survives.
pub fn strip_trailing_word(text: &str, word: &str) -> String {
    let punctuation = |c: char| ".,!?;: ".contains(c);
    let trimmed = text.trim_matches(punctuation);
    if !trimmed.to_lowercase().ends_with(word) {
        return text.to_string();
    }
    let cut = &trimmed[..trimmed.len() - word.len()];
    // Only strip when the word really is its own word.
    if !cut.is_empty() && !cut.ends_with(' ') {
        return text.to_string();
    }
    cut.trim_matches(punctuation).to_string()
}

/// Case-insensitive search for the last occurrence. Only the ASCII command
/// phrases are ever searched for, but the haystack is arbitrary transcribed
/// text, so the offsets have to survive characters that change width when
/// lowercased.
fn rfind_ignoring_case(haystack: &str, needle: &str) -> Option<usize> {
    let lowered = haystack.to_lowercase();
    if lowered.len() == haystack.len() {
        return lowered.rfind(&needle.to_lowercase());
    }
    (0..=haystack.len().saturating_sub(needle.len()))
        .rev()
        .find(|&i| {
            haystack.is_char_boundary(i)
                && haystack.is_char_boundary(i + needle.len())
                && haystack[i..i + needle.len()].eq_ignore_ascii_case(needle)
        })
}

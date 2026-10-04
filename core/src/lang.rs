//! Which languages this app will transcribe in, and what to do when whisper
//! picks something else.
//!
//! Whisper's auto-detect ranges over ninety-nine languages. VoiceOS is dictated
//! in two. The difference matters more than it looks: whisper does not merely
//! label the audio with the language it picked, it decodes in that language, so
//! a German sentence detected as Dutch comes back as Dutch-flavoured nonsense
//! rather than as German with a wrong tag. Clamping the detection to the two
//! languages actually spoken is therefore a correctness fix, not a tidy-up.

/// The only two languages dictated in. Anything else whisper reports is a
/// misdetection by definition.
pub const DICTATION_LANGUAGES: &[&str] = &["en", "de"];

/// Codes the settings UI offers. "auto" is detection clamped to the two above.
pub const SELECTABLE_LANGUAGES: &[&str] = &["auto", "en", "de"];

/// Languages close enough to German that a misdetection is far likelier to have
/// been German than English. Everything else falls back to English.
const GERMAN_NEIGHBOURS: &[&str] = &[
    "nl", "af", "da", "sv", "no", "nn", "nb", "is", "fo", "lb", "fy", "yi",
];

pub fn is_dictation_language(code: &str) -> bool {
    DICTATION_LANGUAGES.contains(&code)
}

/// A stored language outside the offered set reads back as "auto", so an old
/// settings file written when more languages were listed cannot strand the app
/// in a language it no longer shows.
pub fn normalize(code: &str) -> &str {
    if SELECTABLE_LANGUAGES.contains(&code) { code } else { "auto" }
}

/// Which of the two to force after whisper detected something else.
pub fn fallback_language(detected: &str) -> &'static str {
    if GERMAN_NEIGHBOURS.contains(&detected) { "de" } else { "en" }
}

/// Reads whisper's own log line: "auto-detected language: de (p = 0.90)".
/// Returned lowercased, or nothing when the line is absent — which is the case
/// whenever whisper was given an explicit language, or run with `--no-prints`.
pub fn detected_language(log: &str) -> Option<String> {
    let marker = "auto-detected language:";
    let start = log.to_lowercase().find(marker)? + marker.len();
    let code: String = log[start..]
        .chars()
        .skip_while(|c| c.is_whitespace())
        .take_while(|c| c.is_ascii_alphabetic())
        .collect();
    if code.len() < 2 || code.len() > 3 {
        return None;
    }
    Some(code.to_lowercase())
}

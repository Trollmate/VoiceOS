//! Portable settings.
//!
//! The Swift app kept these in `UserDefaults`, which does not exist on Windows.
//! They now live in one JSON file the core owns, with the same key names the
//! Swift side used so an existing installation can be migrated by copying
//! values across rather than translating them.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Replacement {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub from: String,
    #[serde(default)]
    pub to: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Config {
    pub remove_fillers: bool,
    pub smart_formatting: bool,
    pub lowercase_output: bool,
    pub remove_punctuation: bool,
    pub plain_short_fragments: bool,
    pub auto_open_on_question: bool,
    /// Return, or a short tap of the dictation key, ends a hands-free
    /// dictation once something has been said, and types the words without
    /// sending them.
    pub return_ends_dictation: bool,
    pub keep_call_audio: bool,
    pub selected_mic_uid: String,
    /// Whisper language code, or "auto". Decides whether the English-only
    /// fillers are stripped, so it is not merely a transcription setting.
    pub language: String,
    pub hotkey: String,
    /// Command ids the user switched off. Absent means on, so a command added
    /// in a later version is enabled by default.
    pub disabled_commands: Vec<String>,
    pub dictionary: Vec<Replacement>,
    pub snippets: Vec<Replacement>,
    /// Every built-in snippet cue that has been offered once, lowercased. It is
    /// remembered by name rather than by a single "seeded" flag so that a cue
    /// added in a later version still arrives, while one the user deleted stays
    /// deleted instead of reappearing on every launch.
    pub seeded_snippet_cues: Vec<String>,
    /// Empty means the optional VoiceClaude bridge is off, which is the default
    /// for everyone except the machine this app was written on.
    pub voice_claude_root: String,
    /// Closing the window leaves the program running and listening, rather than
    /// quitting. A dictation key that stops working because a window was closed
    /// is a bad surprise, so this is on by default. Windows only; the macOS app
    /// lives in the menu bar and has no equivalent question.
    pub keep_running_on_close: bool,

    /// Speech synthesis. Off until the voice has been installed, because
    /// turning it on with nothing to speak with would only produce errors.
    pub speech_enabled: bool,
    pub speech_voice: String,
    /// A multiplier, not a rate. 1.0 is the model's own pace.
    pub speech_speed: f32,
    /// Read each finished dictation back. Useful when you are not looking at
    /// the screen, and tiresome when you are, so it is off by default.
    pub speak_dictation: bool,
    /// Read the words out when a hands-free dictation is held for review. This
    /// is the one that makes the loop usable without looking at anything.
    pub speak_on_review: bool,
    /// Read an assistant's replies aloud when it is connected (Claude Code's
    /// Stop hook). Needs `speech_enabled` as well.
    pub speak_replies: bool,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            remove_fillers: true,
            smart_formatting: true,
            lowercase_output: false,
            remove_punctuation: false,
            plain_short_fragments: true,
            auto_open_on_question: true,
            return_ends_dictation: true,
            keep_call_audio: false,
            selected_mic_uid: String::new(),
            language: "auto".to_string(),
            hotkey: "rightCommand".to_string(),
            disabled_commands: Vec::new(),
            dictionary: Vec::new(),
            snippets: Vec::new(),
            seeded_snippet_cues: Vec::new(),
            voice_claude_root: String::new(),
            keep_running_on_close: true,
            speech_enabled: false,
            speech_voice: "af_heart".to_string(),
            speech_speed: 1.0,
            speak_dictation: false,
            speak_on_review: true,
            speak_replies: true,
        }
    }
}

/// The snippets every installation starts with: the addresses dictated often
/// enough to be worth a spoken cue. Whisper spells the same cue several ways —
/// "e-mail" and "email", digits and spoken numbers, German capitalisation — so
/// each spelling is its own rule rather than a cleverer pattern that would be
/// harder to read and edit.
/// Without the `personal-snippets` feature there are none, which is what a
/// published build ships: the cues are a personal convenience, and the
/// addresses behind them are not something to compile into a public download.
#[cfg(not(feature = "personal-snippets"))]
pub fn default_snippets() -> Vec<Replacement> {
    Vec::new()
}

#[cfg(feature = "personal-snippets")]
pub fn default_snippets() -> Vec<Replacement> {
    const ADDRESSES: &[(&str, &[&str])] = &[
        ("ai.blocksberg@gmail.com",
         &["AI email", "AI e-mail", "AI Mail", "KI E-Mail"]),
        ("vfxjohannes.business@gmail.com",
         &["VFX email", "VFX e-mail", "VFX Mail"]),
        ("privat.blocksberg@gmail.com",
         &["private email", "privat email", "private e-mail", "privat e-mail", "Privat Mail"]),
        ("businessblocksberg@gmail.com",
         &["business email", "business e-mail", "Business Mail"]),
        ("habibiblocksberg69@yahoo.com",
         &["69 email", "69 e-mail", "six nine email", "sixty-nine email", "sixty nine email"]),
        ("habibiblocksberg96@yahoo.com",
         &["96 email", "96 e-mail", "nine six email", "ninety-six email", "ninety six email"]),
    ];

    ADDRESSES
        .iter()
        .flat_map(|(address, cues)| {
            cues.iter().map(move |cue| Replacement {
                id: String::new(),
                from: cue.to_string(),
                to: address.to_string(),
            })
        })
        .collect()
}

impl Config {
    pub fn is_command_enabled(&self, id: &str) -> bool {
        !self.disabled_commands.iter().any(|c| c == id)
    }

    /// The language to hand whisper. A value outside the offered set — written
    /// by an older build that listed more languages — reads back as "auto".
    pub fn effective_language(&self) -> &str {
        crate::lang::normalize(&self.language)
    }

    /// Adds any built-in snippet this configuration has never been offered.
    /// Returns true when something was added, so the caller knows to save.
    pub fn seed_default_snippets(&mut self) -> bool {
        let offered: Vec<String> = self.seeded_snippet_cues.clone();
        let present: Vec<String> = self.snippets.iter().map(|s| s.from.to_lowercase()).collect();

        let additions: Vec<Replacement> = default_snippets()
            .into_iter()
            .filter(|rule| {
                let cue = rule.from.to_lowercase();
                !offered.contains(&cue) && !present.contains(&cue)
            })
            .collect();

        for rule in default_snippets() {
            let cue = rule.from.to_lowercase();
            if !self.seeded_snippet_cues.contains(&cue) {
                self.seeded_snippet_cues.push(cue);
            }
        }

        if additions.is_empty() {
            return false;
        }
        self.snippets.extend(additions);
        true
    }

    /// Loads the settings file, seeding the built-in snippets on the way. A
    /// first run therefore starts with the cues already working rather than
    /// with an empty list nobody knows to fill in.
    pub fn load(path: &Path) -> Config {
        let mut config = match std::fs::read_to_string(path) {
            Ok(text) => serde_json::from_str(&text).unwrap_or_default(),
            Err(_) => Config::default(),
        };
        config.language = config.effective_language().to_string();
        if config.seed_default_snippets() {
            let _ = config.save(path);
        }
        config
    }

    /// Written to a neighbouring temporary file and renamed into place, so a
    /// crash mid-write cannot leave settings truncated.
    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_string_pretty(self).unwrap_or_default())?;
        std::fs::rename(&tmp, path)
    }
}

/// Where settings and models live, per platform. Both hosts may override by
/// passing explicit directories to `vo_init`, which is what the development
/// builds do so a test run cannot disturb a real installation.
pub fn default_config_dir() -> PathBuf {
    if let Some(dir) = platform_base() {
        return dir;
    }
    PathBuf::from(".")
}

#[cfg(target_os = "macos")]
fn platform_base() -> Option<PathBuf> {
    std::env::var_os("HOME").map(|home| {
        PathBuf::from(home)
            .join("Library")
            .join("Application Support")
            .join("VoiceOS")
    })
}

#[cfg(target_os = "windows")]
fn platform_base() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(|base| PathBuf::from(base).join("VoiceOS"))
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn platform_base() -> Option<PathBuf> {
    std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config").join("VoiceOS"))
}

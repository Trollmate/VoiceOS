//! Where things live, on whichever system this is running.
//!
//! Nothing anywhere else in the program builds a path by hand. If you want to
//! move where settings or models are kept, this is the only file to edit.

use std::path::PathBuf;

/// Settings, history and models all sit under here.
///
/// Windows:  %APPDATA%\VoiceOS
/// macOS:    ~/Library/Application Support/VoiceOS Win
/// Linux:    ~/.config/VoiceOS
///
/// macOS gets a different name on purpose: the Swift app owns the plain one,
/// and a developer running this build on a Mac should not disturb it.
pub fn config_dir() -> PathBuf {
    #[cfg(windows)]
    {
        if let Some(base) = std::env::var_os("APPDATA") {
            return PathBuf::from(base).join("VoiceOS");
        }
    }
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join("VoiceOS Win");
        }
    }
    #[cfg(all(not(windows), not(target_os = "macos")))]
    {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join(".config").join("VoiceOS");
        }
    }
    PathBuf::from(".")
}

pub fn model_dir() -> PathBuf {
    config_dir().join("models")
}

pub fn settings_path() -> PathBuf {
    config_dir().join("settings.json")
}

/// Somewhere to put the temporary audio file a transcription reads.
pub fn scratch_dir() -> PathBuf {
    std::env::temp_dir().join("voiceos")
}

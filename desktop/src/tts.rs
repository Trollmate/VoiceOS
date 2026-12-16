//! The voice lives in the `voiceos-speak` crate, shared with the Windows app's
//! voiceos-speak.exe, so both speak with the same code. This file only keeps
//! the names the rest of this program already uses.

use std::path::Path;

pub use voiceos_speak::engine::{Speech, SpeechState, VOICES};

pub fn model_is_installed(model_dir: &Path) -> bool {
    voiceos_speak::model::is_installed(model_dir)
}

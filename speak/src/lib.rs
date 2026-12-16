//! VoiceOS's voice: an assistant's replies, read aloud on this machine.
//!
//! - `engine`   Kokoro, sentence by sentence, stoppable at once
//! - `model`    the Kokoro files, pinned and checksummed, and fetching them
//! - `protocol` one JSON line over 127.0.0.1, so the hook and the apps can reach it
//! - `hook`     Claude Code's Stop hook: reply in, speech out
//! - `claude`   adding and removing that hook in Claude Code's settings
//!
//! What is worth saying out of a reply is decided in `voiceos_core::speakable`,
//! shared with the macOS app.

pub mod claude;
pub mod engine;
pub mod hook;
pub mod model;
pub mod playback;
pub mod protocol;

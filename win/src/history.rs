//! A record of what was dictated.
//!
//! Only reason this exists: a dictation occasionally lands in the wrong window,
//! or in a field that clears itself, and the words are gone. They are worth
//! keeping for long enough to paste again.
//!
//! One JSON object per line, appended. No database, no index, no schema to
//! migrate. Reading it back means reading the tail of a small text file, which
//! at this size is faster than anything cleverer would be.

use serde::{Deserialize, Serialize};
use std::io::Write;

/// How many entries the interface shows and the file keeps. Old ones are
/// dropped rather than kept forever: this is a safety net, not an archive of
/// everything you have ever said.
const KEEP: usize = 200;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Entry {
    /// Seconds since the epoch. Formatted for display by the interface.
    pub at: u64,
    pub text: String,
}

fn path() -> std::path::PathBuf {
    crate::paths::config_dir().join("history.jsonl")
}

pub fn append(text: &str) {
    if text.trim().is_empty() {
        return;
    }
    let entry = Entry {
        at: std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0),
        text: text.to_string(),
    };
    let Ok(line) = serde_json::to_string(&entry) else { return };

    let path = path();
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(&path) {
        let _ = writeln!(file, "{line}");
    }
}

/// The most recent entries, newest first.
pub fn recent(limit: usize) -> Vec<Entry> {
    let Ok(text) = std::fs::read_to_string(path()) else {
        return Vec::new();
    };
    let mut entries: Vec<Entry> = text
        .lines()
        .filter_map(|line| serde_json::from_str(line).ok())
        .collect();
    entries.reverse();
    entries.truncate(limit);
    entries
}

/// Rewrites the file with only the newest entries. Called after appending, but
/// only once the file has grown well past the limit, so the common case is a
/// plain append and nothing else.
pub fn trim_if_needed() {
    let path = path();
    let Ok(text) = std::fs::read_to_string(&path) else { return };
    let lines: Vec<&str> = text.lines().collect();
    if lines.len() <= KEEP * 2 {
        return;
    }
    let kept = lines[lines.len() - KEEP..].join("\n");
    let temporary = path.with_extension("jsonl.tmp");
    if std::fs::write(&temporary, format!("{kept}\n")).is_ok() {
        let _ = std::fs::rename(&temporary, &path);
    }
}

pub fn clear() {
    let _ = std::fs::remove_file(path());
}

/// "3 minutes ago", and so on. Deliberately vague: the exact second a phrase
/// was dictated has never been useful to anyone.
pub fn describe_age(at: u64) -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(at);
    let seconds = now.saturating_sub(at);
    match seconds {
        0..=59 => "just now".to_string(),
        60..=3599 => format!("{} min ago", seconds / 60),
        3600..=86399 => format!("{} h ago", seconds / 3600),
        _ => format!("{} days ago", seconds / 86400),
    }
}

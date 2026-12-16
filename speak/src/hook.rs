//! The Claude Code `Stop` hook: Claude has finished a reply, so say it.
//!
//! Claude Code runs `voiceos-speak hook` and hands it a JSON blob on stdin.
//! Newer versions put the reply itself in `last_assistant_message`; older ones
//! give only the path to the session transcript, which is then read.
//!
//! The hook never makes Claude Code wait and never fails it: whatever happens,
//! it exits 0 within a few seconds. Exit code 2 would tell Claude Code to keep
//! going, which is the one thing a voice must never do.

use crate::protocol::{self, Command, Source};
use serde_json::Value;
use std::io::Read;
use std::time::{Duration, Instant};

/// How long to wait for the final reply to land in the transcript. The hook
/// can fire before the last message is flushed; reading at once would find the
/// previous reply instead and read that aloud.
const FLUSH_WAIT: Duration = Duration::from_secs(3);

pub fn run(port: u16) -> i32 {
    let mut raw = String::new();
    if std::io::stdin().take(4 * 1024 * 1024).read_to_string(&mut raw).is_err() {
        return 0;
    }
    let Ok(payload) = serde_json::from_str::<Value>(&raw) else {
        return 0;
    };

    let reply = reply_text(&payload);
    if let Some(text) = voiceos_core::speakable::prepare(&reply) {
        // Nobody holding the voice (the app is closed) is not an error.
        let _ = protocol::send(&Command::Speak { text, source: Source::Assistant }, port);
    }
    0
}

/// The final reply of this turn, or an empty string.
pub fn reply_text(payload: &Value) -> String {
    if let Some(given) = payload.get("last_assistant_message").and_then(Value::as_str) {
        if !given.trim().is_empty() {
            return given.trim().to_string();
        }
    }
    let Some(path) = payload.get("transcript_path").and_then(Value::as_str) else {
        return String::new();
    };

    // Wait until the newest text of this turn carries its spoken line, or the
    // deadline passes; a short reply without one ends at the deadline.
    let deadline = Instant::now() + FLUSH_WAIT;
    loop {
        let texts = turn_texts(path);
        let last = texts.last().cloned().unwrap_or_default();
        if !voiceos_core::speakable::authored_line(&last).is_empty() || Instant::now() >= deadline {
            return last;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Assistant text written since the last prompt, oldest first. Never reaches
/// back past the prompt: the previous turn's reply must not be read again.
fn turn_texts(path: &str) -> Vec<String> {
    let Ok(contents) = std::fs::read_to_string(path) else {
        return Vec::new();
    };
    let mut texts = Vec::new();
    for line in contents.lines() {
        // A line still being written does not parse, and is skipped.
        let Ok(event) = serde_json::from_str::<Value>(line.trim()) else { continue };
        if is_prompt(&event) {
            texts.clear();
        } else if role_of(&event) == Some("assistant") {
            let text = text_of(&event);
            if !text.is_empty() {
                texts.push(text);
            }
        }
    }
    texts
}

fn role_of(event: &Value) -> Option<&str> {
    event
        .get("type")
        .and_then(Value::as_str)
        .or_else(|| event.get("message").and_then(|m| m.get("role")).and_then(Value::as_str))
}

/// A message the person typed, as opposed to a tool result or injected context.
fn is_prompt(event: &Value) -> bool {
    if role_of(event) != Some("user") || event.get("isMeta").and_then(Value::as_bool) == Some(true) {
        return false;
    }
    match event.get("message").and_then(|m| m.get("content")) {
        Some(Value::String(s)) => !s.trim().is_empty(),
        Some(Value::Array(blocks)) => {
            let kind = |k: &str| blocks.iter().any(|b| b.get("type").and_then(Value::as_str) == Some(k));
            kind("text") && !kind("tool_result")
        }
        _ => false,
    }
}

fn text_of(event: &Value) -> String {
    match event.get("message").and_then(|m| m.get("content")) {
        Some(Value::String(s)) => s.trim().to_string(),
        Some(Value::Array(blocks)) => blocks
            .iter()
            .filter(|b| b.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|b| b.get("text").and_then(Value::as_str))
            .filter(|t| !t.is_empty())
            .collect::<Vec<_>>()
            .join("\n")
            .trim()
            .to_string(),
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn payload_reply_is_used_directly() {
        let payload: Value = serde_json::json!({"last_assistant_message": " Done. "});
        assert_eq!(reply_text(&payload), "Done.");
    }

    #[test]
    fn transcript_reads_only_this_turn() {
        let dir = std::env::temp_dir().join(format!("voiceos-hook-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("t.jsonl");
        let lines = [
            r#"{"type":"user","message":{"role":"user","content":"first"}}"#,
            r#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Old reply."}]}}"#,
            r#"{"type":"user","message":{"role":"user","content":"second"}}"#,
            r#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"New reply. <!-- say: New. -->"}]}}"#,
        ];
        std::fs::write(&path, lines.join("\n")).unwrap();
        let payload = serde_json::json!({"transcript_path": path.to_string_lossy()});
        assert_eq!(reply_text(&payload), "New reply. <!-- say: New. -->");
        let _ = std::fs::remove_dir_all(dir);
    }
}

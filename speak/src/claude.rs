//! Connecting Claude Code: one entry in its settings file, under `hooks.Stop`.
//!
//! Claude Code reads `~/.claude/settings.json`. Connecting adds a Stop hook that
//! runs `voiceos-speak hook`; disconnecting removes exactly that entry and
//! nothing else. The file is the user's: it is backed up once before the first
//! change, kept in its original key order, and never written at all if it does
//! not parse — a broken file is reported, not overwritten.

use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};

/// What marks our entry. Anything whose command contains this is ours.
const MARKER: &str = "voiceos-speak";

pub fn settings_path() -> PathBuf {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    home.join(".claude").join("settings.json")
}

/// The command Claude Code will run. Forward slashes on Windows too: Claude Code
/// runs hooks through a POSIX shell there, where backslashes are escapes.
pub fn hook_command(program: &Path) -> String {
    let path = program.to_string_lossy().replace('\\', "/");
    format!("\"{path}\" hook")
}

fn is_ours(entry: &Value) -> bool {
    entry
        .get("hooks")
        .and_then(Value::as_array)
        .map(|hooks| {
            hooks.iter().any(|h| h.get("command").and_then(Value::as_str).is_some_and(|c| c.contains(MARKER)))
        })
        .unwrap_or(false)
}

fn load(path: &Path) -> Result<Value, String> {
    match std::fs::read_to_string(path) {
        Ok(text) if text.trim().is_empty() => Ok(Value::Object(Map::new())),
        Ok(text) => serde_json::from_str(&text).map_err(|e| {
            format!("Claude Code's settings file could not be read ({e}), so it was left untouched")
        }),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Value::Object(Map::new())),
        Err(e) => Err(e.to_string()),
    }
}

fn save(path: &Path, settings: &Value) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    // One backup, made before the first change ever, never overwritten later.
    let backup = path.with_extension("json.voiceos-backup");
    if path.is_file() && !backup.exists() {
        std::fs::copy(path, &backup).map_err(|e| e.to_string())?;
    }
    let mut text = serde_json::to_string_pretty(settings).map_err(|e| e.to_string())?;
    text.push('\n');
    // Written beside it and renamed, so a crash cannot leave half a file.
    let partial = path.with_extension("json.voiceos-partial");
    std::fs::write(&partial, text).map_err(|e| e.to_string())?;
    std::fs::rename(&partial, path).map_err(|e| e.to_string())
}

/// The Stop entries without ours.
fn others(settings: &Value) -> Vec<Value> {
    settings
        .get("hooks")
        .and_then(|h| h.get("Stop"))
        .and_then(Value::as_array)
        .map(|entries| entries.iter().filter(|e| !is_ours(e)).cloned().collect())
        .unwrap_or_default()
}

pub fn is_connected() -> bool {
    load(&settings_path())
        .ok()
        .and_then(|s| s.get("hooks")?.get("Stop")?.as_array().cloned())
        .is_some_and(|entries| entries.iter().any(is_ours))
}

/// Adds the hook, replacing any earlier entry of ours (say, from a copy of the
/// program that has since moved).
pub fn connect(program: &Path) -> Result<(), String> {
    connect_at(&settings_path(), program)
}

pub fn disconnect() -> Result<(), String> {
    disconnect_at(&settings_path())
}

fn connect_at(path: &Path, program: &Path) -> Result<(), String> {
    let mut settings = load(path)?;
    let Some(root) = settings.as_object_mut() else {
        return Err("Claude Code's settings file is not a JSON object, so it was left untouched".into());
    };
    let mut stop = others(&Value::Object(root.clone()));
    stop.push(json!({ "hooks": [ { "type": "command", "command": hook_command(program), "timeout": 10 } ] }));

    let hooks = root.entry("hooks").or_insert_with(|| Value::Object(Map::new()));
    let Some(hooks) = hooks.as_object_mut() else {
        return Err("\"hooks\" in Claude Code's settings is not an object, so it was left untouched".into());
    };
    hooks.insert("Stop".into(), Value::Array(stop));
    save(path, &settings)
}

fn disconnect_at(path: &Path) -> Result<(), String> {
    let mut settings = load(path)?;
    let remaining = others(&settings);
    let Some(hooks) = settings.get_mut("hooks").and_then(Value::as_object_mut) else {
        return Ok(());
    };
    if remaining.is_empty() {
        hooks.remove("Stop");
    } else {
        hooks.insert("Stop".into(), Value::Array(remaining));
    }
    save(path, &settings)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("voiceos-claude-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("settings.json")
    }

    #[test]
    fn connect_keeps_other_hooks_and_order() {
        let path = scratch("keep");
        std::fs::write(
            &path,
            r#"{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"other"}]}]},"z":1}"#,
        )
        .unwrap();
        connect_at(&path, Path::new("/opt/voiceos/voiceos-speak")).unwrap();
        connect_at(&path, Path::new("/opt/voiceos/voiceos-speak")).unwrap();

        let text = std::fs::read_to_string(&path).unwrap();
        let settings: Value = serde_json::from_str(&text).unwrap();
        let stop = settings["hooks"]["Stop"].as_array().unwrap();
        assert_eq!(stop.len(), 2, "connecting twice must not add twice");
        assert!(text.find("\"model\"").unwrap() < text.find("\"z\"").unwrap());
        assert!(path.with_extension("json.voiceos-backup").is_file());

        disconnect_at(&path).unwrap();
        let settings: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(settings["hooks"]["Stop"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn broken_file_is_left_alone() {
        let path = scratch("broken");
        std::fs::write(&path, "{ not json").unwrap();
        assert!(connect_at(&path, Path::new("/x/voiceos-speak")).is_err());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "{ not json");
    }

    #[test]
    fn windows_paths_use_forward_slashes() {
        let command = hook_command(Path::new(r"C:\Users\A B\VoiceOS\voiceos-speak.exe"));
        assert_eq!(command, "\"C:/Users/A B/VoiceOS/voiceos-speak.exe\" hook");
    }
}

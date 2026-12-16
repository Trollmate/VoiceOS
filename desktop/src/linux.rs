//! Linux only: starting at login, and the one-time keyboard permission.
//!
//! The dictation key is read from /dev/input and the paste is typed through
//! /dev/uinput. Neither is open to a normal user. `grant-access.sh`, shipped
//! beside this program, installs a udev rule that opens both to whoever is
//! logged in at the machine, and adds the user to the `input` group for
//! systems without logind. It runs as root, so it is started through pkexec,
//! which shows the desktop's own password prompt.
//!
//! A .deb install does the same in its post-install step, so this is only
//! needed for the portable archive.

use std::path::PathBuf;

fn autostart_file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
    Some(base.join("autostart").join("voiceos.desktop"))
}

pub fn starts_at_login() -> bool {
    autostart_file().is_some_and(|f| f.is_file())
}

pub fn set_start_at_login(on: bool) -> Result<(), String> {
    let file = autostart_file().ok_or("no home folder")?;
    if !on {
        return match std::fs::remove_file(&file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.to_string()),
            _ => Ok(()),
        };
    }
    let program = std::env::current_exe().map_err(|e| e.to_string())?;
    if let Some(parent) = file.parent() {
        std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let entry = format!(
        "[Desktop Entry]\nType=Application\nName=VoiceOS\nComment=Hold a key, speak, let go\nExec=\"{}\" --background\nIcon=voiceos\nTerminal=false\nX-GNOME-Autostart-enabled=true\n",
        program.display()
    );
    std::fs::write(&file, entry).map_err(|e| e.to_string())
}

/// Starts the permission script with the desktop's password prompt. Returns
/// at once; the key starts working within a couple of seconds of the script
/// finishing, because the keyboards are re-scanned continually.
pub fn grant_access() -> Result<(), String> {
    let dir = std::env::current_exe().map_err(|e| e.to_string())?.parent().map(PathBuf::from).ok_or("no folder")?;
    let script = dir.join("grant-access.sh");
    if !script.is_file() {
        return Err("grant-access.sh is missing beside VoiceOS. Reinstall VoiceOS.".into());
    }
    let user = std::env::var("USER").unwrap_or_default();
    std::process::Command::new("pkexec")
        .arg("sh")
        .arg(&script)
        .arg(user)
        .spawn()
        .map(|_| ())
        .map_err(|_| format!("Could not ask for the password. Run this in a terminal instead:\nsudo sh \"{}\" $USER", script.display()))
}

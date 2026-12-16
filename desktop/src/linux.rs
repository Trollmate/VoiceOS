//! Linux only: starting at login, and the shortcut under GNOME on Wayland.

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

/// Under GNOME on Wayland, no program may register a shortcut itself; the
/// desktop's own custom shortcuts can run a command, though. This adds one
/// that runs `voiceos --toggle`, through gsettings, exactly as the Keyboard
/// settings page would. No password, no permission.
pub fn setup_gnome_shortcut(shortcut: crate::hotkey::Shortcut) -> Result<(), String> {
    const SCHEMA: &str = "org.gnome.settings-daemon.plugins.media-keys";
    const PATH: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/voiceos/";
    let gsettings = |args: &[&str]| -> Result<String, String> {
        let output = std::process::Command::new("gsettings")
            .args(args)
            .output()
            .map_err(|_| "This is not GNOME. Add the shortcut in your system's keyboard settings: it should run  voiceos --toggle".to_string())?;
        if output.status.success() {
            Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
        } else {
            Err(String::from_utf8_lossy(&output.stderr).trim().to_string())
        }
    };

    let program = std::env::current_exe().map_err(|e| e.to_string())?;
    let list = gsettings(&["get", SCHEMA, "custom-keybindings"])?;
    if !list.contains(PATH) {
        let inner = list.trim_start_matches("@as").trim().trim_start_matches('[').trim_end_matches(']').trim();
        let updated = if inner.is_empty() { format!("['{PATH}']") } else { format!("[{inner}, '{PATH}']") };
        gsettings(&["set", SCHEMA, "custom-keybindings", &updated])?;
    }
    let entry = format!("{SCHEMA}.custom-keybinding:{PATH}");
    gsettings(&["set", &entry, "name", "VoiceOS dictation"])?;
    gsettings(&["set", &entry, "command", &format!("\"{}\" --toggle", program.display())])?;
    gsettings(&["set", &entry, "binding", &shortcut.gtk_accelerator()])?;
    Ok(())
}

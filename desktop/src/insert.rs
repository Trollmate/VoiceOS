//! Putting the finished text into whatever window has focus.
//!
//! There is no polite way to do this on any desktop system: you put the text on
//! the clipboard, send the paste shortcut, and put back whatever was on the
//! clipboard before. The macOS app has always worked this way too.
//!
//! ## Changing it
//!
//! If you would rather type the text character by character — slower, but it
//! leaves the clipboard alone entirely — replace `insert` with a loop of
//! synthetic key events. The rest of the program only calls `insert`.

use anyhow::Result;

/// How long to wait after setting the clipboard before sending the paste, and
/// again before restoring. Too short and the target window pastes the old
/// contents. Raise these if text sometimes arrives stale.
#[cfg(not(target_os = "linux"))]
const SETTLE_MS: u64 = 60;
#[cfg(not(target_os = "linux"))]
const RESTORE_MS: u64 = 180;
// Linux clipboards go through the display server and, under Wayland, a
// clipboard protocol on top: both are slower to settle.
#[cfg(target_os = "linux")]
const SETTLE_MS: u64 = 120;
#[cfg(target_os = "linux")]
const RESTORE_MS: u64 = 400;

pub fn insert(text: &str) -> Result<()> {
    if text.is_empty() {
        return Ok(());
    }

    let mut clipboard = arboard::Clipboard::new()?;
    let previous = clipboard.get_text().ok();

    clipboard.set_text(text.to_string())?;
    // Linux pastes with Shift+Insert, which some terminals take from the
    // selection rather than the clipboard. Setting both covers every app.
    #[cfg(target_os = "linux")]
    {
        use arboard::{LinuxClipboardKind, SetExtLinux};
        let _ = clipboard.set().clipboard(LinuxClipboardKind::Primary).text(text.to_string());
    }
    std::thread::sleep(std::time::Duration::from_millis(SETTLE_MS));

    #[cfg(target_os = "linux")]
    if !platform::can_type() {
        platform::keep_clipboard(clipboard);
        return Err(anyhow::anyhow!("On the clipboard: press Ctrl+V"));
    }

    send_paste();

    // Restoring immediately would race the paste, which reads the clipboard
    // asynchronously in most applications.
    std::thread::sleep(std::time::Duration::from_millis(RESTORE_MS));
    if let Some(previous) = previous {
        let _ = clipboard.set_text(previous);
    }
    platform::keep_clipboard(clipboard);
    Ok(())
}

/// Sends Return, for the hands-free loop where nothing should need a keyboard.
pub fn press_return() {
    platform::press_return();
}

fn send_paste() {
    platform::send_paste();
}

#[cfg(windows)]
mod platform {
    use windows::Win32::UI::Input::KeyboardAndMouse::*;

    /// One synthetic key event. `flags` carries KEYEVENTF_KEYUP for a release.
    fn key(code: VIRTUAL_KEY, flags: KEYBD_EVENT_FLAGS) -> INPUT {
        INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: code,
                    wScan: 0,
                    dwFlags: flags,
                    time: 0,
                    dwExtraInfo: 0,
                },
            },
        }
    }

    fn send(events: &[INPUT]) {
        unsafe {
            SendInput(events, std::mem::size_of::<INPUT>() as i32);
        }
    }

    pub fn send_paste() {
        send(&[
            key(VK_CONTROL, KEYBD_EVENT_FLAGS(0)),
            key(VK_V, KEYBD_EVENT_FLAGS(0)),
            key(VK_V, KEYEVENTF_KEYUP),
            key(VK_CONTROL, KEYEVENTF_KEYUP),
        ]);
    }

    pub fn press_return() {
        send(&[
            key(VK_RETURN, KEYBD_EVENT_FLAGS(0)),
            key(VK_RETURN, KEYEVENTF_KEYUP),
        ]);
    }

    pub fn keep_clipboard(_clipboard: arboard::Clipboard) {}
}

#[cfg(target_os = "linux")]
mod platform {
    //! Linux under X11: the paste is typed through XTest, the X server's own
    //! way for a program to send keys. No permission is needed.
    //!
    //! It is Shift+Insert rather than Ctrl+V: Ctrl+V does not paste in most
    //! terminals, and Shift+Insert pastes everywhere — editors, browsers, chat
    //! apps and terminals alike.
    //!
    //! Under Wayland no program may type into another, so the text is left on
    //! the clipboard and the person pastes it.

    use std::sync::Mutex;
    use x11rb::connection::Connection;
    use x11rb::protocol::xproto::{ConnectionExt as _, KeyButMask, KEY_PRESS_EVENT, KEY_RELEASE_EVENT};
    use x11rb::protocol::xtest::ConnectionExt as _;

    /// Linux clipboards belong to a running program: when the last handle is
    /// dropped, what it put there can vanish. One handle is kept for the life
    /// of the program.
    static CLIPBOARD: Mutex<Option<arboard::Clipboard>> = Mutex::new(None);

    pub fn keep_clipboard(clipboard: arboard::Clipboard) {
        if let Ok(mut slot) = CLIPBOARD.lock() {
            *slot = Some(clipboard);
        }
    }

    pub fn can_type() -> bool {
        !crate::hotkey::is_wayland() && crate::hotkey::connection().is_some()
    }

    fn tap(keysyms: &[u32]) {
        let Some((conn, root)) = crate::hotkey::connection() else { return };

        // The shortcut that ended the dictation may still be held. Typing now
        // would turn Shift+Insert into Ctrl+Alt+Shift+Insert, so wait — briefly
        // — for the hand to come off the keys.
        let held = KeyButMask::SHIFT | KeyButMask::CONTROL | KeyButMask::MOD1 | KeyButMask::MOD4;
        for _ in 0..50 {
            let pressed = conn
                .query_pointer(root)
                .ok()
                .and_then(|c| c.reply().ok())
                .map(|r| u16::from(r.mask) & u16::from(held) != 0)
                .unwrap_or(false);
            if !pressed {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(30));
        }

        let codes: Vec<u8> = keysyms.iter().filter_map(|&k| crate::hotkey::keycode_for(&conn, k)).collect();
        if codes.len() != keysyms.len() {
            return;
        }
        for &code in &codes {
            let _ = conn.xtest_fake_input(KEY_PRESS_EVENT, code, x11rb::CURRENT_TIME, root, 0, 0, 0);
            let _ = conn.flush();
            std::thread::sleep(std::time::Duration::from_millis(8));
        }
        for &code in codes.iter().rev() {
            let _ = conn.xtest_fake_input(KEY_RELEASE_EVENT, code, x11rb::CURRENT_TIME, root, 0, 0, 0);
            let _ = conn.flush();
            std::thread::sleep(std::time::Duration::from_millis(8));
        }
    }

    pub fn send_paste() {
        tap(&[0xffe1, 0xff63]); // Shift_L, Insert
    }

    pub fn press_return() {
        tap(&[0xff0d]);
    }
}

#[cfg(all(not(windows), not(target_os = "linux")))]
mod platform {
    //! Not the target platform. These exist so the whole program still builds
    //! and can be worked on from a Mac or a Linux box; they do nothing.

    pub fn send_paste() {
        eprintln!("text insertion is only implemented on Windows and Linux");
    }

    pub fn press_return() {
        eprintln!("pressing Return is only implemented on Windows");
    }

    pub fn keep_clipboard(_clipboard: arboard::Clipboard) {}
}

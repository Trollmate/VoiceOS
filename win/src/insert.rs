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
const SETTLE_MS: u64 = 60;
const RESTORE_MS: u64 = 180;

pub fn insert(text: &str) -> Result<()> {
    if text.is_empty() {
        return Ok(());
    }

    let mut clipboard = arboard::Clipboard::new()?;
    let previous = clipboard.get_text().ok();

    clipboard.set_text(text.to_string())?;
    std::thread::sleep(std::time::Duration::from_millis(SETTLE_MS));

    send_paste();

    // Restoring immediately would race the paste, which reads the clipboard
    // asynchronously in most applications.
    std::thread::sleep(std::time::Duration::from_millis(RESTORE_MS));
    if let Some(previous) = previous {
        let _ = clipboard.set_text(previous);
    }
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
}

#[cfg(not(windows))]
mod platform {
    //! Not the target platform. These exist so the whole program still builds
    //! and can be worked on from a Mac or a Linux box; they do nothing.

    pub fn send_paste() {
        eprintln!("text insertion is only implemented on Windows");
    }

    pub fn press_return() {
        eprintln!("pressing Return is only implemented on Windows");
    }
}

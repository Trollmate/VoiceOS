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

/// Gets ready to type before it is needed. On Linux this creates the virtual
/// keyboard, which the desktop takes a moment to notice.
pub fn prepare() {
    #[cfg(target_os = "linux")]
    platform::prepare();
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
    //! Linux: a virtual keyboard on /dev/uinput.
    //!
    //! The display server cannot be asked to type for another program under
    //! Wayland, and XTest only works under X11. A virtual keyboard works under
    //! both, because to the system it is simply another keyboard. Writing to
    //! /dev/uinput needs the same one-time permission as reading the keys.
    //!
    //! The paste is Shift+Insert rather than Ctrl+V: Ctrl+V does not paste in
    //! most terminals, and Shift+Insert pastes everywhere — editors, browsers,
    //! chat apps and terminals alike.

    use evdev::uinput::VirtualDevice;
    use evdev::{AttributeSet, EventType, InputEvent, KeyCode};
    use std::sync::Mutex;

    static KEYBOARD: Mutex<Option<VirtualDevice>> = Mutex::new(None);
    /// Linux clipboards belong to a running program: when the last handle is
    /// dropped, what it put there can vanish. One handle is kept for the life
    /// of the program.
    static CLIPBOARD: Mutex<Option<arboard::Clipboard>> = Mutex::new(None);

    pub fn keep_clipboard(clipboard: arboard::Clipboard) {
        if let Ok(mut slot) = CLIPBOARD.lock() {
            *slot = Some(clipboard);
        }
    }

    fn create() -> std::io::Result<VirtualDevice> {
        let mut keys = AttributeSet::<KeyCode>::new();
        for key in [KeyCode::KEY_LEFTSHIFT, KeyCode::KEY_INSERT, KeyCode::KEY_ENTER] {
            keys.insert(key);
        }
        let device = VirtualDevice::builder()?
            .name(crate::hotkey::OWN_DEVICE)
            .with_keys(&keys)?
            .build()?;
        // The desktop needs a moment to notice a new keyboard; keys sent before
        // then are lost.
        std::thread::sleep(std::time::Duration::from_millis(400));
        Ok(device)
    }

    /// Creates the virtual keyboard now rather than on the first dictation, so
    /// the first paste is not the one that gets lost.
    pub fn prepare() {
        if let Ok(mut slot) = KEYBOARD.lock() {
            if slot.is_none() {
                match create() {
                    Ok(device) => *slot = Some(device),
                    Err(error) => eprintln!("the virtual keyboard could not be created: {error}"),
                }
            }
        }
    }

    fn tap(keys: &[KeyCode]) {
        prepare();
        let Ok(mut slot) = KEYBOARD.lock() else { return };
        let Some(device) = slot.as_mut() else { return };
        let event = |key: KeyCode, value: i32| InputEvent::new(EventType::KEY.0, key.code(), value);
        // Pressed in order, released in reverse, each in its own report: some
        // apps miss a modifier that arrives in the same report as the key.
        for &key in keys {
            let _ = device.emit(&[event(key, 1)]);
            std::thread::sleep(std::time::Duration::from_millis(8));
        }
        for &key in keys.iter().rev() {
            let _ = device.emit(&[event(key, 0)]);
            std::thread::sleep(std::time::Duration::from_millis(8));
        }
    }

    pub fn send_paste() {
        tap(&[KeyCode::KEY_LEFTSHIFT, KeyCode::KEY_INSERT]);
    }

    pub fn press_return() {
        tap(&[KeyCode::KEY_ENTER]);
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

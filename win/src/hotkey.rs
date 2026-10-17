//! The global hotkey: a key held down anywhere on the system starts dictation.
//!
//! On Windows this is a low-level keyboard hook. It runs on its own thread with
//! its own message loop, because Windows delivers hook callbacks to the thread
//! that installed the hook and will quietly remove a hook whose thread stops
//! answering.
//!
//! ## Two warnings, if you are changing this
//!
//! A low-level keyboard hook is the same mechanism a keylogger uses. Antivirus
//! software treats an unsigned program that installs one with suspicion. That
//! is a fact about Windows, not about this code.
//!
//! The hook also cannot see keys pressed while a window running as
//! administrator has focus, unless this program is running as administrator
//! too. Dictation into an elevated window therefore does nothing. There is no
//! way around it short of elevating, which is not worth it.

use std::sync::mpsc::Sender;

/// Which physical key starts dictation. The names match the settings file, so
/// adding one here means adding it to the settings page as well.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HotkeyChoice {
    RightAlt,
    LeftAlt,
    RightControl,
    RightShift,
    /// F13 and above exist on full-size keyboards and are never used by
    /// anything else, which makes them the safest choice when one is available.
    F13,
}

impl HotkeyChoice {
    pub fn from_settings(name: &str) -> HotkeyChoice {
        match name {
            "leftAlt" | "leftOption" => HotkeyChoice::LeftAlt,
            "rightControl" => HotkeyChoice::RightControl,
            "rightShift" => HotkeyChoice::RightShift,
            "f13" => HotkeyChoice::F13,
            _ => HotkeyChoice::RightAlt,
        }
    }

    pub fn settings_name(self) -> &'static str {
        match self {
            HotkeyChoice::RightAlt => "rightAlt",
            HotkeyChoice::LeftAlt => "leftAlt",
            HotkeyChoice::RightControl => "rightControl",
            HotkeyChoice::RightShift => "rightShift",
            HotkeyChoice::F13 => "f13",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            HotkeyChoice::RightAlt => "Right Alt",
            HotkeyChoice::LeftAlt => "Left Alt",
            HotkeyChoice::RightControl => "Right Ctrl",
            HotkeyChoice::RightShift => "Right Shift",
            HotkeyChoice::F13 => "F13",
        }
    }

    pub fn all() -> [HotkeyChoice; 5] {
        [
            HotkeyChoice::RightAlt,
            HotkeyChoice::LeftAlt,
            HotkeyChoice::RightControl,
            HotkeyChoice::RightShift,
            HotkeyChoice::F13,
        ]
    }
}

/// What the hook reports. The decisions about what a sequence of these means —
/// hold, double tap, triple tap — belong to the shared core, not here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyEvent {
    /// The dictation key went down. True when Shift was held with it, which
    /// asks for the result in lower case with the punctuation stripped —
    /// useful when dictating into code, a search box or a file name.
    Down { cleanup: bool },
    Up,
    /// Escape, which abandons a dictation in progress.
    Escape,
    /// Return, kept from the app in front because it ends a hands-free
    /// dictation. See `ReturnMode::Finish`.
    Return,
    /// Return, let through to the app in front: the words were on screen
    /// waiting, and this sends them by hand. See `ReturnMode::Review`.
    ReturnSent,
}

/// What a plain Return means at this moment. Set by the dictation loop, read
/// by the hook — which has to decide on the spot, inside the keystroke, whether
/// the app in front gets the key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum ReturnMode {
    /// Nothing to do with us. The key goes through untouched.
    Pass = 0,
    /// A hands-free dictation with something said in it: Return ends it, and
    /// the app in front never sees the key. The next Return sends as usual.
    Finish = 1,
    /// The words are on screen awaiting "send". Return goes through and sends
    /// them, and the microphone that was waiting can close.
    Review = 2,
}

pub fn set_return_mode(mode: ReturnMode) {
    platform::set_return_mode(mode);
}

/// Starts watching. Events arrive on `sender` until the program exits.
pub fn start(choice: HotkeyChoice, sender: Sender<KeyEvent>) {
    platform::start(choice, sender);
}

/// Watches a different key from now on. Takes effect on the very next
/// keystroke: the hook is not reinstalled, only the code it compares against.
pub fn set_key(choice: HotkeyChoice) {
    platform::set_key(choice);
}

#[cfg(windows)]
mod platform {
    use super::{HotkeyChoice, KeyEvent};
    use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, Ordering};
    use std::sync::mpsc::Sender;
    use std::sync::OnceLock;
    use windows::Win32::Foundation::{LPARAM, LRESULT, WPARAM};
    use windows::Win32::UI::Input::KeyboardAndMouse::*;
    use windows::Win32::UI::WindowsAndMessaging::*;

    /// The hook callback is a plain function pointer with no room for context,
    /// so the channel has to be reachable globally.
    static CHANNEL: OnceLock<Sender<KeyEvent>> = OnceLock::new();
    /// The key being watched, as a plain virtual key code.
    ///
    /// An atomic rather than a `OnceLock`, so choosing a different key in the
    /// settings takes effect immediately. Reinstalling the hook to change one
    /// number would be the wrong trade, and asking the user to restart the
    /// program for it is worse.
    static WATCHED: AtomicU32 = AtomicU32::new(0);
    /// A `ReturnMode`, as a byte the hook can read without a lock.
    static RETURN_MODE: AtomicU8 = AtomicU8::new(0);
    /// Return is physically down. Windows repeats key-down while a key is held,
    /// and only the first press may count.
    static RETURN_DOWN: AtomicBool = AtomicBool::new(false);
    /// The press now held down was kept from the app in front, so its repeats
    /// and its release are kept back too.
    static RETURN_SWALLOWED: AtomicBool = AtomicBool::new(false);

    /// Windows virtual key codes. VK_RMENU is right Alt; "menu" is what the
    /// Windows API has always called the Alt key.
    fn virtual_key(choice: HotkeyChoice) -> u32 {
        match choice {
            HotkeyChoice::RightAlt => VK_RMENU.0 as u32,
            HotkeyChoice::LeftAlt => VK_LMENU.0 as u32,
            HotkeyChoice::RightControl => VK_RCONTROL.0 as u32,
            HotkeyChoice::RightShift => VK_RSHIFT.0 as u32,
            HotkeyChoice::F13 => VK_F13.0 as u32,
        }
    }

    /// Decides what happens to Return. `Some` is the hook's answer for the key;
    /// `None` lets it through.
    unsafe fn handle_return(info: &KBDLLHOOKSTRUCT, is_down: bool, is_up: bool) -> Option<LRESULT> {
        let swallow = Some(LRESULT(1));

        if is_up {
            RETURN_DOWN.store(false, Ordering::Relaxed);
            return if RETURN_SWALLOWED.swap(false, Ordering::Relaxed) { swallow } else { None };
        }
        if !is_down {
            return None;
        }
        // A repeat of a press already handled goes the same way as the press.
        if RETURN_DOWN.swap(true, Ordering::Relaxed) {
            return if RETURN_SWALLOWED.load(Ordering::Relaxed) { swallow } else { None };
        }
        // The Return this program types itself, for the loop, must go through.
        if info.flags.0 & LLKHF_INJECTED.0 != 0 {
            return None;
        }
        // Shift-Return is a line break and the others are shortcuts. Only a bare
        // Return means "I am done".
        let held = |key: VIRTUAL_KEY| unsafe { GetKeyState(key.0 as i32) } < 0;
        if held(VK_SHIFT) || held(VK_CONTROL) || held(VK_MENU) || held(VK_LWIN) || held(VK_RWIN) {
            return None;
        }

        let channel = CHANNEL.get()?;
        match RETURN_MODE.load(Ordering::Relaxed) {
            1 => {
                // Taken back off at once: the loop owns the decision from here,
                // and a second Return must not land here while it works.
                RETURN_MODE.store(0, Ordering::Relaxed);
                RETURN_SWALLOWED.store(true, Ordering::Relaxed);
                let _ = channel.send(KeyEvent::Return);
                swallow
            }
            2 => {
                let _ = channel.send(KeyEvent::ReturnSent);
                None
            }
            _ => None,
        }
    }

    unsafe extern "system" fn hook(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
        // A negative code means Windows is asking us to pass it along untouched.
        if code >= 0 {
            let info = unsafe { &*(l.0 as *const KBDLLHOOKSTRUCT) };
            let message = w.0 as u32;
            if info.vkCode == VK_RETURN.0 as u32 {
                let is_down = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
                let is_up = message == WM_KEYUP || message == WM_SYSKEYUP;
                if let Some(answer) = unsafe { handle_return(info, is_down, is_up) } {
                    return answer;
                }
            }
        }
        if code >= 0 {
            // Windows guarantees this pointer for the life of the call.
            let info = unsafe { &*(l.0 as *const KBDLLHOOKSTRUCT) };
            let key = WATCHED.load(Ordering::Relaxed);

            let message = w.0 as u32;
            let is_down = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
            let is_up = message == WM_KEYUP || message == WM_SYSKEYUP;

            if let Some(channel) = CHANNEL.get() {
                if info.vkCode == key {
                    if is_down {
                        // Read at the moment the key goes down, not later: by
                        // the time the recording ends the modifier is long
                        // released.
                        let cleanup = unsafe { GetKeyState(VK_SHIFT.0 as i32) } < 0;
                        let _ = channel.send(KeyEvent::Down { cleanup });
                    } else if is_up {
                        let _ = channel.send(KeyEvent::Up);
                    }
                } else if is_down && info.vkCode == VK_ESCAPE.0 as u32 {
                    let _ = channel.send(KeyEvent::Escape);
                }
            }
        }
        // Always pass the dictation key on. Swallowing it would stop Alt working
        // normally. Return is the one key ever kept back, and only above.
        unsafe { CallNextHookEx(None, code, w, l) }
    }

    pub fn start(choice: HotkeyChoice, sender: Sender<KeyEvent>) {
        let _ = CHANNEL.set(sender);
        WATCHED.store(virtual_key(choice), Ordering::Relaxed);

        std::thread::spawn(move || unsafe {
            let installed = SetWindowsHookExW(WH_KEYBOARD_LL, Some(hook), None, 0);
            if installed.is_err() {
                eprintln!("the keyboard hook could not be installed; the hotkey will not work");
                return;
            }

            // The hook only fires while this thread pumps messages. Windows
            // removes a hook whose thread stops responding, so this loop is not
            // optional and must not be replaced with a sleep.
            let mut message = MSG::default();
            while GetMessageW(&mut message, None, 0, 0).as_bool() {
                let _ = TranslateMessage(&message);
                DispatchMessageW(&message);
            }
        });
    }

    pub fn set_key(choice: HotkeyChoice) {
        WATCHED.store(virtual_key(choice), Ordering::Relaxed);
    }

    pub fn set_return_mode(mode: super::ReturnMode) {
        RETURN_MODE.store(mode as u8, Ordering::Relaxed);
    }
}

#[cfg(not(windows))]
mod platform {
    //! Not the target platform. The program still builds and runs so it can be
    //! worked on from a Mac or a Linux box; the hotkey simply never fires.

    use super::{HotkeyChoice, KeyEvent};
    use std::sync::mpsc::Sender;

    pub fn start(_choice: HotkeyChoice, _sender: Sender<KeyEvent>) {
        eprintln!("the global hotkey is only implemented on Windows");
    }

    pub fn set_key(_choice: HotkeyChoice) {}

    pub fn set_return_mode(_mode: super::ReturnMode) {}
}

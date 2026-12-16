//! The dictation shortcut: one key combination, registered with the system
//! like any app shortcut, and changeable in the settings.
//!
//! Nothing here watches the keyboard. The shortcut is handed to the display
//! server, which tells this program when that combination — and only that
//! combination — is pressed and released. No permission is needed for that,
//! and nothing else typed is ever seen.
//!
//! A short press starts a hands-free dictation and the next press ends it;
//! holding the combination is push-to-talk. That distinction is made in
//! dictation.rs from the press and release this module reports.
//!
//! Escape cancels, but only while the microphone is open: it is taken from
//! other programs for exactly that long and handed back afterwards.
//!
//! Platforms:
//! - Linux under X11: the shortcut is grabbed on the root window.
//! - Linux under Wayland: no program may register a shortcut by itself. The
//!   desktop's own keyboard settings run `voiceos --toggle` instead, which
//!   main.rs passes on as a tap. `problem()` says so in the window.
//! - Windows ships as the separate .NET app. This Rust build has no shortcut
//!   there and reports that it never fires.

use std::sync::mpsc::Sender;

/// A key combination, as stored in the settings: "Ctrl+Alt+Space".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shortcut {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    pub super_key: bool,
    pub key: Key,
}

/// The keys a shortcut can end in. Letters, digits, F-keys and a few named
/// keys: enough to choose from, and each has the same name on every layout.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Letter(char),
    Digit(char),
    F(u8),
    Space,
    Insert,
    Home,
    End,
    PageUp,
    PageDown,
}

impl Key {
    pub fn name(self) -> String {
        match self {
            Key::Letter(c) | Key::Digit(c) => c.to_ascii_uppercase().to_string(),
            Key::F(n) => format!("F{n}"),
            Key::Space => "Space".into(),
            Key::Insert => "Insert".into(),
            Key::Home => "Home".into(),
            Key::End => "End".into(),
            Key::PageUp => "PageUp".into(),
            Key::PageDown => "PageDown".into(),
        }
    }

    fn parse(name: &str) -> Option<Key> {
        let lower = name.trim().to_ascii_lowercase();
        let mut chars = lower.chars();
        match (chars.next(), chars.next()) {
            (Some(c), None) if c.is_ascii_lowercase() => return Some(Key::Letter(c)),
            (Some(c), None) if c.is_ascii_digit() => return Some(Key::Digit(c)),
            _ => {}
        }
        if let Some(n) = lower.strip_prefix('f').and_then(|n| n.parse::<u8>().ok()) {
            return (1..=24).contains(&n).then_some(Key::F(n));
        }
        Some(match lower.as_str() {
            "space" => Key::Space,
            "insert" => Key::Insert,
            "home" => Key::Home,
            "end" => Key::End,
            "pageup" => Key::PageUp,
            "pagedown" => Key::PageDown,
            _ => return None,
        })
    }

    /// The X11 keysym, which names the key the same way on every layout.
    #[allow(dead_code)]
    pub fn keysym(self) -> u32 {
        match self {
            Key::Letter(c) | Key::Digit(c) => c.to_ascii_lowercase() as u32,
            Key::F(n) => 0xffbe + u32::from(n) - 1,
            Key::Space => 0x20,
            Key::Insert => 0xff63,
            Key::Home => 0xff50,
            Key::End => 0xff57,
            Key::PageUp => 0xff55,
            Key::PageDown => 0xff56,
        }
    }

    /// The same key as the settings window sees it, for recording a shortcut.
    pub fn from_egui(key: egui::Key) -> Option<Key> {
        let name = key.name();
        Key::parse(match key {
            egui::Key::Space => "space",
            egui::Key::PageUp => "pageup",
            egui::Key::PageDown => "pagedown",
            _ => name,
        })
    }
}

impl Shortcut {
    /// Ctrl+Alt+Space: free in every common desktop and app, and reachable
    /// with one hand.
    pub const DEFAULT: Shortcut =
        Shortcut { ctrl: true, alt: true, shift: false, super_key: false, key: Key::Space };

    /// Reads the settings value. Anything unreadable — including the macOS
    /// app's "rightCommand" — gives the default.
    pub fn from_settings(text: &str) -> Shortcut {
        let mut shortcut = Shortcut { ctrl: false, alt: false, shift: false, super_key: false, key: Key::Space };
        let parts: Vec<&str> = text.split('+').map(str::trim).filter(|p| !p.is_empty()).collect();
        let Some((last, modifiers)) = parts.split_last() else { return Shortcut::DEFAULT };
        for modifier in modifiers {
            match modifier.to_ascii_lowercase().as_str() {
                "ctrl" | "control" => shortcut.ctrl = true,
                "alt" => shortcut.alt = true,
                "shift" => shortcut.shift = true,
                "super" | "win" | "meta" => shortcut.super_key = true,
                _ => return Shortcut::DEFAULT,
            }
        }
        match Key::parse(last) {
            Some(key) => {
                shortcut.key = key;
                if shortcut.is_allowed() { shortcut } else { Shortcut::DEFAULT }
            }
            None => Shortcut::DEFAULT,
        }
    }

    pub fn settings_name(self) -> String {
        let mut parts: Vec<String> = Vec::new();
        if self.ctrl {
            parts.push("Ctrl".into());
        }
        if self.alt {
            parts.push("Alt".into());
        }
        if self.shift {
            parts.push("Shift".into());
        }
        if self.super_key {
            parts.push("Super".into());
        }
        parts.push(self.key.name());
        parts.join("+")
    }

    pub fn label(self) -> String {
        self.settings_name()
    }

    /// A shortcut without Ctrl, Alt or Super would take a key away from typing
    /// altogether. F-keys are the exception: nothing types them.
    pub fn is_allowed(self) -> bool {
        self.ctrl || self.alt || self.super_key || matches!(self.key, Key::F(_))
    }

    /// The GNOME / GTK spelling, for setting up the shortcut under Wayland.
    #[allow(dead_code)]
    pub fn gtk_accelerator(self) -> String {
        let mut text = String::new();
        if self.ctrl {
            text.push_str("<Control>");
        }
        if self.alt {
            text.push_str("<Alt>");
        }
        if self.shift {
            text.push_str("<Shift>");
        }
        if self.super_key {
            text.push_str("<Super>");
        }
        text.push_str(&match self.key {
            Key::Letter(c) | Key::Digit(c) => c.to_ascii_lowercase().to_string(),
            Key::Space => "space".into(),
            Key::PageUp => "Page_Up".into(),
            Key::PageDown => "Page_Down".into(),
            other => other.name(),
        });
        text
    }
}

/// What the shortcut reports. What a sequence of these means — tap, hold —
/// is decided by the dictation loop.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)]
pub enum KeyEvent {
    /// The combination went down. `cleanup` asks for plain lower-case text;
    /// no shortcut produces it any more, but the dictation loop still knows it.
    Down { cleanup: bool },
    Up,
    /// Escape while the microphone was open.
    Escape,
    /// Return ending a hands-free dictation. Seeing Return would mean watching
    /// the keyboard, so nothing sends these now.
    Return,
    ReturnSent,
}

/// What a plain Return means at this moment. Kept so the dictation loop needs
/// no changes; with nothing watching the keyboard it has no effect.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum ReturnMode {
    Pass = 0,
    Finish = 1,
    Review = 2,
}

pub fn set_return_mode(_mode: ReturnMode) {}

/// Starts listening for the shortcut. Events arrive on `sender`.
pub fn start(shortcut: Shortcut, sender: Sender<KeyEvent>) {
    let _ = CHANNEL.set(sender.clone());
    platform::start(shortcut, sender);
}

/// Listens for a different shortcut from now on.
pub fn set_shortcut(shortcut: Shortcut) {
    platform::set_shortcut(shortcut);
}

/// The microphone opened or closed: Escape is claimed for exactly that long.
pub fn set_listening(listening: bool) {
    platform::set_listening(listening);
}

/// Why the shortcut cannot work right now, in words for the window.
pub fn problem() -> Option<String> {
    platform::problem()
}

static CHANNEL: std::sync::OnceLock<Sender<KeyEvent>> = std::sync::OnceLock::new();

/// A press and release in one, from `voiceos --toggle` (the Wayland route).
pub fn tap() {
    if let Some(channel) = CHANNEL.get() {
        let _ = channel.send(KeyEvent::Down { cleanup: false });
        let _ = channel.send(KeyEvent::Up);
    }
}

/// True under a Wayland session, where shortcuts belong to the desktop.
pub fn is_wayland() -> bool {
    cfg!(target_os = "linux")
        && (std::env::var("XDG_SESSION_TYPE").is_ok_and(|t| t == "wayland")
            || std::env::var_os("WAYLAND_DISPLAY").is_some())
}

#[cfg(target_os = "linux")]
mod platform {
    //! X11: the shortcut is grabbed on the root window. The X server then
    //! delivers that combination, pressed and released, to this program and
    //! to no other — and nothing else typed reaches it.

    use super::{KeyEvent, Shortcut};
    use std::sync::mpsc::Sender;
    use std::sync::{Arc, Mutex, OnceLock};
    use x11rb::connection::Connection;
    use x11rb::protocol::xproto::{ConnectionExt, GrabMode, Keycode, ModMask, Window};
    use x11rb::protocol::Event;
    use x11rb::rust_connection::RustConnection;

    struct X {
        conn: Arc<RustConnection>,
        root: Window,
    }

    static X11: OnceLock<X> = OnceLock::new();
    static PROBLEM: Mutex<Option<String>> = Mutex::new(None);
    /// The grabbed shortcut, as the server sees it.
    static GRABBED: Mutex<Option<(Keycode, ModMask)>> = Mutex::new(None);
    static ESCAPE: Mutex<Option<Keycode>> = Mutex::new(None);

    fn set_problem(problem: Option<String>) {
        if let Ok(mut slot) = PROBLEM.lock() {
            *slot = problem;
        }
    }

    pub fn problem() -> Option<String> {
        PROBLEM.lock().ok().and_then(|p| p.clone())
    }

    /// The keycode carrying `keysym` on this keyboard's layout.
    pub fn keycode_for(conn: &RustConnection, keysym: u32) -> Option<Keycode> {
        let setup = conn.setup();
        let (min, max) = (setup.min_keycode, setup.max_keycode);
        let mapping = conn.get_keyboard_mapping(min, max - min + 1).ok()?.reply().ok()?;
        let per = mapping.keysyms_per_keycode as usize;
        if per == 0 {
            return None;
        }
        // Upper-case letters are listed second; either column counts.
        mapping
            .keysyms
            .chunks(per)
            .position(|syms| syms.iter().take(2).any(|&s| s == keysym || s == keysym.to_ascii_uppercase_u32()))
            .map(|index| min + index as u8)
    }

    trait Upper {
        fn to_ascii_uppercase_u32(self) -> u32;
    }
    impl Upper for u32 {
        fn to_ascii_uppercase_u32(self) -> u32 {
            if (0x61..=0x7a).contains(&self) { self - 0x20 } else { self }
        }
    }

    fn mask(shortcut: Shortcut) -> ModMask {
        let mut mask = ModMask::from(0u16);
        if shortcut.ctrl {
            mask = mask | ModMask::CONTROL;
        }
        if shortcut.alt {
            mask = mask | ModMask::M1;
        }
        if shortcut.shift {
            mask = mask | ModMask::SHIFT;
        }
        if shortcut.super_key {
            mask = mask | ModMask::M4;
        }
        mask
    }

    /// Caps Lock and Num Lock count as modifiers to X. The shortcut has to work
    /// with either on, so it is grabbed once for each combination of them.
    fn lock_variants(base: ModMask) -> [ModMask; 4] {
        [base, base | ModMask::LOCK, base | ModMask::M2, base | ModMask::LOCK | ModMask::M2]
    }

    fn grab(x: &X, keycode: Keycode, base: ModMask) -> bool {
        let mut ok = true;
        for modifiers in lock_variants(base) {
            let result = x
                .conn
                .grab_key(false, x.root, modifiers, keycode, GrabMode::ASYNC, GrabMode::ASYNC)
                .ok()
                .map(|cookie| cookie.check());
            // An error here is almost always another program owning the same
            // combination.
            if !matches!(result, Some(Ok(()))) {
                ok = false;
            }
        }
        ok
    }

    fn ungrab(x: &X, keycode: Keycode, base: ModMask) {
        for modifiers in lock_variants(base) {
            let _ = x.conn.ungrab_key(keycode, x.root, modifiers);
        }
        let _ = x.conn.flush();
    }

    fn apply(shortcut: Shortcut) {
        let Some(x) = X11.get() else { return };
        if let Ok(mut grabbed) = GRABBED.lock() {
            if let Some((keycode, modifiers)) = grabbed.take() {
                ungrab(x, keycode, modifiers);
            }
            let Some(keycode) = keycode_for(&x.conn, shortcut.key.keysym()) else {
                set_problem(Some(format!("This keyboard has no {} key. Choose another shortcut.", shortcut.key.name())));
                return;
            };
            let modifiers = mask(shortcut);
            if grab(x, keycode, modifiers) {
                *grabbed = Some((keycode, modifiers));
                set_problem(None);
            } else {
                ungrab(x, keycode, modifiers);
                set_problem(Some(format!(
                    "{} is already used by another program. Choose another shortcut in Settings.",
                    shortcut.label()
                )));
            }
        }
        let _ = x.conn.flush();
    }

    pub fn start(shortcut: Shortcut, sender: Sender<KeyEvent>) {
        if super::is_wayland() {
            set_problem(Some(format!(
                "Under Wayland the shortcut is set in your system settings: add a custom shortcut ({}) that runs: voiceos --toggle",
                shortcut.label()
            )));
            return;
        }
        let (conn, screen) = match x11rb::connect(None) {
            Ok(pair) => pair,
            Err(error) => {
                set_problem(Some(format!("Could not reach the display: {error}")));
                return;
            }
        };
        let root = conn.setup().roots[screen].root;
        let conn = Arc::new(conn);

        // Holding a key repeats it. Without this, X reports every repeat as a
        // release and a press, and a hold would look like a burst of taps.
        if x11rb::protocol::xkb::ConnectionExt::xkb_use_extension(conn.as_ref(), 1, 0).is_ok() {
            let flag = x11rb::protocol::xkb::PerClientFlag::DETECTABLE_AUTO_REPEAT;
            let _ = x11rb::protocol::xkb::ConnectionExt::xkb_per_client_flags(
                conn.as_ref(),
                x11rb::protocol::xkb::ID::USE_CORE_KBD.into(),
                flag,
                flag,
                Default::default(),
                Default::default(),
                Default::default(),
            );
        }

        let _ = X11.set(X { conn: Arc::clone(&conn), root });
        apply(shortcut);

        std::thread::spawn(move || {
            let mut held = false;
            while let Ok(event) = conn.wait_for_event() {
                let grabbed = GRABBED.lock().ok().and_then(|g| *g).map(|(k, _)| k);
                let escape = ESCAPE.lock().ok().and_then(|e| *e);
                match event {
                    Event::KeyPress(press) if Some(press.detail) == grabbed => {
                        // With detectable repeat, a held key sends presses
                        // only; the first one counts.
                        if !held {
                            held = true;
                            let _ = sender.send(KeyEvent::Down { cleanup: false });
                        }
                    }
                    Event::KeyRelease(release) if Some(release.detail) == grabbed => {
                        if held {
                            held = false;
                            let _ = sender.send(KeyEvent::Up);
                        }
                    }
                    Event::KeyPress(press) if Some(press.detail) == escape => {
                        let _ = sender.send(KeyEvent::Escape);
                    }
                    _ => {}
                }
            }
        });
    }

    pub fn set_shortcut(shortcut: Shortcut) {
        if X11.get().is_some() {
            apply(shortcut);
        } else if super::is_wayland() {
            set_problem(Some(format!(
                "Under Wayland the shortcut is set in your system settings: add a custom shortcut ({}) that runs: voiceos --toggle",
                shortcut.label()
            )));
        }
    }

    pub fn set_listening(listening: bool) {
        let Some(x) = X11.get() else { return };
        let Ok(mut escape) = ESCAPE.lock() else { return };
        match (listening, *escape) {
            (true, None) => {
                if let Some(keycode) = keycode_for(&x.conn, 0xff1b) {
                    for modifiers in lock_variants(ModMask::from(0u16)) {
                        let _ = x.conn.grab_key(false, x.root, modifiers, keycode, GrabMode::ASYNC, GrabMode::ASYNC);
                    }
                    *escape = Some(keycode);
                }
            }
            (false, Some(keycode)) => {
                ungrab(x, keycode, ModMask::from(0u16));
                *escape = None;
            }
            _ => {}
        }
        let _ = x.conn.flush();
    }

    /// The X connection, shared with insert.rs for typing the paste.
    pub fn connection() -> Option<(Arc<RustConnection>, Window)> {
        X11.get().map(|x| (Arc::clone(&x.conn), x.root))
    }
}

#[cfg(target_os = "linux")]
pub use platform::{connection, keycode_for};

#[cfg(not(target_os = "linux"))]
mod platform {
    //! Not a target of this program: Windows ships as the .NET app. The
    //! program still builds and runs here so it can be worked on; the shortcut
    //! never fires.

    use super::{KeyEvent, Shortcut};
    use std::sync::mpsc::Sender;

    pub fn start(_shortcut: Shortcut, _sender: Sender<KeyEvent>) {
        eprintln!("the dictation shortcut is only implemented on Linux in this build");
    }

    pub fn set_shortcut(_shortcut: Shortcut) {}

    pub fn set_listening(_listening: bool) {}

    pub fn problem() -> Option<String> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_through_settings() {
        for text in ["Ctrl+Alt+Space", "Super+F9", "F8", "Ctrl+Shift+D", "Alt+PageUp"] {
            assert_eq!(Shortcut::from_settings(text).settings_name(), text);
        }
    }

    #[test]
    fn unreadable_or_bare_keys_fall_back() {
        assert_eq!(Shortcut::from_settings("rightCommand"), Shortcut::DEFAULT);
        assert_eq!(Shortcut::from_settings("D"), Shortcut::DEFAULT);
        assert_eq!(Shortcut::from_settings(""), Shortcut::DEFAULT);
    }

    #[test]
    fn gtk_spelling() {
        assert_eq!(Shortcut::DEFAULT.gtk_accelerator(), "<Control><Alt>space");
    }
}

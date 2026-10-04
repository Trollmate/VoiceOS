//! Counting taps on the dictation key, ported from `HotkeyManager.swift`.
//!
//! The machine owns no timer and reads no clock. The host feeds it key events
//! with a timestamp and calls `tick` on whatever timer it already runs, which
//! is what lets the same logic sit under an NSEvent monitor on macOS and a
//! low-level keyboard hook on Windows.

/// Every tap in a sequence has to be quick: a real dictation is a hold, and a
/// hold must never be mistaken for a tap.
pub const TAP_WINDOW: f64 = 0.38;

/// What the co-held modifiers asked for, decided by the host because the bits
/// are platform-specific, and passed in on key-down.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(i32)]
pub enum DictationMode {
    #[default]
    Normal = 0,
    /// Force lowercase and strip punctuation for this one dictation.
    Cleanup = 1,
    /// Send the result to a note instead of the frontmost app.
    QuickNote = 2,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum TapEvent {
    None = 0,
    /// Begin ordinary push-to-talk dictation in this mode.
    HoldStart = 1,
    /// The key was released; finish the dictation.
    HoldEnd = 2,
    DoubleTap = 3,
    TripleTap = 4,
    /// Abandon whatever was started, inserting nothing.
    Cancel = 5,
}

#[derive(Debug, Default)]
pub struct TapMachine {
    held: bool,
    pressed_at: Option<f64>,
    last_released_at: Option<f64>,
    /// The release that ends a multi-tap must not be treated as the end of a
    /// dictation, or a stray transcription is inserted.
    suppress_next_release: bool,
    tap_count: u32,
    commit_due_at: Option<f64>,
    pub mode: DictationMode,
}

impl TapMachine {
    pub fn new() -> Self {
        TapMachine { mode: DictationMode::Normal, ..Default::default() }
    }

    pub fn key_down(&mut self, now: f64, mode: DictationMode) -> TapEvent {
        if self.held {
            return TapEvent::None;
        }
        self.held = true;
        self.pressed_at = Some(now);

        // A press arriving hard on the heels of a short one continues a tap
        // sequence rather than starting a dictation.
        if let Some(released) = self.last_released_at {
            if now - released < TAP_WINDOW {
                self.commit_due_at = None;
                self.suppress_next_release = true;
                self.tap_count += 1;
                // The first tap already started a dictation; cancel it once.
                if self.tap_count == 2 {
                    return TapEvent::Cancel;
                }
                return TapEvent::None;
            }
        }

        self.tap_count = 1;
        self.mode = mode;
        TapEvent::HoldStart
    }

    pub fn key_up(&mut self, now: f64) -> TapEvent {
        if !self.held {
            return TapEvent::None;
        }
        self.held = false;

        let was_short = self.pressed_at.map_or(false, |at| now - at < TAP_WINDOW);
        self.pressed_at = None;

        if self.suppress_next_release {
            self.suppress_next_release = false;
            self.last_released_at = Some(now);
            // The window is measured from the RELEASE, not the press: someone
            // triple-tapping needs time to lift the key and press it again, and
            // measuring from the press left almost none of it.
            self.commit_due_at = Some(now + TAP_WINDOW);
            return TapEvent::None;
        }

        if was_short {
            self.last_released_at = Some(now);
        } else {
            self.last_released_at = None;
            self.tap_count = 0;
        }
        TapEvent::HoldEnd
    }

    /// Call from the host's existing timer. Once the window has passed with no
    /// further tap, the sequence commits to whatever count it reached — which
    /// is what lets a third tap claim a sequence that looked like a double.
    pub fn tick(&mut self, now: f64) -> TapEvent {
        let Some(due) = self.commit_due_at else {
            return TapEvent::None;
        };
        if now < due {
            return TapEvent::None;
        }
        self.commit_due_at = None;
        let count = self.tap_count;
        self.tap_count = 0;
        self.last_released_at = None;

        if count >= 3 {
            TapEvent::TripleTap
        } else if count == 2 {
            TapEvent::DoubleTap
        } else {
            TapEvent::None
        }
    }

    /// Esc while the key is held abandons the dictation.
    pub fn cancel(&mut self) -> TapEvent {
        if !self.held {
            return TapEvent::None;
        }
        self.held = false;
        self.pressed_at = None;
        TapEvent::Cancel
    }
}

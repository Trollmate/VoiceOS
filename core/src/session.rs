//! The conversation state machine, ported from `ConversationController.swift`.
//!
//! Ordinary dictation records while a key is held and transcribes once on
//! release. That cannot work hands-free: to hear "stop dictation" the audio has
//! to be transcribed while it is still being spoken. So conversation mode keeps
//! recording and transcribes a short rolling window every fraction of a second,
//! purely to watch for command phrases. The final text still comes from one
//! transcription of the whole recording, which is more accurate than stitching
//! windows together.
//!
//! This module holds only the decisions. It never opens a microphone, inserts
//! text or presses a key — it says which of those the host should do, and the
//! host does them with whatever its platform provides.

use crate::commands::Command;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum State {
    Off = 0,
    Listening = 1,
    /// Transcribing what was said.
    Thinking = 2,
    /// The text is on screen, waiting to be sent.
    Review = 3,
    /// Claude is working or speaking.
    Waiting = 4,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Mode {
    /// One hands-free dictation: it sends once and stops.
    Latched = 0,
    /// Keeps handing the turn back and forth until switched off.
    Loop = 1,
    /// Opened by itself because a reply asked something. Closes again on its
    /// own if nothing is said, so an unattended machine does not sit there
    /// recording the room.
    AutoQuestion = 2,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Action {
    OpenMic = 0,
    /// Reopen with the text already on screen: a different watch interval and a
    /// longer idle timeout, because reading takes longer than deciding to speak.
    OpenMicReviewing = 1,
    CloseMic = 2,
    /// Transcribe everything captured since the microphone opened.
    TranscribeAll = 3,
    ShowIndicator = 4,
    HideIndicator = 5,
    /// Put the finished text into the frontmost application.
    InsertText = 6,
    /// Insert with a leading space: this continues text already on screen.
    InsertAppended = 7,
    PressReturn = 8,
    /// Tell the speech side that the turn has been handed over.
    HandOverTurn = 9,
    StartTurnPolling = 10,
    StopTurnPolling = 11,
    RecordHistory = 12,
    FlashDone = 13,
    FlashNothingSaid = 14,
}

/// How often the rolling window is checked. Polled often, because the wait for
/// a command to register is the poll interval plus the silence it requires — a
/// two-second poll made a one-second rule feel like three. Transcribing that
/// often would be wasteful, so the host gates on a cheap silence test first and
/// only transcribes once the speaker has actually paused.
pub const WATCH_INTERVAL: f64 = 0.6;
pub const WATCH_INTERVAL_REVIEWING: f64 = 0.5;

/// How long an automatically opened microphone waits for speech before closing.
pub const AUTO_CLOSE_SECONDS: f64 = 10.0;
/// Longer while reviewing: reading the text takes more time than deciding to
/// start talking.
pub const REVIEW_CLOSE_SECONDS: f64 = 30.0;

/// How much audio the command window covers. Four seconds holds any of the
/// phrases with room to spare, and keeps each check cheap no matter how long
/// the dictation runs.
pub const WINDOW_SECONDS: f64 = 4.0;

/// The beat between inserting text and pressing Return, so the application has
/// taken the paste before the key arrives.
pub const SEND_DELAY: f64 = 0.7;
/// The beat before reopening the microphone after a reply, so the tail of the
/// spoken audio is not caught.
pub const REOPEN_DELAY: f64 = 0.35;

#[derive(Debug)]
pub struct Session {
    state: State,
    mode: Mode,
    /// The next reviewed text is being added to words already on screen.
    appending_to_review: bool,
}

impl Default for Session {
    fn default() -> Self {
        Session { state: State::Off, mode: Mode::Loop, appending_to_review: false }
    }
}

impl Session {
    pub fn new() -> Self {
        Session::default()
    }

    pub fn state(&self) -> State {
        self.state
    }

    pub fn mode(&self) -> Mode {
        self.mode
    }

    pub fn is_active(&self) -> bool {
        self.state != State::Off
    }

    /// The interval the host's watch timer should use right now.
    pub fn watch_interval(&self) -> f64 {
        if self.state == State::Review {
            WATCH_INTERVAL_REVIEWING
        } else {
            WATCH_INTERVAL
        }
    }

    /// How long to wait for speech before closing again, or None when the
    /// microphone should stay open indefinitely. Only a microphone that opened
    /// by itself closes by itself.
    pub fn idle_close_seconds(&self) -> Option<f64> {
        if self.mode != Mode::AutoQuestion {
            return None;
        }
        Some(if self.state == State::Review { REVIEW_CLOSE_SECONDS } else { AUTO_CLOSE_SECONDS })
    }

    pub fn start(&mut self, mode: Mode) -> Vec<Action> {
        if self.state != State::Off {
            return vec![];
        }
        self.mode = mode;
        self.state = State::Listening;
        self.appending_to_review = false;

        let mut actions = vec![Action::ShowIndicator, Action::OpenMic];
        if mode == Mode::Loop {
            actions.push(Action::StartTurnPolling);
        }
        actions
    }

    pub fn stop(&mut self) -> Vec<Action> {
        if self.state == State::Off {
            return vec![];
        }
        self.state = State::Off;
        self.appending_to_review = false;
        vec![
            Action::CloseMic,
            Action::StopTurnPolling,
            Action::HideIndicator,
        ]
    }

    /// A key press may end this dictation: the microphone is open hands-free,
    /// in a mode that types the words and leaves the sending to the person.
    /// The loop sends by itself, so it is left alone. Whether anything has
    /// actually been said is the host's half of the test — the samples are
    /// there, not here.
    pub fn can_finish_by_key(&self) -> bool {
        self.state == State::Listening && self.mode != Mode::Loop
    }

    /// The words are on screen and the microphone only waits to hear "send".
    /// A Return pressed now sends them by hand, and the microphone can close.
    pub fn is_reviewing(&self) -> bool {
        self.state == State::Review && self.mode != Mode::Loop
    }

    /// Triple tap, or the keyboard shortcut.
    pub fn toggle_loop(&mut self) -> Vec<Action> {
        if self.is_active() && self.mode == Mode::Loop {
            self.stop()
        } else {
            self.start(Mode::Loop)
        }
    }

    /// Double tap. Tapping again while it is listening sends what was said: no
    /// key held, no reaching back for the keyboard.
    pub fn toggle_latched(&mut self) -> Vec<Action> {
        if !self.is_active() {
            return self.start(Mode::Latched);
        }
        if self.state == State::Listening {
            self.finish(true, false)
        } else {
            self.stop()
        }
    }

    /// A command phrase was heard in the rolling window. The host has already
    /// applied whatever silence the detection asked for.
    pub fn command_heard(&mut self, command: Command) -> Vec<Action> {
        match command {
            Command::Exit => self.stop(),
            Command::Discard => self.finish(false, false),
            Command::Send if self.state == State::Review => self.send_reviewed(),
            Command::Send => self.finish(true, false),
            Command::Review => self.finish(true, true),
            Command::Resume => self.resume_from_review(),
            Command::None => vec![],
        }
    }

    /// End the recording. `send` false throws the audio away and listens again;
    /// `review` holds the text back to be read rather than submitted.
    pub fn finish(&mut self, send: bool, review: bool) -> Vec<Action> {
        if self.state != State::Listening && self.state != State::Review {
            return vec![];
        }
        if !send {
            // Nothing is transcribed at all, so there is nothing to strip or
            // insert — the microphone simply starts again.
            self.state = State::Listening;
            return vec![Action::CloseMic, Action::OpenMic];
        }
        self.state = State::Thinking;
        let _ = review;
        vec![Action::CloseMic, Action::TranscribeAll]
    }

    /// The recording turned out to be silence. Fed nothing, whisper invents a
    /// phrase, so this never reaches the model.
    pub fn nothing_was_said(&mut self) -> Vec<Action> {
        let mut actions = vec![Action::FlashNothingSaid];
        if self.mode == Mode::Latched {
            // Latched mode is one dictation. Reopening on an empty result would
            // leave the microphone open with nothing to end it.
            actions.extend(self.stop());
        } else {
            self.state = State::Listening;
            actions.push(Action::OpenMic);
        }
        actions
    }

    /// The transcription came back with usable text.
    ///
    /// `review` puts it on screen and waits; otherwise it is inserted and, in
    /// the loop, submitted.
    pub fn transcript_ready(&mut self, review: bool) -> Vec<Action> {
        if review {
            let appended = self.appending_to_review;
            self.appending_to_review = false;
            self.state = State::Review;
            return vec![
                if appended { Action::InsertAppended } else { Action::InsertText },
                Action::OpenMicReviewing,
            ];
        }

        self.state = State::Waiting;
        let mut actions = vec![
            // Anything the speech side is already holding belongs to an earlier
            // exchange. Left there, it reopens the microphone the instant this
            // turn starts, while the reply is still being spoken, and the
            // microphone then records the reply itself.
            Action::HandOverTurn,
            Action::RecordHistory,
            Action::InsertText,
        ];

        match self.mode {
            // Text only, no Return. It gets read, corrected if the
            // transcription slipped, and sent by hand.
            Mode::AutoQuestion | Mode::Latched => {
                actions.extend(self.stop());
                actions.push(Action::FlashDone);
            }
            // Hands-free is the whole point of the loop, so this one sends.
            Mode::Loop => actions.push(Action::PressReturn),
        }
        actions
    }

    /// "send" heard while the text was on screen. The words were inserted when
    /// the review started, so this is only the Return.
    fn send_reviewed(&mut self) -> Vec<Action> {
        if self.state != State::Review {
            return vec![];
        }
        let mut actions = vec![Action::CloseMic, Action::PressReturn];
        match self.mode {
            Mode::Loop => {
                self.state = State::Waiting;
                actions.push(Action::HandOverTurn);
            }
            Mode::AutoQuestion | Mode::Latched => {
                actions.extend(self.stop());
                actions.push(Action::FlashDone);
            }
        }
        actions
    }

    /// Heard while reading the text back: go on dictating. The cursor is still
    /// at the end of the inserted words, so whatever is said next continues
    /// them. This only ever adds — correcting what is already there is a job for
    /// the keyboard, or for push-to-talk.
    fn resume_from_review(&mut self) -> Vec<Action> {
        if self.state != State::Review {
            return vec![];
        }
        self.appending_to_review = true;
        self.state = State::Listening;
        vec![Action::CloseMic, Action::OpenMic]
    }

    /// The speech side handed the turn back. Any finished reply does this, not
    /// only one ending in a question: requiring a question mark stranded the
    /// loop whenever a reply happened to end in a full stop, which is most of
    /// them.
    pub fn turn_handed_back(&mut self) -> Vec<Action> {
        if self.state != State::Waiting {
            return vec![];
        }
        self.state = State::Listening;
        vec![Action::OpenMic]
    }

    /// Nothing was said at all after the microphone opened itself: close again
    /// rather than record an empty room. In review the words are already on
    /// screen, so closing costs nothing — Return can still be pressed by hand.
    pub fn idle_timeout(&mut self) -> Vec<Action> {
        if self.state != State::Listening && self.state != State::Review {
            return vec![];
        }
        self.stop()
    }
}

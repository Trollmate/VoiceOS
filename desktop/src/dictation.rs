//! The dictation cycle, in both of its shapes.
//!
//! **Push to talk.** Hold the key, speak, let go, the words appear. One
//! recording, one transcription, done.
//!
//! **Hands free.** Tap the key twice and the microphone stays open with nothing
//! held. You end the dictation by saying so — "send", "stop dictation",
//! "scratch that". Tap three times and it keeps going, dictation after
//! dictation, until you say "stop conversation".
//!
//! The second one cannot work the way the first does. To hear "send" while you
//! are still talking, the audio has to be transcribed *during* the recording.
//! So a short rolling window — the last four seconds — is transcribed every
//! half second or so, purely to watch for command phrases. The text that
//! actually gets inserted still comes from one transcription of the whole
//! recording at the end, which is more accurate than stitching windows
//! together.
//!
//! Transcribing that often would be wasteful, so there is a cheap test first:
//! nobody ends a dictation mid-word, so the window is only transcribed once you
//! have actually stopped talking. That test is an average over a fraction of a
//! second and costs nothing.
//!
//! ## What decides things, and what merely does them
//!
//! None of the rules are in this file. Which phrases are commands, how long the
//! room must be quiet before an ordinary word like "send" counts as one, what a
//! double tap means, what should happen next in each state — all of that is in
//! `voiceos-core`, shared with the macOS app. This file receives a list of
//! actions and carries them out.

use crate::asr::Transcriber;
use crate::audio::Recorder;
use crate::hotkey::{KeyEvent, ReturnMode};
use std::sync::mpsc::{Receiver, Sender};
use std::sync::{Arc, Mutex};
use voiceos_core::commands::Command;
use voiceos_core::config::Config;
use voiceos_core::session::{Action, Mode, Session, State};
use voiceos_core::tap::{DictationMode, TapEvent, TapMachine};

/// What the interface needs to know, so it can show what is happening.
#[derive(Debug, Clone, PartialEq)]
pub enum Status {
    Idle,
    /// The key is being held.
    Listening,
    /// Hands free: the microphone is open with nothing held.
    ListeningHandsFree,
    Transcribing,
    /// The words are on screen, waiting to be sent or added to.
    Reviewing,
    /// Sent, and waiting before the microphone opens again.
    Waiting,
    /// The last thing that was dictated, kept so the window can show it.
    Inserted(String),
    Failed(String),
}

impl Status {
    /// True while the microphone is open, for the level meter and the pill.
    pub fn is_open(&self) -> bool {
        matches!(
            self,
            Status::Listening | Status::ListeningHandsFree | Status::Reviewing
        )
    }
}

pub enum Update {
    Status(Status),
    Tick,
}

/// How long the loop waits after sending before opening the microphone again.
///
/// On macOS this is not a delay at all: the loop waits to be told that the
/// other side has finished replying. There is nothing to be told by here, so a
/// pause it is. Long enough not to catch the tail of your own last sentence,
/// short enough not to feel like a stall.
const LOOP_REOPEN_PAUSE: f64 = 1.2;

pub struct Engine {
    pub recorder: Arc<Mutex<Recorder>>,
    pub status: Arc<Mutex<Status>>,
}

impl Engine {
    pub fn new() -> Self {
        Engine {
            recorder: Arc::new(Mutex::new(Recorder::new())),
            status: Arc::new(Mutex::new(Status::Idle)),
        }
    }

    pub fn status(&self) -> Status {
        self.status.lock().map(|s| s.clone()).unwrap_or(Status::Idle)
    }

    pub fn level(&self) -> f32 {
        self.recorder.lock().map(|r| r.level()).unwrap_or(0.0)
    }

    /// Runs both cycles on one thread for as long as the program lives.
    ///
    /// One thread rather than several on purpose: the recorder, the tap counter
    /// and the conversation state are a single piece of state, and sharing them
    /// across threads would buy nothing but races.
    pub fn run(
        &self,
        keys: Receiver<KeyEvent>,
        updates: Sender<Update>,
        transcriber: Arc<Mutex<Option<Box<dyn Transcriber>>>>,
        config: Arc<Mutex<Config>>,
        speech: crate::tts::Speech,
    ) {
        let mut worker = Worker {
            speech,
            recorder: Arc::clone(&self.recorder),
            status: Arc::clone(&self.status),
            transcriber,
            config,
            updates,
            tap: TapMachine::new(),
            session: Session::new(),
            started: std::time::Instant::now(),
            next_watch_at: f64::MAX,
            reopen_at: f64::MAX,
            pending_review: false,
            pending_text: None,
            captured: Vec::new(),
            speech_heard: false,
            next_speech_check_at: 0.0,
            finishing_by_key: false,
            key_down_at: 0.0,
            parked: None,
            key_finished_at: f64::MIN,
                tap_ended_session: false,
        };
        std::thread::spawn(move || worker.run(keys));
    }
}

struct Worker {
    recorder: Arc<Mutex<Recorder>>,
    status: Arc<Mutex<Status>>,
    transcriber: Arc<Mutex<Option<Box<dyn Transcriber>>>>,
    config: Arc<Mutex<Config>>,
    updates: Sender<Update>,

    speech: crate::tts::Speech,

    tap: TapMachine,
    session: Session,
    started: std::time::Instant,

    /// When the rolling command window should next be examined.
    next_watch_at: f64,
    /// When the loop should open the microphone again after sending.
    reopen_at: f64,
    /// The finish now in progress was asked for by "stop", which holds the
    /// words back to be read rather than sending them.
    pending_review: bool,
    /// The text waiting to be inserted, held between transcribing it and the
    /// core saying how it should go in.
    pending_text: Option<String>,

    /// What the microphone had recorded when the core closed it. Closing takes
    /// the samples out of the recorder, and the transcription that follows
    /// reads them from here.
    captured: Vec<f32>,
    /// Something has actually been said since the microphone opened. Until
    /// then a Return belongs to whatever app is in front.
    speech_heard: bool,
    next_speech_check_at: f64,
    /// The dictation now finishing was ended by a key, not a spoken phrase,
    /// so there is no phrase to strip — "send me the file" keeps its "send".
    finishing_by_key: bool,
    key_down_at: f64,
    /// A hands-free dictation the dictation key interrupted, kept until the
    /// release shows whether that was a tap (finish it) or a hold (drop it).
    parked: Option<Vec<f32>>,
    key_finished_at: f64,
    /// The press now held ended a hands-free dictation. If it turns out to be
    /// a tap, that is all it did: it must not start the next one.
    tap_ended_session: bool,
}

/// How long after a key ends a dictation that further taps are taken as the
/// tail of the same gesture rather than as a double or triple tap.
const KEY_FINISH_GRACE: f64 = 1.5;
/// How often the open microphone is checked for speech, until there is some.
const SPEECH_CHECK_INTERVAL: f64 = 0.25;

impl Worker {
    fn now(&self) -> f64 {
        self.started.elapsed().as_secs_f64()
    }

    fn set_status(&self, status: Status) {
        if let Ok(mut slot) = self.status.lock() {
            *slot = status.clone();
        }
        let _ = self.updates.send(Update::Status(status));
    }

    fn settings(&self) -> Config {
        self.config.lock().map(|c| c.clone()).unwrap_or_default()
    }

    fn run(&mut self, keys: Receiver<KeyEvent>) {
        loop {
            // A short timeout rather than a blocking read. Three things need a
            // regular turn even when no key is touched: the tap counter, so a
            // pending double tap can commit; the rolling command window; and
            // the loop's pause before it opens the microphone again.
            let event = keys.recv_timeout(std::time::Duration::from_millis(60));

            let tap_event = match event {
                Ok(KeyEvent::Down { cleanup }) => {
                    self.key_down_at = self.now();
                    self.tap.key_down(
                        self.now(),
                        if cleanup { DictationMode::Cleanup } else { DictationMode::Normal },
                    )
                }
                Ok(KeyEvent::Up) => self.tap.key_up(self.now()),
                Ok(KeyEvent::Escape) => {
                    self.parked = None;
                    self.tap.cancel()
                }
                Ok(KeyEvent::Return) => {
                    self.finish_by_key();
                    TapEvent::None
                }
                Ok(KeyEvent::ReturnSent) => {
                    // Sent by hand from review: nothing left to listen for.
                    if self.session.is_reviewing() {
                        let actions = self.session.stop();
                        self.perform(actions);
                    }
                    TapEvent::None
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => self.tap.tick(self.now()),
                Err(_) => return,
            };

            self.handle_tap(tap_event);
            self.service_conversation();
            self.update_return_mode();
            let _ = self.updates.send(Update::Tick);
        }
    }

    // -----------------------------------------------------------------------
    // Keys
    // -----------------------------------------------------------------------

    fn handle_tap(&mut self, event: TapEvent) {
        match event {
            TapEvent::HoldStart => {
                // Push to talk always wins. A hands-free mode owns the
                // microphone, so it is closed first — two recorders on one
                // input leaves both stuck — but the key is never ignored.
                //
                // What the hands-free mode had heard is kept rather than
                // dropped: if the key comes straight back up it was a tap, and
                // a tap ends that dictation the same way Return does.
                self.parked = None;
                self.tap_ended_session = self.session.is_active();
                if self.can_finish_by_tap() {
                    self.parked = Some(self.stop_microphone());
                }
                if self.session.is_active() {
                    let actions = self.session.stop();
                    self.perform(actions);
                }
                self.open_microphone();
                self.set_status(Status::Listening);
            }

            TapEvent::HoldEnd => {
                if self.session.is_active() {
                    // The release that ends a multi-tap, already handled.
                    return;
                }
                let ended_session = std::mem::take(&mut self.tap_ended_session);
                let samples = self.stop_microphone();

                if let Some(kept) = self.parked.take() {
                    if self.now() - self.key_down_at < voiceos_core::tap::TAP_WINDOW {
                        // A tap. The sliver push-to-talk caught is nothing; the
                        // dictation it interrupted is what was meant.
                        self.key_finished_at = self.now();
                        self.set_status(Status::Transcribing);
                        let outcome = self.transcribe_and_insert(&kept, DictationMode::Normal, true);
                        self.set_status(outcome);
                        return;
                    }
                }

                // A tap rather than a hold. From rest it starts a hands-free
                // dictation, and the next tap ends it; a tap that just ended
                // one (with nothing said in it) does nothing more.
                if self.now() - self.key_down_at < voiceos_core::tap::TAP_WINDOW {
                    if ended_session {
                        self.set_status(Status::Idle);
                    } else {
                        let actions = self.session.toggle_latched();
                        self.perform(actions);
                    }
                    return;
                }

                self.set_status(Status::Transcribing);
                let outcome = self.transcribe_and_insert(&samples, self.tap.mode, false);
                self.set_status(outcome);
            }

            // A tap that has just ended a dictation is not the first half of a
            // double tap. Without this, finishing one would start another.
            TapEvent::DoubleTap | TapEvent::TripleTap
                if self.now() - self.key_finished_at < KEY_FINISH_GRACE => {}

            TapEvent::DoubleTap => {
                let actions = self.session.toggle_latched();
                self.perform(actions);
            }

            TapEvent::TripleTap => {
                let actions = self.session.toggle_loop();
                self.perform(actions);
            }

            TapEvent::Cancel => {
                self.parked = None;
                if self.session.is_active() {
                    let actions = self.session.stop();
                    self.perform(actions);
                } else {
                    let _ = self.stop_microphone();
                    self.set_status(Status::Idle);
                }
            }

            TapEvent::None => {}
        }
    }

    // -----------------------------------------------------------------------
    // The hands-free loop
    // -----------------------------------------------------------------------

    fn service_conversation(&mut self) {
        if !self.session.is_active() {
            return;
        }
        let now = self.now();

        // The loop's pause after sending, standing in for the moment the other
        // side would have finished replying.
        if now >= self.reopen_at {
            self.reopen_at = f64::MAX;
            let actions = self.session.turn_handed_back();
            self.perform(actions);
            return;
        }

        if now < self.next_watch_at {
            return;
        }
        self.next_watch_at = now + self.session.watch_interval();

        let state = self.session.state();
        if state != State::Listening && state != State::Review {
            return;
        }

        let samples = match self.recorder.lock() {
            Ok(recorder) if recorder.is_recording() => recorder.snapshot(),
            _ => return,
        };

        // Nobody ends a dictation mid-word, so the window is only worth
        // transcribing once the talking has stopped. This test is an average
        // over three tenths of a second and skips the expensive part entirely
        // while you are still speaking, which is most of the time.
        if !voiceos_core::audio::tail_is_silent(
            &samples,
            crate::audio::TARGET_RATE as usize,
            0.3,
            voiceos_core::audio::TAIL_THRESHOLD,
        ) {
            return;
        }

        // Four seconds holds any of the command phrases with room to spare, and
        // keeps each check cheap however long the dictation runs.
        let window_len = (crate::audio::TARGET_RATE as f64
            * voiceos_core::session::WINDOW_SECONDS) as usize;
        let window = &samples[samples.len().saturating_sub(window_len)..];
        if window.len() < crate::audio::TARGET_RATE as usize / 2 {
            return;
        }

        let language = self.settings().language;
        let Some(text) = self.transcribe(window, &language) else { return };

        let reviewing = state == State::Review;
        let detection = voiceos_core::commands::detect(&text, reviewing);
        if detection.command == Command::None {
            return;
        }

        // Some phrases are ordinary words and only count as commands when
        // nothing follows them. The core says how much quiet is required; the
        // microphone is here, so the test happens here.
        if detection.silence_seconds > 0.0
            && !voiceos_core::audio::tail_is_silent(
                &samples,
                crate::audio::TARGET_RATE as usize,
                detection.silence_seconds,
                voiceos_core::audio::TAIL_THRESHOLD,
            )
        {
            return;
        }

        // "stop" on its own ends the dictation without sending it: the words go
        // on screen to be read first.
        self.pending_review = detection.command == Command::Review;
        let actions = self.session.command_heard(detection.command);
        self.perform(actions);
    }

    // -----------------------------------------------------------------------
    // Carrying out what the core decided
    // -----------------------------------------------------------------------

    fn perform(&mut self, actions: Vec<Action>) {
        for action in actions {
            match action {
                Action::OpenMic => {
                    self.open_microphone();
                    self.next_watch_at = self.now() + self.session.watch_interval();
                    self.set_status(Status::ListeningHandsFree);
                }
                Action::OpenMicReviewing => {
                    self.open_microphone();
                    self.next_watch_at = self.now() + self.session.watch_interval();
                    self.set_status(Status::Reviewing);
                }
                Action::CloseMic => {
                    // Kept, not dropped: when the core closes the microphone to
                    // finish, the transcription that follows reads from here.
                    // Throwing these away left it nothing but silence.
                    self.captured = self.stop_microphone();
                }
                Action::TranscribeAll => {
                    self.set_status(Status::Transcribing);
                    self.finish_hands_free();
                }
                Action::InsertText | Action::InsertAppended => {
                    let Some(text) = self.pending_text.take() else { continue };
                    // Continuing a review types on after what is already there,
                    // so the two need the space between them. The core is what
                    // knows this is a continuation.
                    let body = if action == Action::InsertAppended && !text.starts_with(' ') {
                        format!(" {text}")
                    } else {
                        text.clone()
                    };
                    if let Err(error) = crate::insert::insert(&body) {
                        self.set_status(Status::Failed(error.to_string()));
                        let stop = self.session.stop();
                        self.perform(stop);
                        return;
                    }
                    crate::history::append(&text);
                    crate::history::trim_if_needed();

                    // Reading it back is what makes the loop usable without
                    // looking at anything: the words are on screen waiting to be
                    // sent, and now they have been said as well.
                    let settings = self.settings();
                    let reviewing = self.session.state() == State::Review;
                    let should_speak = settings.speech_enabled
                        && ((reviewing && settings.speak_on_review) || settings.speak_dictation);
                    if should_speak {
                        self.speech.speak(
                            &text,
                            &settings.language,
                            &settings.speech_voice,
                            settings.speech_speed,
                        );
                    }

                    self.set_status(Status::Inserted(text));
                }
                Action::PressReturn => crate::insert::press_return(),
                Action::HideIndicator => {
                    self.reopen_at = f64::MAX;
                    self.next_watch_at = f64::MAX;
                    self.set_status(Status::Idle);
                }
                Action::HandOverTurn => {
                    // On macOS this tells the speech side that the turn has
                    // changed hands, and the microphone reopens when the reply
                    // finishes. There is nobody to tell here, so the loop waits
                    // a moment instead.
                    if self.session.mode() == Mode::Loop {
                        self.reopen_at = self.now() + LOOP_REOPEN_PAUSE;
                        self.set_status(Status::Waiting);
                    }
                }
                Action::FlashDone => self.set_status(Status::Idle),
                Action::FlashNothingSaid => {
                    self.set_status(Status::Failed("Nothing was said".into()))
                }
                // Showing the indicator, polling for a turn and recording
                // history have no separate step here: the pill follows the
                // status, there is nobody to poll, and history is written as
                // the text goes in.
                Action::ShowIndicator
                | Action::StartTurnPolling
                | Action::StopTurnPolling
                | Action::RecordHistory => {}
            }
        }
    }

    /// The end of one hands-free dictation: transcribe everything, tidy it,
    /// strip the phrase that ended it, and hand the result back to the core so
    /// it can say what happens next.
    fn finish_hands_free(&mut self) {
        let mut samples = std::mem::take(&mut self.captured);
        samples.extend(self.stop_microphone());
        let config = self.settings();
        let by_key = std::mem::replace(&mut self.finishing_by_key, false);

        if voiceos_core::audio::is_silent(&samples, voiceos_core::audio::SILENCE_THRESHOLD) {
            let actions = self.session.nothing_was_said();
            self.perform(actions);
            return;
        }

        let Some(raw) = self.transcribe(&samples, &config.language) else {
            let actions = self.session.nothing_was_said();
            self.perform(actions);
            return;
        };

        // Whisper hears the command phrase too, so it has to come back off
        // before anything is inserted. A key-ended dictation had no phrase.
        let processed = voiceos_core::text::process(&raw, &config, 0);
        let text = if by_key {
            processed
        } else {
            voiceos_core::commands::strip_command_phrases(&processed)
        };

        if text.trim().is_empty() || voiceos_core::audio::is_phantom(&text) {
            let actions = self.session.nothing_was_said();
            self.perform(actions);
            return;
        }

        // A review was asked for by "stop", and the word itself has to come off
        // the end as well as out of the middle.
        let review = self.pending_review;
        self.pending_review = false;
        let text = if review {
            voiceos_core::commands::strip_trailing_word(&text, voiceos_core::commands::REVIEW_WORD)
        } else {
            text
        };

        self.pending_text = Some(text);
        // The core decides what happens to it: inserted and sent, or inserted
        // and left on screen to be read.
        let actions = self.session.transcript_ready(review);
        self.perform(actions);
    }

    // -----------------------------------------------------------------------
    // Push to talk
    // -----------------------------------------------------------------------

    fn transcribe_and_insert(
        &mut self,
        samples: &[f32],
        mode: DictationMode,
        _hands_free: bool,
    ) -> Status {
        // Silence never reaches whisper. Fed nothing, it does not return an
        // empty string — it invents a phrase, and that phrase lands in your
        // document.
        if voiceos_core::audio::is_silent(samples, voiceos_core::audio::SILENCE_THRESHOLD) {
            return Status::Idle;
        }

        let config = self.settings();
        let Some(raw) = self.transcribe(samples, &config.language) else {
            return Status::Failed("transcription failed".into());
        };
        if voiceos_core::audio::is_phantom(&raw) {
            return Status::Idle;
        }

        // Holding Shift asks for the result plain: lower case, no punctuation.
        let flags = match mode {
            DictationMode::Cleanup => {
                voiceos_core::text::FORCE_LOWERCASE | voiceos_core::text::FORCE_REMOVE_PUNCTUATION
            }
            _ => 0,
        };
        let text = voiceos_core::text::process(&raw, &config, flags);
        if text.trim().is_empty() {
            return Status::Idle;
        }

        match crate::insert::insert(&text) {
            Ok(()) => {
                crate::history::append(&text);
                crate::history::trim_if_needed();
                Status::Inserted(text)
            }
            Err(error) => Status::Failed(error.to_string()),
        }
    }

    // -----------------------------------------------------------------------
    // Plumbing
    // -----------------------------------------------------------------------

    // -----------------------------------------------------------------------
    // Ending by key
    // -----------------------------------------------------------------------

    /// The core says a key may end this dictation, and something has been said.
    fn can_finish_by_key(&self) -> bool {
        self.settings().return_ends_dictation && self.session.can_finish_by_key() && self.speech_heard
    }

    /// The core says a tap of the shortcut may end this dictation, and
    /// something has been said. Unlike Return, this needs no setting.
    fn can_finish_by_tap(&self) -> bool {
        self.session.can_finish_by_key() && self.speech_heard
    }

    /// Return, kept from the app in front. Ends the dictation as "stop
    /// dictation" would, without the phrase and without the wait.
    fn finish_by_key(&mut self) {
        if !self.can_finish_by_key() {
            return;
        }
        self.finishing_by_key = true;
        self.key_finished_at = self.now();
        let actions = self.session.finish(true, false);
        self.perform(actions);
    }

    /// Tells the hook what a Return means right now. Runs every turn of the
    /// loop, so the hook is never more than one turn behind.
    fn update_return_mode(&mut self) {
        let now = self.now();
        if self.session.can_finish_by_key() && !self.speech_heard && now >= self.next_speech_check_at {
            self.next_speech_check_at = now + SPEECH_CHECK_INTERVAL;
            if let Ok(recorder) = self.recorder.lock() {
                if recorder.is_recording() {
                    self.speech_heard = voiceos_core::audio::has_speech(
                        &recorder.snapshot(),
                        crate::audio::TARGET_RATE as usize,
                    );
                }
            }
        }

        let mode = if !self.settings().return_ends_dictation {
            ReturnMode::Pass
        } else if self.can_finish_by_key() {
            ReturnMode::Finish
        } else if self.session.is_reviewing() {
            ReturnMode::Review
        } else {
            ReturnMode::Pass
        };
        crate::hotkey::set_return_mode(mode);
    }

    fn open_microphone(&mut self) {
        self.speech_heard = false;
        self.next_speech_check_at = 0.0;
        // Anything still being said has to stop first, or the microphone opens
        // into the middle of it and records the program talking to itself.
        if self.speech.is_speaking() {
            self.speech.stop();
            std::thread::sleep(std::time::Duration::from_millis(120));
        }
        let device = self.settings().selected_mic_uid;
        let result = match self.recorder.lock() {
            Ok(mut recorder) => recorder.start(&device),
            Err(_) => Err(anyhow::anyhow!("the recorder is busy")),
        };
        match result {
            Ok(()) => crate::hotkey::set_listening(true),
            Err(error) => self.set_status(Status::Failed(error.to_string())),
        }
    }

    fn stop_microphone(&mut self) -> Vec<f32> {
        crate::hotkey::set_listening(false);
        self.recorder
            .lock()
            .map(|mut recorder| recorder.stop())
            .unwrap_or_default()
    }

    fn transcribe(&self, samples: &[f32], language: &str) -> Option<String> {
        let guard = self.transcriber.lock().ok()?;
        let transcriber = guard.as_ref()?;
        match transcriber.transcribe(samples, language) {
            Ok(text) => Some(text),
            Err(error) => {
                eprintln!("transcription failed: {error}");
                None
            }
        }
    }
}

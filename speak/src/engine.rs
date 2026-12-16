//! Speaking.
//!
//! Kokoro, run in Rust with no Python and no ONNX runtime to ship: the model is
//! read as plain weights and executed by `candle`. The usual way to phonemize
//! text for Kokoro is espeak-ng, which is GPL; the crate used here carries its
//! own phonemizer under a permissive licence, so shipping this is unencumbered.
//!
//! Synthesis runs on one thread and playback on another, sentence by sentence:
//! the first sentence plays while the second is being made, so a long reply
//! starts speaking after one sentence's worth of work rather than all of it.
//!
//! `Speech` is the whole surface: ask it to speak, ask it to stop. Swapping
//! Kokoro for something else means rewriting `engine::synthesize` and nothing
//! else. Built without the `kokoro` feature, it reports that it cannot speak.

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, Sender};
use std::sync::{Arc, Mutex};

/// What the speaking thread is asked to do.
pub enum Request {
    Speak { text: String, language: String, voice: String, speed: f32 },
    Stop,
}

#[derive(Debug, Clone, PartialEq)]
pub enum SpeechState {
    /// No model installed, or built without the voice.
    Unavailable(String),
    Idle,
    Loading,
    Generating,
    Speaking,
    Failed(String),
}

impl SpeechState {
    /// One word for the wire protocol and the logs.
    pub fn name(&self) -> &'static str {
        match self {
            SpeechState::Unavailable(_) => "unavailable",
            SpeechState::Idle => "idle",
            SpeechState::Loading => "loading",
            SpeechState::Generating => "generating",
            SpeechState::Speaking => "speaking",
            SpeechState::Failed(_) => "failed",
        }
    }

    pub fn detail(&self) -> Option<String> {
        match self {
            SpeechState::Unavailable(why) | SpeechState::Failed(why) => Some(why.clone()),
            _ => None,
        }
    }
}

/// The handle the rest of the program holds. Cheap to clone; everything it
/// does is send a message, so it is safe to call from an interface thread.
#[derive(Clone)]
pub struct Speech {
    sender: Sender<Request>,
    state: Arc<Mutex<SpeechState>>,
    /// Raised to cut off whatever is being said. Playback checks it between
    /// buffers, so stopping is immediate rather than at the end of a sentence.
    stop_flag: Arc<AtomicBool>,
}

impl Speech {
    pub fn state(&self) -> SpeechState {
        self.state.lock().map(|s| s.clone()).unwrap_or(SpeechState::Idle)
    }

    pub fn is_speaking(&self) -> bool {
        matches!(self.state(), SpeechState::Generating | SpeechState::Speaking)
    }

    /// Says this. Whatever is being said is cut off first: the newest reply is
    /// the one worth hearing, and a queue of stale sentences is the most
    /// annoying thing a talking program can do.
    pub fn speak(&self, text: &str, language: &str, voice: &str, speed: f32) {
        if text.trim().is_empty() {
            return;
        }
        if self.is_speaking() {
            self.stop_flag.store(true, Ordering::Relaxed);
        }
        let _ = self.sender.send(Request::Speak {
            text: text.to_string(),
            language: language.to_string(),
            voice: voice.to_string(),
            speed,
        });
    }

    pub fn stop(&self) {
        self.stop_flag.store(true, Ordering::Relaxed);
        let _ = self.sender.send(Request::Stop);
    }

    /// Starts the speaking thread. The model is loaded the first time something
    /// is said, so a user who never turns the voice on never pays for it.
    pub fn start(model_dir: PathBuf) -> Speech {
        let (sender, receiver) = std::sync::mpsc::channel();
        let state = Arc::new(Mutex::new(SpeechState::Idle));
        let stop_flag = Arc::new(AtomicBool::new(false));

        let worker_state = Arc::clone(&state);
        let worker_stop = Arc::clone(&stop_flag);
        std::thread::spawn(move || run_worker(receiver, worker_state, worker_stop, model_dir));

        Speech { sender, state, stop_flag }
    }
}

/// The voices offered in the settings. The letter pairs are Kokoro's naming:
/// a/b for American or British, f/m for the voice's character.
pub const VOICES: &[(&str, &str)] = &[
    ("af_heart", "Heart — American, warm"),
    ("af_bella", "Bella — American, bright"),
    ("am_michael", "Michael — American, low"),
    ("am_adam", "Adam — American, deep"),
    ("bf_emma", "Emma — British"),
    ("bm_george", "George — British, low"),
];

pub const DEFAULT_VOICE: &str = "af_heart";

/// Takes everything queued and keeps only what matters now: the newest
/// request to speak, unless a stop came after it.
fn newest(first: Request, receiver: &Receiver<Request>) -> Option<(String, String, String, f32)> {
    let mut wanted = match first {
        Request::Speak { text, language, voice, speed } => Some((text, language, voice, speed)),
        Request::Stop => None,
    };
    while let Ok(next) = receiver.try_recv() {
        wanted = match next {
            Request::Speak { text, language, voice, speed } => Some((text, language, voice, speed)),
            Request::Stop => None,
        };
    }
    wanted
}

fn run_worker(
    receiver: Receiver<Request>,
    state: Arc<Mutex<SpeechState>>,
    stop_flag: Arc<AtomicBool>,
    model_dir: PathBuf,
) {
    let set = |value: SpeechState| {
        if let Ok(mut slot) = state.lock() {
            *slot = value;
        }
    };

    if !engine::AVAILABLE {
        set(SpeechState::Unavailable("this build has no voice".into()));
    }

    // Loaded on first use and then kept: loading takes a second or two, and
    // paying that on every reply would make the program feel broken.
    let mut model: Option<engine::Model> = None;

    while let Ok(first) = receiver.recv() {
        let Some((text, language, voice, speed)) = newest(first, &receiver) else {
            continue;
        };
        stop_flag.store(false, Ordering::Relaxed);

        if model.is_none() {
            if !crate::model::is_installed(&model_dir) {
                set(SpeechState::Unavailable("the voice is not installed".into()));
                continue;
            }
            set(SpeechState::Loading);
            match engine::load(&model_dir) {
                Ok(loaded) => model = Some(loaded),
                Err(error) => {
                    set(SpeechState::Failed(error));
                    continue;
                }
            }
        }
        let Some(loaded) = model.as_ref() else { continue };

        set(SpeechState::Generating);

        // Playback on its own thread, fed sentence by sentence. A bound of two
        // keeps synthesis at most one sentence ahead of what is being heard.
        let (chunks, playlist) = std::sync::mpsc::sync_channel::<(Vec<f32>, u32)>(2);
        let player_stop = Arc::clone(&stop_flag);
        let player = std::thread::spawn(move || -> Result<(), String> {
            for (samples, rate) in playlist {
                if player_stop.load(Ordering::Relaxed) {
                    break;
                }
                crate::playback::play(&samples, rate, speed, &player_stop)?;
            }
            Ok(())
        });

        let mut failure = None;
        for sentence in voiceos_core::speakable::sentences(&text) {
            if stop_flag.load(Ordering::Relaxed) {
                break;
            }
            match engine::synthesize(loaded, &sentence, &language, &voice) {
                Ok(chunk) => {
                    if stop_flag.load(Ordering::Relaxed) || chunks.send(chunk).is_err() {
                        break;
                    }
                    set(SpeechState::Speaking);
                }
                Err(error) => {
                    failure = Some(error);
                    break;
                }
            }
        }
        drop(chunks);

        let played = player.join().unwrap_or_else(|_| Err("playback stopped unexpectedly".into()));
        match (failure, played) {
            (Some(error), _) | (None, Err(error)) => set(SpeechState::Failed(error)),
            (None, Ok(())) => set(SpeechState::Idle),
        }
    }
}

#[cfg(feature = "kokoro")]
mod engine {
    use any_tts::{ModelType, SynthesisRequest, TtsConfig, TtsModel};

    pub const AVAILABLE: bool = true;
    pub type Model = Box<dyn TtsModel>;

    pub fn load(model_dir: &std::path::Path) -> Result<Model, String> {
        let config =
            TtsConfig::new(ModelType::Kokoro).with_model_path(model_dir.to_string_lossy().to_string());
        any_tts::load_model(config).map_err(|error| error.to_string())
    }

    /// Text in, samples out, at the model's own rate.
    pub fn synthesize(model: &Model, text: &str, language: &str, voice: &str) -> Result<(Vec<f32>, u32), String> {
        // "auto" is a transcription setting and means nothing here. Kokoro is
        // spoken in English; German replies never reach this point.
        let language = if language.is_empty() || language == "auto" || language == "de" { "en" } else { language };
        let mut request = SynthesisRequest::new(text).with_language(language);
        if !voice.is_empty() {
            request = request.with_voice(voice);
        }
        let audio = model.synthesize(&request).map_err(|error| error.to_string())?;
        Ok((audio.samples, model.sample_rate()))
    }
}

#[cfg(not(feature = "kokoro"))]
mod engine {
    pub const AVAILABLE: bool = false;
    pub type Model = ();

    pub fn load(_model_dir: &std::path::Path) -> Result<Model, String> {
        Err("this build has no voice".into())
    }

    pub fn synthesize(_model: &Model, _text: &str, _language: &str, _voice: &str) -> Result<(Vec<f32>, u32), String> {
        Err("this build has no voice".into())
    }
}

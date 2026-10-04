//! Speaking.
//!
//! Kokoro, run in Rust with no Python and no ONNX runtime to ship: the model is
//! read as plain weights and executed by `candle`. That matters for more than
//! tidiness — the usual way to phonemize text for Kokoro is espeak-ng, which is
//! GPL, and linking it into a program you hand to other people would oblige you
//! to release that program's source as well. The crate used here carries its own
//! phonemizer under a permissive licence, so nothing about shipping this is
//! encumbered.
//!
//! Synthesis happens on its own thread and so does playback. Nothing here ever
//! runs on the interface's thread: a sentence takes a moment to generate, and a
//! window that freezes while the program talks would be worse than silence.
//!
//! ## Changing it
//!
//! `Speech` is the whole surface: load a model directory, ask it to speak, ask
//! it to stop. Swapping Kokoro for something else means rewriting `synthesize`
//! and nothing else. Building without the `speech` feature replaces this file
//! with the stubs at the bottom, and the rest of the program does not notice.

use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender};
use std::sync::{Arc, Mutex};

/// What the speaking thread is asked to do.
pub enum Request {
    /// Say this. Anything already being said is cut off first: a queue of
    /// unwanted sentences is the single most annoying thing a talking program
    /// can do.
    Speak { text: String, language: String, voice: String, speed: f32 },
    Stop,
}

#[derive(Debug, Clone, PartialEq)]
pub enum SpeechState {
    /// No model installed, or built without the speech feature.
    Unavailable(String),
    Idle,
    Loading,
    Generating,
    Speaking,
    Failed(String),
}

/// The handle the rest of the program holds. Cheap to clone, safe to call from
/// the interface: everything it does is send a message.
#[derive(Clone)]
pub struct Speech {
    sender: Sender<Request>,
    state: Arc<Mutex<SpeechState>>,
    /// Raised to cut off whatever is being said. The playback loop checks it
    /// between buffers, so stopping is immediate rather than at the end of the
    /// sentence.
    stop_flag: Arc<std::sync::atomic::AtomicBool>,
}

impl Speech {
    pub fn state(&self) -> SpeechState {
        self.state.lock().map(|s| s.clone()).unwrap_or(SpeechState::Idle)
    }

    pub fn is_speaking(&self) -> bool {
        matches!(self.state(), SpeechState::Generating | SpeechState::Speaking)
    }

    pub fn speak(&self, text: &str, language: &str, voice: &str, speed: f32) {
        if text.trim().is_empty() {
            return;
        }
        let _ = self.sender.send(Request::Speak {
            text: text.to_string(),
            language: language.to_string(),
            voice: voice.to_string(),
            speed,
        });
    }

    pub fn stop(&self) {
        self.stop_flag.store(true, std::sync::atomic::Ordering::Relaxed);
        let _ = self.sender.send(Request::Stop);
    }

    /// Starts the speaking thread. The model is not loaded here — it is loaded
    /// the first time something is actually said, so a user who never turns
    /// speech on never pays for it.
    pub fn start(model_dir: PathBuf) -> Speech {
        let (sender, receiver) = std::sync::mpsc::channel();
        let state = Arc::new(Mutex::new(SpeechState::Idle));
        let stop_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));

        let worker_state = Arc::clone(&state);
        let worker_stop = Arc::clone(&stop_flag);
        std::thread::spawn(move || {
            run_worker(receiver, worker_state, worker_stop, model_dir);
        });

        Speech { sender, state, stop_flag }
    }
}

// ---------------------------------------------------------------------------
// With the speech feature
// ---------------------------------------------------------------------------

#[cfg(feature = "speech")]
mod engine {
    use super::*;
    use any_tts::{ModelType, SynthesisRequest, TtsConfig, TtsModel};

    /// The Kokoro release this is written against, and the files it needs.
    /// Downloading is the crate's own job; this only says what to fetch.
    pub const REPOSITORY: &str = "hexgrad/Kokoro-82M";
    pub const REQUIRED_FILES: &[&str] = &["config.json", "kokoro-v1_0.pth"];
    /// Voices are optional as far as the model is concerned, but without one
    /// there is nothing to speak with, so they are fetched too.
    pub const VOICE_FILES: &[&str] = &[
        "voices/af_heart.pt",
        "voices/af_bella.pt",
        "voices/am_michael.pt",
        "voices/bf_emma.pt",
    ];

    /// The voices offered in the settings. The letter pairs are Kokoro's own
    /// naming: a/b for American or British, f/m for the voice's character.
    pub const VOICES: &[(&str, &str)] = &[
        ("af_heart", "Heart — American, warm"),
        ("af_bella", "Bella — American, bright"),
        ("am_michael", "Michael — American, low"),
        ("bf_emma", "Emma — British"),
    ];

    pub fn model_is_installed(model_dir: &std::path::Path) -> bool {
        REQUIRED_FILES
            .iter()
            .all(|name| model_dir.join(name).is_file())
    }

    /// Fetches the model. Blocking, so callers run it on their own thread.
    pub fn download(model_dir: &std::path::Path) -> Result<(), String> {
        let mut wanted: Vec<&str> = REQUIRED_FILES.to_vec();
        wanted.extend_from_slice(VOICE_FILES);

        let fetched = any_tts::download::download_model(REPOSITORY, &wanted)
            .map_err(|error| error.to_string())?;

        // The crate downloads into its own cache. Copy what came back to where
        // this program keeps things, so uninstalling the program takes the model
        // with it and the Models page can see it.
        std::fs::create_dir_all(model_dir).map_err(|e| e.to_string())?;
        for name in wanted {
            let from = fetched.join(name);
            let to = model_dir.join(name);
            if let Some(parent) = to.parent() {
                std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            if from.is_file() {
                std::fs::copy(&from, &to).map_err(|e| e.to_string())?;
            }
        }
        Ok(())
    }

    pub fn load(model_dir: &std::path::Path) -> Result<Box<dyn TtsModel>, String> {
        let config = TtsConfig::new(ModelType::Kokoro).with_model_path(model_dir.to_string_lossy().to_string());
        any_tts::load_model(config).map_err(|error| error.to_string())
    }

    /// Text in, samples out. The sample rate comes from the model rather than
    /// being assumed.
    pub fn synthesize(
        model: &dyn TtsModel,
        text: &str,
        language: &str,
        voice: &str,
    ) -> Result<(Vec<f32>, u32), String> {
        // "auto" is a transcription setting and means nothing here, so it falls
        // back to English rather than being passed through as a language code.
        let language = if language.is_empty() || language == "auto" { "en" } else { language };

        let mut request = SynthesisRequest::new(text).with_language(language);
        if !voice.is_empty() {
            request = request.with_voice(voice);
        }
        let audio = model.synthesize(&request).map_err(|error| error.to_string())?;
        Ok((audio.samples, model.sample_rate()))
    }
}

#[cfg(feature = "speech")]
pub use engine::{download, model_is_installed, VOICES};

#[cfg(feature = "speech")]
fn run_worker(
    receiver: Receiver<Request>,
    state: Arc<Mutex<SpeechState>>,
    stop_flag: Arc<std::sync::atomic::AtomicBool>,
    model_dir: PathBuf,
) {
    let set = |value: SpeechState| {
        if let Ok(mut slot) = state.lock() {
            *slot = value;
        }
    };

    // Loaded on first use and then kept: loading takes a second or two, and
    // paying that on every sentence would make the program feel broken.
    let mut model: Option<Box<dyn any_tts::TtsModel>> = None;

    while let Ok(request) = receiver.recv() {
        let Request::Speak { text, language, voice, speed } = request else {
            // A stop with nothing being said is not an error, just nothing.
            continue;
        };

        // Anything still queued is stale the moment something new is asked for.
        while receiver.try_recv().is_ok() {}
        stop_flag.store(false, std::sync::atomic::Ordering::Relaxed);

        if model.is_none() {
            if !engine::model_is_installed(&model_dir) {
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
        let (samples, rate) = match engine::synthesize(loaded.as_ref(), &text, &language, &voice) {
            Ok(result) => result,
            Err(error) => {
                set(SpeechState::Failed(error));
                continue;
            }
        };

        set(SpeechState::Speaking);
        // Speed is applied by resampling on the way out rather than asking the
        // model for it: Kokoro has no speed control, and resampling speech by a
        // small factor is inaudible.
        let played = crate::playback::play(&samples, rate, speed, &stop_flag);
        match played {
            Ok(()) => set(SpeechState::Idle),
            Err(error) => set(SpeechState::Failed(error)),
        }
    }
}

// ---------------------------------------------------------------------------
// Without it
// ---------------------------------------------------------------------------

#[cfg(not(feature = "speech"))]
pub const VOICES: &[(&str, &str)] = &[];

#[cfg(not(feature = "speech"))]
pub fn model_is_installed(_model_dir: &std::path::Path) -> bool {
    false
}

#[cfg(not(feature = "speech"))]
pub fn download(_model_dir: &std::path::Path) -> Result<(), String> {
    Err("this build has no speech support".into())
}

/// Built without the speech feature: the thread still exists so the rest of the
/// program needs no conditional code, and it simply reports that it cannot
/// speak.
#[cfg(not(feature = "speech"))]
fn run_worker(
    receiver: Receiver<Request>,
    state: Arc<Mutex<SpeechState>>,
    _stop_flag: Arc<std::sync::atomic::AtomicBool>,
    _model_dir: PathBuf,
) {
    if let Ok(mut slot) = state.lock() {
        *slot = SpeechState::Unavailable("this build has no speech support".into());
    }
    while receiver.recv().is_ok() {}
}

//! VoiceOS for Windows.
//!
//! Hold a key, speak, let go, and the words appear in whatever you were typing
//! in. Everything happens on this machine: the audio never leaves it.
//!
//! ## How the pieces fit together
//!
//! ```text
//!   hotkey.rs      a key went down or came up
//!        |
//!   dictation.rs   decides what that means, using the shared core, and runs
//!        |         the cycle: record, transcribe, clean up, insert
//!        +-- audio.rs      microphone in, 16 kHz mono out
//!        +-- asr.rs        runs whisper over the recording
//!        +-- insert.rs     clipboard and a synthetic paste
//!        |
//!   app.rs         the window: what is happening, models, settings
//! ```
//!
//! The rules — what counts as a tap, how a transcript is tidied up, which
//! spoken phrases are commands — are not in this program at all. They live in
//! `voiceos-core`, a separate Rust library that the macOS version also uses, so
//! both behave identically and neither can drift away from the other.
//!
//! ## Building it
//!
//! `cargo run --release` is enough. There is no C++ toolchain to install and
//! nothing to download at build time. The speech model is fetched by the
//! program itself, from its Models page, on first run.
//!
//! ## Making it yours
//!
//! Each file says at the top what it is for and what to replace if you want it
//! to behave differently. The most likely places to start:
//!
//! - `models.rs`   what appears on the Models page. One struct literal each.
//! - `app.rs`      the window. Plain immediate-mode code, no layout files.
//! - `hotkey.rs`   which keys can start a dictation.
//! - `asr.rs`      swap the whisper subprocess for an in-process one.

// Windows opens a console window behind any program built as a console
// application. This says it is a desktop program, in release builds only, so a
// debug build still prints where you can see it.
#![cfg_attr(all(windows, not(debug_assertions)), windows_subsystem = "windows")]

mod app;
mod asr;
mod audio;
mod dictation;
mod history;
mod hotkey;
mod insert;
#[cfg(target_os = "linux")]
mod linux;
mod models;
mod overlay;
mod paths;
mod tts;

use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use voiceos_core::config::Config;

fn main() -> eframe::Result<()> {
    // One copy at a time: a second one would watch the same key and paste
    // everything twice. If one is already running, it is brought forward.
    let port = voiceos_speak::protocol::port();
    let toggle = std::env::args().any(|a| a == "--toggle");
    if voiceos_speak::protocol::send(&voiceos_speak::protocol::Command::Status, port).is_some() {
        let command = if toggle { voiceos_speak::protocol::Command::Tap } else { voiceos_speak::protocol::Command::Show };
        let _ = voiceos_speak::protocol::send(&command, port);
        return Ok(());
    }
    if toggle {
        // Nothing running to tap: start normally, and the shortcut works next time.
        eprintln!("VoiceOS was not running; starting it");
    }
    // Started at login: begin minimised, with the key already working.
    let start_minimized = std::env::args().any(|a| a == "--background");

    // Settings live in one JSON file that the shared core owns, so the Windows
    // and macOS versions read and write exactly the same shape.
    let config = Arc::new(Mutex::new(Config::load(&paths::settings_path())));

    // Whatever whisper program and model are already installed. Both may be
    // missing on a first run, which is why the window sends you to the Models
    // page rather than letting you press a key that would do nothing.
    let transcriber: Arc<Mutex<Option<Box<dyn asr::Transcriber>>>> = Arc::new(Mutex::new(
        match (
            asr::WhisperCli::locate(&paths::config_dir()),
            models::first_transcription_model(&paths::model_dir()),
        ) {
            (Some(program), Some(model)) => {
                Some(Box::new(asr::WhisperCli::new(program, model)) as Box<dyn asr::Transcriber>)
            }
            _ => None,
        },
    ));

    let (key_sender, key_receiver) = mpsc::channel();
    let (update_sender, update_receiver) = mpsc::channel();

    let shortcut = config
        .lock()
        .map(|c| hotkey::Shortcut::from_settings(&c.hotkey))
        .unwrap_or(hotkey::Shortcut::DEFAULT);
    hotkey::start(shortcut, key_sender);

    // The speaking thread. It exists whether or not speech is switched on: it
    // costs nothing while idle, and the model is only loaded the first time
    // something is actually said.
    let speech = tts::Speech::start(paths::model_dir().join("Kokoro-82M"));

    // The local voice server: Claude Code's hook hands replies to it. A port
    // already taken means another copy of VoiceOS is running, which then
    // speaks instead; nothing here depends on owning it.
    let voice_settings = Arc::new(Mutex::new(
        config.lock().map(|c| app::voice_settings_from(&c)).unwrap_or_default(),
    ));
    if let Err(error) = voiceos_speak::protocol::serve(
        speech.clone(),
        Arc::clone(&voice_settings),
        port,
    ) {
        eprintln!("the voice server could not start: {error}");
    }

    // `voiceos --toggle` (bound to a desktop shortcut under Wayland) reaches
    // this copy as a tap of the dictation shortcut.
    std::thread::spawn(|| loop {
        if voiceos_speak::protocol::TAP_REQUESTED.swap(false, std::sync::atomic::Ordering::Relaxed) {
            hotkey::tap();
        }
        std::thread::sleep(std::time::Duration::from_millis(30));
    });

    let engine = dictation::Engine::new();
    engine.run(
        key_receiver,
        update_sender,
        Arc::clone(&transcriber),
        Arc::clone(&config),
        speech.clone(),
    );

    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_inner_size([880.0, 620.0])
            .with_min_inner_size([720.0, 480.0])
            .with_title("VoiceOS"),
        ..Default::default()
    };

    eframe::run_native(
        "VoiceOS",
        options,
        Box::new(move |_cc| {
            Ok(Box::new(app::App::new(
                config,
                engine,
                update_receiver,
                transcriber,
                speech,
                voice_settings,
                start_minimized,
            )) as Box<dyn eframe::App>)
        }),
    )
}

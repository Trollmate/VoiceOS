//! The model catalogue, and downloading from it.
//!
//! Nothing large ships inside the installer. The application arrives small and
//! fetches what it needs on first run, which keeps the download you hand to
//! someone under twenty megabytes instead of half a gigabyte.
//!
//! ## Changing what is on offer
//!
//! Everything the user can install is in `catalogue()` below. Add an entry and
//! it appears in the Models page with its own download button — no other file
//! needs touching. A bigger whisper model, a different voice, your own
//! fine-tune: one struct literal each.

use anyhow::{anyhow, Result};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// Speech recognition. The application cannot do anything without one.
    Transcription,
    /// The whisper.cpp command line program that runs a transcription model.
    Engine,
    /// Speech synthesis, only needed for conversation mode.
    Voice,
}

#[derive(Debug, Clone)]
pub struct Model {
    pub id: &'static str,
    pub name: &'static str,
    pub description: &'static str,
    pub kind: Kind,
    pub url: &'static str,
    /// The name it is saved under. Also how the app finds it later.
    pub file_name: &'static str,
    /// Roughly, for the interface. The real size comes from the server.
    pub approximate_bytes: u64,
    /// True for the one thing a first-time user should install.
    pub recommended: bool,
}

/// Everything on offer. Edit freely: the interface is generated from this list.
pub fn catalogue() -> Vec<Model> {
    vec![
        Model {
            id: "whisper-base",
            name: "Whisper Base",
            description: "Good accuracy, near-instant. The right starting point for most people.",
            kind: Kind::Transcription,
            url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin",
            file_name: "ggml-base.bin",
            approximate_bytes: 147_000_000,
            recommended: true,
        },
        Model {
            id: "whisper-small",
            name: "Whisper Small",
            description: "Noticeably better with accents and languages other than English. Still fast.",
            kind: Kind::Transcription,
            url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin",
            file_name: "ggml-small.bin",
            approximate_bytes: 488_000_000,
            recommended: false,
        },
        Model {
            id: "whisper-medium",
            name: "Whisper Medium",
            description: "The most accurate of these, with a delay you will feel on a slower machine.",
            kind: Kind::Transcription,
            url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin",
            file_name: "ggml-medium.bin",
            approximate_bytes: 1_530_000_000,
            recommended: false,
        },
        Model {
            id: "kokoro",
            name: "Kokoro (English voice)",
            description: "Speech for conversation mode. Not needed for dictation.",
            kind: Kind::Voice,
            url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx",
            file_name: "kokoro-v1.0.onnx",
            approximate_bytes: 326_000_000,
            recommended: false,
        },
        Model {
            id: "kokoro-voices",
            name: "Kokoro voice pack",
            description: "The voices Kokoro speaks with. Install alongside Kokoro.",
            kind: Kind::Voice,
            url: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin",
            file_name: "voices-v1.0.bin",
            approximate_bytes: 28_000_000,
            recommended: false,
        },
    ]
}

pub fn installed(model_dir: &Path, model: &Model) -> bool {
    let path = model_dir.join(model.file_name);
    // A zero-length file is a download that died on its way in.
    std::fs::metadata(&path).map(|m| m.len() > 0).unwrap_or(false)
}

/// True when at least one transcription model is present. Until this is true
/// the application cannot transcribe anything, and the interface says so
/// instead of letting you press a key that will do nothing.
pub fn has_transcription_model(model_dir: &Path) -> bool {
    catalogue()
        .iter()
        .filter(|m| m.kind == Kind::Transcription)
        .any(|m| installed(model_dir, m))
}

/// The first transcription model found, in catalogue order.
pub fn first_transcription_model(model_dir: &Path) -> Option<PathBuf> {
    catalogue()
        .iter()
        .filter(|m| m.kind == Kind::Transcription)
        .find(|m| installed(model_dir, m))
        .map(|m| model_dir.join(m.file_name))
}

// ---------------------------------------------------------------------------
// Downloading
// ---------------------------------------------------------------------------

/// A download in flight. The interface reads these on every frame; the worker
/// thread writes them. Atomics rather than a lock, because a lock held across a
/// slow network read would stall the whole window.
#[derive(Debug, Default)]
pub struct Progress {
    pub downloaded: AtomicU64,
    pub total: AtomicU64,
    pub finished: AtomicBool,
    pub cancelled: AtomicBool,
    /// Set when it went wrong. Read once the download has finished.
    pub error: std::sync::Mutex<Option<String>>,
}

impl Progress {
    pub fn fraction(&self) -> f32 {
        let total = self.total.load(Ordering::Relaxed);
        if total == 0 {
            return 0.0;
        }
        (self.downloaded.load(Ordering::Relaxed) as f64 / total as f64) as f32
    }

    pub fn failed(&self) -> Option<String> {
        self.error.lock().ok().and_then(|e| e.clone())
    }
}

/// Starts a download on its own thread and returns the handle the interface
/// watches. Cancelling is co-operative: set `cancelled` and the worker stops at
/// its next chunk and removes the partial file.
pub fn start_download(model: &Model, model_dir: &Path) -> Arc<Progress> {
    let progress = Arc::new(Progress::default());
    let worker = Arc::clone(&progress);
    let url = model.url.to_string();
    let destination = model_dir.join(model.file_name);
    let approximate = model.approximate_bytes;

    std::thread::spawn(move || {
        let result = download(&url, &destination, &worker, approximate);
        if let Err(error) = result {
            // Never leave a half-written model behind: a truncated file loads
            // and then fails in a way that looks like a bug in the app.
            let _ = std::fs::remove_file(&destination);
            if let Ok(mut slot) = worker.error.lock() {
                *slot = Some(error.to_string());
            }
        }
        worker.finished.store(true, Ordering::Relaxed);
    });

    progress
}

fn download(url: &str, destination: &Path, progress: &Progress, approximate: u64) -> Result<()> {
    if let Some(parent) = destination.parent() {
        std::fs::create_dir_all(parent)?;
    }

    // The system's own TLS is used rather than a bundled one: on Windows that
    // means the machine's certificate store, so a company proxy that would
    // otherwise break the download simply works.
    let agent = ureq::Agent::config_builder()
        .tls_config(
            ureq::tls::TlsConfig::builder()
                .provider(ureq::tls::TlsProvider::NativeTls)
                .build(),
        )
        .build()
        .new_agent();

    let response = agent
        .get(url)
        .call()
        .map_err(|e| anyhow!("could not reach the server: {e}"))?;

    let total = response
        .headers()
        .get("content-length")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<u64>().ok())
        .unwrap_or(approximate);
    progress.total.store(total, Ordering::Relaxed);

    // Written under a temporary name and renamed only once complete, so an
    // interrupted download can never be mistaken for an installed model.
    let temporary = destination.with_extension("partial");
    let mut file = std::fs::File::create(&temporary)?;
    let mut reader = response.into_body().into_reader();
    let mut buffer = vec![0u8; 1 << 16];

    loop {
        if progress.cancelled.load(Ordering::Relaxed) {
            drop(file);
            let _ = std::fs::remove_file(&temporary);
            return Err(anyhow!("cancelled"));
        }
        let read = reader.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        file.write_all(&buffer[..read])?;
        progress.downloaded.fetch_add(read as u64, Ordering::Relaxed);
    }

    file.flush()?;
    drop(file);
    std::fs::rename(&temporary, destination)?;
    Ok(())
}

/// Human-readable size, for the interface.
pub fn format_bytes(bytes: u64) -> String {
    const UNIT: f64 = 1024.0;
    let bytes = bytes as f64;
    if bytes < UNIT * UNIT {
        format!("{:.0} KB", bytes / UNIT)
    } else if bytes < UNIT * UNIT * UNIT {
        format!("{:.0} MB", bytes / (UNIT * UNIT))
    } else {
        format!("{:.1} GB", bytes / (UNIT * UNIT * UNIT))
    }
}

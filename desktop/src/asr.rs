//! Turning recorded audio into text.
//!
//! This runs the `whisper-cli` program from whisper.cpp as a separate process,
//! the same way the macOS app has always done. It is not the fastest possible
//! arrangement — the audio goes out to a file and the model is loaded on every
//! call — but it has one large advantage: no part of this program has to be
//! compiled against whisper, so anyone can build it with nothing but Rust.
//!
//! ## Making it faster
//!
//! If you are comfortable with a C++ toolchain, replacing this with the
//! `whisper-rs` crate keeps the model resident between dictations and removes
//! the file round-trip. `Transcriber` is deliberately a small trait so that the
//! swap touches this file only.

use anyhow::{anyhow, Result};
use std::path::{Path, PathBuf};
use std::process::Command;

pub trait Transcriber: Send {
    fn transcribe(&self, samples: &[f32], language: &str) -> Result<String>;
}

pub struct WhisperCli {
    program: PathBuf,
    model: PathBuf,
}

impl WhisperCli {
    pub fn new(program: PathBuf, model: PathBuf) -> Self {
        WhisperCli { program, model }
    }

    /// Looks for whisper-cli in the obvious places: beside this program, in a
    /// `whisper` folder next to it, and in the configuration directory. Returns
    /// nothing when it is not installed, and the interface then asks for it.
    pub fn locate(config_dir: &Path) -> Option<PathBuf> {
        let name = if cfg!(windows) { "whisper-cli.exe" } else { "whisper-cli" };

        let mut candidates: Vec<PathBuf> = Vec::new();
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                candidates.push(dir.join(name));
                candidates.push(dir.join("whisper").join(name));
            }
        }
        candidates.push(config_dir.join(name));
        candidates.push(config_dir.join("whisper").join(name));

        candidates.into_iter().find(|path| path.is_file())
    }
}

impl WhisperCli {
    /// One whisper-cli run.
    ///
    /// `report_detection` drops `--no-prints`, which is what lets whisper's own
    /// "auto-detected language" line reach stderr where it can be read back.
    /// The transcript itself always arrives on stdout, so nothing else changes.
    fn run(&self, wav: &Path, language: &str, report_detection: bool) -> Result<(String, String)> {
        // Leave two cores for the rest of the machine, so a long transcription
        // does not make the desktop stutter.
        // A small machine gets every core it has: two cores minus two is none.
        let threads = std::thread::available_parallelism()
            .map(|n| if n.get() > 4 { n.get() - 2 } else { n.get() })
            .unwrap_or(4);

        let mut command = Command::new(&self.program);
        command
            .arg("-m").arg(&self.model)
            .arg("-f").arg(wav)
            .arg("-l").arg(language)
            .arg("-t").arg(threads.to_string())
            .arg("--no-timestamps");
        if !report_detection {
            command.arg("--no-prints");
        }
        // The Linux build is whisper-cli plus its libraries in one folder, and
        // picks the best CPU variant at run time from the same folder.
        #[cfg(target_os = "linux")]
        if let Some(dir) = self.program.parent() {
            command.env("LD_LIBRARY_PATH", dir);
        }

        let output = command
            .output()
            .map_err(|e| anyhow!("whisper-cli could not be started: {e}"))?;

        let log = String::from_utf8_lossy(&output.stderr).to_string();
        if !output.status.success() {
            let tail: String = log.chars().rev().take(300).collect::<String>().chars().rev().collect();
            return Err(anyhow!("whisper-cli failed: {tail}"));
        }

        let raw = String::from_utf8_lossy(&output.stdout).to_string();
        Ok((raw, log))
    }
}

impl Transcriber for WhisperCli {
    fn transcribe(&self, samples: &[f32], language: &str) -> Result<String> {
        if !self.program.is_file() {
            return Err(anyhow!("whisper-cli was not found at {}", self.program.display()));
        }
        if !self.model.is_file() {
            return Err(anyhow!("no transcription model is installed"));
        }

        let wav = crate::paths::scratch_dir().join(format!(
            "dictation-{}.wav",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        crate::audio::write_wav(samples, &wav)?;

        let language = voiceos_core::lang::normalize(language);
        let result = self.transcribe_file(&wav, language);
        let _ = std::fs::remove_file(&wav);
        result
    }
}

impl WhisperCli {
    /// Auto-detect costs nothing extra in the ordinary case: whisper reports
    /// what it settled on, and when that is English or German the transcript
    /// stands. Only a detection outside those two pays for a second pass with
    /// the nearer of the two forced — which matters because whisper does not
    /// just label the audio with the language it picked, it decodes in it.
    fn transcribe_file(&self, wav: &Path, language: &str) -> Result<String> {
        if language != "auto" {
            let (raw, _) = self.run(wav, language, false)?;
            return Ok(voiceos_core::text::clean_transcript(&raw));
        }

        let (raw, log) = self.run(wav, "auto", true)?;
        match voiceos_core::lang::detected_language(&log) {
            Some(detected) if !voiceos_core::lang::is_dictation_language(&detected) => {
                let forced = voiceos_core::lang::fallback_language(&detected);
                let (raw, _) = self.run(wav, forced, false)?;
                Ok(voiceos_core::text::clean_transcript(&raw))
            }
            // The shared core strips whisper's bracketed annotations and
            // collapses its spacing, exactly as it does on macOS.
            _ => Ok(voiceos_core::text::clean_transcript(&raw)),
        }
    }
}

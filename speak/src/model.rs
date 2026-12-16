//! The Kokoro files: which ones, where from, and fetching them.
//!
//! Every file is pinned to one revision of the official repository and checked
//! against the SHA-256 Hugging Face records for it. A file that does not match
//! is thrown away rather than used.

use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

pub const REPOSITORY: &str = "hexgrad/Kokoro-82M";
/// The commit the hashes below belong to. Moving to a newer Kokoro means
/// changing this and every hash together.
pub const REVISION: &str = "f3ff3571791e39611d31c381e3a41a3af07b4987";

pub struct ModelFile {
    pub path: &'static str,
    pub size: u64,
    pub sha256: &'static str,
}

pub const FILES: &[ModelFile] = &[
    ModelFile { path: "config.json", size: 2351, sha256: "5abb01e2403b072bf03d04fde160443e209d7a0dad49a423be15196b9b43c17f" },
    ModelFile { path: "kokoro-v1_0.pth", size: 327212226, sha256: "496dba118d1a58f5f3db2efc88dbdc216e0483fc89fe6e47ee1f2c53f18ad1e4" },
    ModelFile { path: "voices/af_heart.pt", size: 523425, sha256: "0ab5709b8ffab19bfd849cd11d98f75b60af7733253ad0d67b12382a102cb4ff" },
    ModelFile { path: "voices/af_bella.pt", size: 523425, sha256: "8cb64e02fcc8de0327a8e13817e49c76c945ecf0052ceac97d3081480e8e48d6" },
    ModelFile { path: "voices/am_michael.pt", size: 523435, sha256: "9a443b79a4b22489a5b0ab7c651a0bcd1a30bef675c28333f06971abbd47bd37" },
    ModelFile { path: "voices/am_adam.pt", size: 523420, sha256: "ced7e284aba12472891be1da3ab34db84cc05cc02b5889535796dbf2d8b0cb34" },
    ModelFile { path: "voices/bf_emma.pt", size: 523420, sha256: "d0a423deabf4a52b4f49318c51742c54e21bb89bbbe9a12141e7758ddb5da701" },
    ModelFile { path: "voices/bm_george.pt", size: 523430, sha256: "f1bc812213dc59774769e5c80004b13eeb79bd78130b11b2d7f934542dab811b" },
];

/// Everything together, for a progress bar.
pub fn total_size() -> u64 {
    FILES.iter().map(|f| f.size).sum()
}

/// Present with the right size. The hash is checked when downloading, not on
/// every start: hashing 330 MB at launch would be a visible delay.
pub fn is_installed(model_dir: &Path) -> bool {
    FILES.iter().all(|file| present(model_dir, file))
}

fn present(model_dir: &Path, file: &ModelFile) -> bool {
    std::fs::metadata(model_dir.join(file.path)).map(|m| m.len() == file.size).unwrap_or(false)
}

/// Where the model lives unless told otherwise: beside the dictation models.
pub fn default_dir() -> PathBuf {
    #[cfg(windows)]
    let base = std::env::var_os("APPDATA").map(|p| PathBuf::from(p).join("VoiceOS"));
    #[cfg(target_os = "macos")]
    let base = std::env::var_os("HOME").map(|p| PathBuf::from(p).join("Library/Application Support/VoiceOS Win"));
    #[cfg(all(not(windows), not(target_os = "macos")))]
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|p| PathBuf::from(p).join(".config")))
        .map(|p| p.join("VoiceOS"));
    base.unwrap_or_else(|| PathBuf::from(".")).join("models").join("Kokoro-82M")
}

/// Fetches whatever is missing. `progress` hears (bytes so far, bytes in all)
/// and returns false to cancel. Blocking: run it on its own thread.
pub fn download(model_dir: &Path, mut progress: impl FnMut(u64, u64) -> bool) -> Result<(), String> {
    let total = total_size();
    let mut done: u64 = FILES.iter().filter(|f| present(model_dir, f)).map(|f| f.size).sum();
    if !progress(done, total) {
        return Err("cancelled".into());
    }

    let agent = ureq::Agent::config_builder()
        .tls_config(ureq::tls::TlsConfig::builder().provider(ureq::tls::TlsProvider::NativeTls).build())
        .build()
        .new_agent();

    for file in FILES.iter().filter(|f| !present(model_dir, f)) {
        let url = format!("https://huggingface.co/{REPOSITORY}/resolve/{REVISION}/{}", file.path);
        let destination = model_dir.join(file.path);
        if let Some(parent) = destination.parent() {
            std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        // Written under a temporary name and renamed only once verified, so an
        // interrupted or tampered download is never mistaken for the model.
        let partial = destination.with_extension("partial");
        let response = agent.get(&url).call().map_err(|e| format!("could not reach Hugging Face: {e}"))?;
        let mut reader = response.into_body().into_reader();
        let mut out = std::fs::File::create(&partial).map_err(|e| e.to_string())?;
        let mut hasher = Sha256::new();
        let mut buffer = vec![0u8; 1 << 16];
        loop {
            let read = reader.read(&mut buffer).map_err(|e| format!("download interrupted: {e}"))?;
            if read == 0 {
                break;
            }
            hasher.update(&buffer[..read]);
            out.write_all(&buffer[..read]).map_err(|e| e.to_string())?;
            done += read as u64;
            if !progress(done.min(total), total) {
                drop(out);
                let _ = std::fs::remove_file(&partial);
                return Err("cancelled".into());
            }
        }
        out.flush().map_err(|e| e.to_string())?;
        drop(out);

        let digest: String = hasher.finalize().iter().map(|b| format!("{b:02x}")).collect();
        if digest != file.sha256 {
            let _ = std::fs::remove_file(&partial);
            return Err(format!("{} did not match its checksum and was discarded", file.path));
        }
        std::fs::rename(&partial, &destination).map_err(|e| e.to_string())?;
    }
    Ok(())
}

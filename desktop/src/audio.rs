//! Capturing the microphone.
//!
//! Whisper wants 32-bit float, mono, 16 kHz. Sound cards offer almost anything
//! but that, so every incoming buffer is mixed down to one channel and
//! resampled on the way through.
//!
//! `cpal` is used rather than the Windows audio API directly: it is the same
//! code on every platform, it is well travelled, and it means this file can be
//! worked on from a Mac. If you need something cpal cannot express — exclusive
//! mode, a specific buffer size, loopback capture of system audio — this is the
//! file to replace, and nothing else needs to change.

use anyhow::{anyhow, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::sync::{Arc, Mutex};

/// What whisper expects. Do not change without changing the transcriber too.
pub const TARGET_RATE: u32 = 16_000;

pub struct Recorder {
    stream: Option<cpal::Stream>,
    /// Everything captured since recording started.
    samples: Arc<Mutex<Vec<f32>>>,
    /// The loudest recent moment, for the level meter. Written by the audio
    /// thread, read by the interface.
    level: Arc<Mutex<f32>>,
}

impl Default for Recorder {
    fn default() -> Self {
        Recorder::new()
    }
}

impl Recorder {
    pub fn new() -> Self {
        Recorder {
            stream: None,
            samples: Arc::new(Mutex::new(Vec::new())),
            level: Arc::new(Mutex::new(0.0)),
        }
    }

    pub fn is_recording(&self) -> bool {
        self.stream.is_some()
    }

    /// The current input level, 0 to 1, for the waveform.
    pub fn level(&self) -> f32 {
        self.level.lock().map(|l| *l).unwrap_or(0.0)
    }

    /// Everything captured so far, without stopping.
    pub fn snapshot(&self) -> Vec<f32> {
        self.samples.lock().map(|s| s.clone()).unwrap_or_default()
    }

    /// Lists what the user can choose from in the settings page.
    pub fn input_devices() -> Vec<String> {
        let host = cpal::default_host();
        host.input_devices()
            .map(|devices| {
                devices
                    .filter_map(|d| d.description().ok().map(|d| d.name().to_string()))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Opens the microphone and begins capturing.
    ///
    /// `preferred` is a device name from the settings; an empty string, or a
    /// name that is no longer plugged in, falls back to the system default
    /// rather than failing. A microphone that vanished should not stop the
    /// program working.
    pub fn start(&mut self, preferred: &str) -> Result<()> {
        if self.stream.is_some() {
            return Ok(());
        }

        let host = cpal::default_host();
        let device = Self::pick_device(&host, preferred)
            .ok_or_else(|| anyhow!("no microphone is available"))?;
        let config = device.default_input_config()?;
        let source_rate = config.sample_rate();
        let channels = config.channels() as usize;

        if let Ok(mut samples) = self.samples.lock() {
            samples.clear();
        }

        let samples = Arc::clone(&self.samples);
        let level = Arc::clone(&self.level);

        let stream = device.build_input_stream(
            config.config(),
            move |data: &[f32], _: &cpal::InputCallbackInfo| {
                let mono = mix_to_mono(data, channels);
                let resampled = resample(&mono, source_rate, TARGET_RATE);

                let peak = resampled.iter().fold(0.0f32, |m, s| m.max(s.abs()));
                if let Ok(mut level) = level.lock() {
                    // Fall back slowly so the meter reads smoothly rather than
                    // flickering on every buffer.
                    *level = peak.max(*level * 0.82);
                }
                if let Ok(mut samples) = samples.lock() {
                    samples.extend_from_slice(&resampled);
                }
            },
            |error| eprintln!("audio input error: {error}"),
            None,
        )?;

        stream.play()?;
        self.stream = Some(stream);
        Ok(())
    }

    /// Stops and hands back everything that was captured.
    pub fn stop(&mut self) -> Vec<f32> {
        self.stream = None;
        if let Ok(mut level) = self.level.lock() {
            *level = 0.0;
        }
        match self.samples.lock() {
            Ok(mut samples) => std::mem::take(&mut *samples),
            Err(_) => Vec::new(),
        }
    }

    fn pick_device(host: &cpal::Host, preferred: &str) -> Option<cpal::Device> {
        if !preferred.is_empty() {
            if let Ok(devices) = host.input_devices() {
                for device in devices {
                    let matches = device
                        .description()
                        .map(|d| d.name() == preferred)
                        .unwrap_or(false);
                    if matches {
                        return Some(device);
                    }
                }
            }
        }
        host.default_input_device()
    }
}

/// Averages the channels together. Whisper hears one channel, and averaging
/// keeps quiet speech that happens to sit on one side of a stereo pair.
fn mix_to_mono(data: &[f32], channels: usize) -> Vec<f32> {
    if channels <= 1 {
        return data.to_vec();
    }
    data.chunks(channels)
        .map(|frame| frame.iter().sum::<f32>() / frame.len() as f32)
        .collect()
}

/// Linear resampling.
///
/// Deliberately the simplest thing that works. Speech recognition is far more
/// tolerant of resampling artefacts than music is, and a better resampler costs
/// a dependency and latency for no accuracy anyone can measure. If you disagree,
/// this function is the only thing to replace.
fn resample(input: &[f32], from: u32, to: u32) -> Vec<f32> {
    if from == to || input.is_empty() {
        return input.to_vec();
    }
    let ratio = from as f64 / to as f64;
    let out_len = ((input.len() as f64) / ratio).floor() as usize;
    let mut out = Vec::with_capacity(out_len);

    for index in 0..out_len {
        let position = index as f64 * ratio;
        let left = position.floor() as usize;
        let right = (left + 1).min(input.len() - 1);
        let fraction = (position - left as f64) as f32;
        out.push(input[left] * (1.0 - fraction) + input[right] * fraction);
    }
    out
}

/// Writes samples where the transcriber can read them.
pub fn write_wav(samples: &[f32], path: &std::path::Path) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let spec = hound::WavSpec {
        channels: 1,
        sample_rate: TARGET_RATE,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut writer = hound::WavWriter::create(path, spec)?;
    for sample in samples {
        let clamped = sample.clamp(-1.0, 1.0);
        writer.write_sample((clamped * i16::MAX as f32) as i16)?;
    }
    writer.finalize()?;
    Ok(())
}

//! Playing samples out of the speakers.
//!
//! Deliberately separate from synthesis: what makes sound is a different
//! concern from what makes words, and this is the file to replace if you want
//! the audio to go somewhere else — a virtual cable, a specific device, a file
//! on disk.
//!
//! Uses `cpal`, the same library the microphone side uses, so there is one
//! audio dependency rather than two.

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Plays `samples` and returns once they have finished, or as soon as `stop` is
/// raised.
///
/// Blocking on purpose. It is called from the speaking thread, which has
/// nothing else to do while a sentence is being said, and a blocking call is far
/// easier to reason about than a callback that has to signal completion.
pub fn play(samples: &[f32], sample_rate: u32, speed: f32, stop: &Arc<AtomicBool>) -> Result<(), String> {
    if samples.is_empty() {
        return Ok(());
    }

    let host = cpal::default_host();
    let device = host
        .default_output_device()
        .ok_or_else(|| "there is no audio output device".to_string())?;
    let config = device
        .default_output_config()
        .map_err(|error| error.to_string())?;

    let out_rate = config.sample_rate();
    let channels = config.channels() as usize;

    // Two conversions at once: the model's rate to the device's, and the speed
    // the user asked for. Speeding speech up by resampling shifts the pitch a
    // little, which at the range offered here is not audible.
    let effective_rate = (sample_rate as f32 * speed.clamp(0.5, 2.0)) as u32;
    let prepared = resample(samples, effective_rate, out_rate);

    let cursor = Arc::new(Mutex::new(0usize));
    let finished = Arc::new(AtomicBool::new(false));

    let data = Arc::new(prepared);
    // Most devices take f32, but not all: an ALSA or PipeWire default can be
    // 16-bit. The callback is the same either way, with the sample converted
    // on the way out.
    let stream = match config.sample_format() {
        cpal::SampleFormat::I16 => build::<i16>(&device, &config.config(), channels, &data, &cursor, &finished, stop)?,
        cpal::SampleFormat::U16 => build::<u16>(&device, &config.config(), channels, &data, &cursor, &finished, stop)?,
        cpal::SampleFormat::I32 => build::<i32>(&device, &config.config(), channels, &data, &cursor, &finished, stop)?,
        _ => build::<f32>(&device, &config.config(), channels, &data, &cursor, &finished, stop)?,
    };

    stream.play().map_err(|error| error.to_string())?;

    // Waiting rather than sleeping for the clip's length: the two drift apart on
    // a device with a different clock, and the difference is audible as a
    // truncated final word.
    while !finished.load(Ordering::Relaxed) {
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    // A moment for the last buffer to reach the speakers before the stream is
    // dropped, which would otherwise clip the ending.
    std::thread::sleep(std::time::Duration::from_millis(80));
    Ok(())
}

/// The same linear resampling the capture side uses, for the same reason: at
/// speech rates nothing better is audible.
/// One output stream in the device's own sample type.
fn build<T>(
    device: &cpal::Device,
    config: &cpal::StreamConfig,
    channels: usize,
    data: &Arc<Vec<f32>>,
    cursor: &Arc<Mutex<usize>>,
    finished: &Arc<AtomicBool>,
    stop: &Arc<AtomicBool>,
) -> Result<cpal::Stream, String>
where
    T: cpal::SizedSample + cpal::FromSample<f32>,
{
    let data = Arc::clone(data);
    let cursor = Arc::clone(cursor);
    let finished = Arc::clone(finished);
    let stop = Arc::clone(stop);
    device
        .build_output_stream(
            config.clone(),
            move |out: &mut [T], _: &cpal::OutputCallbackInfo| {
                let silence = T::from_sample(0.0f32);
                if stop.load(Ordering::Relaxed) {
                    out.fill(silence);
                    finished.store(true, Ordering::Relaxed);
                    return;
                }
                let mut index = cursor.lock().map(|c| *c).unwrap_or(0);
                for frame in out.chunks_mut(channels) {
                    let sample = if index < data.len() {
                        index += 1;
                        data[index - 1]
                    } else {
                        0.0
                    };
                    let value = T::from_sample(sample);
                    for slot in frame.iter_mut() {
                        *slot = value;
                    }
                }
                if let Ok(mut c) = cursor.lock() {
                    *c = index;
                }
                if index >= data.len() {
                    finished.store(true, Ordering::Relaxed);
                }
            },
            |error| eprintln!("audio output error: {error}"),
            None,
        )
        .map_err(|error| error.to_string())
}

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

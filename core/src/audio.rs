//! Audio judgements that are arithmetic rather than platform calls.
//!
//! Ported from `SpeechGate.swift` and the silence test inside
//! `ConversationController`. The host captures the samples; deciding what they
//! mean happens here, identically on both platforms.

/// True when the recording is too quiet to contain speech.
///
/// This matters more than it looks. Fed near-silence, whisper does not return
/// an empty string — it invents a short phrase from its training data. Silence
/// must never reach the model.
pub fn is_silent(samples: &[f32], threshold: f32) -> bool {
    if samples.is_empty() {
        return true;
    }
    rms(samples) < threshold
}

pub const SILENCE_THRESHOLD: f32 = 0.006;

/// True when the last `seconds` of audio are quiet — the speaker has stopped.
///
/// Returns false when there is not yet a quarter second to judge, so an
/// only-just-opened microphone never reads as silent.
pub fn tail_is_silent(samples: &[f32], sample_rate: usize, seconds: f64, threshold: f32) -> bool {
    let wanted = (sample_rate as f64 * seconds) as usize;
    let tail = &samples[samples.len().saturating_sub(wanted)..];
    if tail.len() <= sample_rate / 4 {
        return false;
    }
    rms(tail) < threshold
}

pub const TAIL_THRESHOLD: f32 = 0.012;

/// Length of one frame for the speech test below: about one audio buffer.
pub const SPEECH_FRAME_SECONDS: f64 = 0.085;
/// A frame louder than this counts as someone talking.
pub const SPEECH_FRAME_THRESHOLD: f32 = 0.02;
/// One loud frame is a cough or a key being struck; a few is somebody talking.
pub const SPEECH_FRAMES_FOR_KEY: usize = 3;

/// True once a recording holds actual speech, not just a noise or two.
///
/// Decides whether a key press may end a hands-free dictation. The microphone
/// can be open while the person is busy typing somewhere else, and a Return
/// meant for that must not be taken away for a dictation that never started.
/// Ported from the frame count in `ConversationController.swift`.
pub fn has_speech(samples: &[f32], sample_rate: usize) -> bool {
    let frame = ((sample_rate as f64 * SPEECH_FRAME_SECONDS) as usize).max(1);
    samples
        .chunks(frame)
        .filter(|chunk| chunk.len() == frame && rms(chunk) > SPEECH_FRAME_THRESHOLD)
        .take(SPEECH_FRAMES_FOR_KEY)
        .count()
        >= SPEECH_FRAMES_FOR_KEY
}
pub const TAIL_SECONDS: f64 = 0.9;

fn rms(samples: &[f32]) -> f32 {
    let sum: f32 = samples.iter().map(|s| s * s).sum();
    (sum / samples.len() as f32).sqrt()
}

/// Phrases whisper reaches for when there is nothing to transcribe. Matched
/// only when they are the ENTIRE result — said inside a real sentence they are
/// ordinary words and must survive.
const PHANTOMS: &[&str] = &[
    "thank you", "thanks", "thank you.", "thanks for watching",
    "thanks for watching!", "you", "bye", "bye.", "okay", "ok",
    "1/2", "1 / 2", "...", ".", "so", "uh", "um", "hmm",
    "please subscribe", "subscribe", "the end", "music",
];

/// True when the transcription is almost certainly invented.
pub fn is_phantom(text: &str) -> bool {
    let lowered = text.trim().to_lowercase();

    // Bracketed stage directions: [BLANK_AUDIO], (silence), [Music].
    //
    // Tested BEFORE the brackets are trimmed. The Swift original trimmed first
    // and tested afterwards, so a fully bracketed annotation had already lost
    // its brackets by the time the test ran and was never caught here. It did
    // no visible harm, because such text is normally stripped earlier and
    // arrives empty — but the branch could not fire, and now it can.
    if lowered.starts_with('[') || lowered.starts_with('(') {
        return true;
    }

    let trimmed = lowered.trim_matches(|c| c == '[' || c == ']' || c == '(' || c == ')' || c == '*');

    trimmed.is_empty() || PHANTOMS.contains(&trimmed)
}

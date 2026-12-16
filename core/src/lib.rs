//! VoiceOS core.
//!
//! Everything here is platform-independent by construction: no window, no
//! keyboard, no audio device, no clock owned by this crate. The macOS app and
//! the Windows app both link it and supply those themselves.
//!
//! The C ABI below is the only surface the hosts see. Strings cross it as UTF-8
//! written into a caller-provided buffer; the return value is the number of
//! bytes the result needs, terminator included, so a caller that guessed too
//! small can size a buffer and ask again. A negative return means failure, and
//! `vo_last_error` holds the reason until the next call replaces it.
//!
//! Time crosses the boundary as seconds in a monotonic double supplied by the
//! host. The core never reads a clock, which is what makes the state machines
//! testable without waiting for real time to pass.

pub mod audio;
pub mod commands;
pub mod config;
pub mod lang;
pub mod session;
pub mod speakable;
pub mod tap;
pub mod text;

use commands::Command;
use config::Config;
use session::{Mode, Session};
use std::ffi::{c_char, c_int, CStr};
use std::path::PathBuf;
use tap::{DictationMode, TapMachine};

pub struct VoContext {
    config: Config,
    config_path: PathBuf,
    model_dir: PathBuf,
    tap: TapMachine,
    session: Session,
    last_error: String,
}

impl VoContext {
    fn fail(&mut self, message: impl Into<String>) -> c_int {
        self.last_error = message.into();
        -1
    }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

unsafe fn as_str<'a>(pointer: *const c_char) -> Option<&'a str> {
    if pointer.is_null() {
        return None;
    }
    CStr::from_ptr(pointer).to_str().ok()
}

/// Writes `value` into `out` as NUL-terminated UTF-8 and returns the number of
/// bytes needed including the terminator. When the buffer is too small nothing
/// is written, so a caller can size and retry without risking a partial string.
unsafe fn write_out(value: &str, out: *mut c_char, cap: usize) -> c_int {
    let needed = value.len() + 1;
    if out.is_null() || cap < needed {
        return needed as c_int;
    }
    std::ptr::copy_nonoverlapping(value.as_ptr(), out as *mut u8, value.len());
    *out.add(value.len()) = 0;
    needed as c_int
}

/// Writes a list of actions into a caller-provided array and returns how many
/// there were. As with strings, a count larger than `cap` means nothing was
/// written and the caller should retry with more room.
unsafe fn write_actions(actions: &[session::Action], out: *mut c_int, cap: usize) -> c_int {
    if out.is_null() || cap < actions.len() {
        return actions.len() as c_int;
    }
    for (index, action) in actions.iter().enumerate() {
        *out.add(index) = *action as c_int;
    }
    actions.len() as c_int
}

fn context<'a>(ctx: *mut VoContext) -> Option<&'a mut VoContext> {
    if ctx.is_null() {
        None
    } else {
        Some(unsafe { &mut *ctx })
    }
}

fn mode_from_int(value: c_int) -> Mode {
    match value {
        0 => Mode::Latched,
        2 => Mode::AutoQuestion,
        _ => Mode::Loop,
    }
}

fn command_from_int(value: c_int) -> Command {
    match value {
        1 => Command::Send,
        2 => Command::Discard,
        3 => Command::Exit,
        4 => Command::Review,
        5 => Command::Resume,
        _ => Command::None,
    }
}

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

/// Both directories may be null, in which case the platform defaults are used.
/// Passing them explicitly is how a development build stays clear of a real
/// installation's settings.
#[no_mangle]
pub unsafe extern "C" fn vo_init(
    config_dir: *const c_char,
    model_dir: *const c_char,
) -> *mut VoContext {
    let base = match as_str(config_dir) {
        Some(dir) if !dir.is_empty() => PathBuf::from(dir),
        _ => config::default_config_dir(),
    };
    let models = match as_str(model_dir) {
        Some(dir) if !dir.is_empty() => PathBuf::from(dir),
        _ => base.join("models"),
    };
    let config_path = base.join("settings.json");
    let config = Config::load(&config_path);

    Box::into_raw(Box::new(VoContext {
        config,
        config_path,
        model_dir: models,
        tap: TapMachine::new(),
        session: Session::new(),
        last_error: String::new(),
    }))
}

#[no_mangle]
pub unsafe extern "C" fn vo_free(ctx: *mut VoContext) {
    if !ctx.is_null() {
        drop(Box::from_raw(ctx));
    }
}

#[no_mangle]
pub unsafe extern "C" fn vo_last_error(ctx: *mut VoContext, out: *mut c_char, cap: usize) -> c_int {
    match context(ctx) {
        Some(ctx) => write_out(&ctx.last_error.clone(), out, cap),
        None => write_out("", out, cap),
    }
}

#[no_mangle]
pub unsafe extern "C" fn vo_model_dir(ctx: *mut VoContext, out: *mut c_char, cap: usize) -> c_int {
    match context(ctx) {
        Some(ctx) => {
            let path = ctx.model_dir.to_string_lossy().into_owned();
            write_out(&path, out, cap)
        }
        None => -1,
    }
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn vo_config_get(ctx: *mut VoContext, out: *mut c_char, cap: usize) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    match serde_json::to_string(&ctx.config) {
        Ok(json) => write_out(&json, out, cap),
        Err(error) => ctx.fail(error.to_string()),
    }
}

/// Replaces the whole settings object and writes it to disk. Partial updates
/// are deliberately not supported: the host holds the full object anyway, and
/// one write path is far easier to reason about than a merge.
#[no_mangle]
pub unsafe extern "C" fn vo_config_set(ctx: *mut VoContext, json: *const c_char) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let Some(text) = as_str(json) else {
        return ctx.fail("settings JSON was not valid UTF-8");
    };
    let parsed: Config = match serde_json::from_str(text) {
        Ok(parsed) => parsed,
        Err(error) => return ctx.fail(format!("settings JSON did not parse: {error}")),
    };
    ctx.config = parsed;
    let path = ctx.config_path.clone();
    match ctx.config.save(&path) {
        Ok(()) => 0,
        Err(error) => ctx.fail(format!("settings could not be written: {error}")),
    }
}

// ---------------------------------------------------------------------------
// Text pipeline
// ---------------------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn vo_text_process(
    ctx: *mut VoContext,
    raw: *const c_char,
    flags: u32,
    out: *mut c_char,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let Some(raw) = as_str(raw) else {
        return ctx.fail("input text was not valid UTF-8");
    };
    let processed = text::process(raw, &ctx.config, flags);
    write_out(&processed, out, cap)
}

#[no_mangle]
pub unsafe extern "C" fn vo_text_clean(
    ctx: *mut VoContext,
    raw: *const c_char,
    out: *mut c_char,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let Some(raw) = as_str(raw) else {
        return ctx.fail("input text was not valid UTF-8");
    };
    let cleaned = text::clean_transcript(raw);
    write_out(&cleaned, out, cap)
}

// ---------------------------------------------------------------------------
// Spoken commands
// ---------------------------------------------------------------------------

/// Returns the command, and writes into `silence_seconds` how long the room
/// must have been quiet for it to count. Zero means act immediately. The host
/// owns the microphone, so the host applies that test.
#[no_mangle]
pub unsafe extern "C" fn vo_command_detect(
    _ctx: *mut VoContext,
    window: *const c_char,
    reviewing: c_int,
    silence_seconds: *mut f64,
) -> c_int {
    let Some(window) = as_str(window) else {
        return Command::None as c_int;
    };
    let detection = commands::detect(window, reviewing != 0);
    if !silence_seconds.is_null() {
        *silence_seconds = detection.silence_seconds;
    }
    detection.command as c_int
}

/// Whisper hears the command phrase too, so it has to come back off the text
/// before it is inserted.
#[no_mangle]
pub unsafe extern "C" fn vo_command_strip(
    ctx: *mut VoContext,
    text_in: *const c_char,
    out: *mut c_char,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let Some(text_in) = as_str(text_in) else {
        return ctx.fail("text was not valid UTF-8");
    };
    write_out(&commands::strip_command_phrases(text_in), out, cap)
}

/// Removes a command word from the end only, so an ordinary use of the same
/// word earlier in the sentence survives.
#[no_mangle]
pub unsafe extern "C" fn vo_command_strip_trailing(
    ctx: *mut VoContext,
    text_in: *const c_char,
    word: *const c_char,
    out: *mut c_char,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let (Some(text_in), Some(word)) = (as_str(text_in), as_str(word)) else {
        return ctx.fail("text was not valid UTF-8");
    };
    write_out(&commands::strip_trailing_word(text_in, word), out, cap)
}

// ---------------------------------------------------------------------------
// Audio judgements
// ---------------------------------------------------------------------------

/// True when the recording is too quiet to contain speech. Silence must never
/// reach whisper: fed nothing, it invents a phrase.
#[no_mangle]
pub unsafe extern "C" fn vo_audio_is_silent(
    samples: *const f32,
    count: usize,
    threshold: f32,
) -> c_int {
    if samples.is_null() {
        return 1;
    }
    let slice = std::slice::from_raw_parts(samples, count);
    audio::is_silent(slice, threshold) as c_int
}

/// True when the last `seconds` of audio are quiet — the speaker has stopped.
#[no_mangle]
pub unsafe extern "C" fn vo_audio_tail_is_silent(
    samples: *const f32,
    count: usize,
    sample_rate: usize,
    seconds: f64,
    threshold: f32,
) -> c_int {
    if samples.is_null() {
        return 0;
    }
    let slice = std::slice::from_raw_parts(samples, count);
    audio::tail_is_silent(slice, sample_rate, seconds, threshold) as c_int
}

/// True when the transcription is one of the phrases whisper invents out of
/// near-silence.
#[no_mangle]
pub unsafe extern "C" fn vo_audio_is_phantom(text_in: *const c_char) -> c_int {
    match as_str(text_in) {
        Some(text_in) => audio::is_phantom(text_in) as c_int,
        None => 1,
    }
}

// ---------------------------------------------------------------------------
// Tap counting
// ---------------------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn vo_tap_down(ctx: *mut VoContext, now: f64, mode: c_int) -> c_int {
    let Some(ctx) = context(ctx) else { return 0 };
    let mode = match mode {
        1 => DictationMode::Cleanup,
        2 => DictationMode::QuickNote,
        _ => DictationMode::Normal,
    };
    ctx.tap.key_down(now, mode) as c_int
}

#[no_mangle]
pub unsafe extern "C" fn vo_tap_up(ctx: *mut VoContext, now: f64) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.tap.key_up(now) as c_int,
        None => 0,
    }
}

/// Call from the host's existing timer. This is what lets a third tap claim a
/// sequence that already looked like a double.
#[no_mangle]
pub unsafe extern "C" fn vo_tap_tick(ctx: *mut VoContext, now: f64) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.tap.tick(now) as c_int,
        None => 0,
    }
}

/// Esc while the key is held abandons the dictation.
#[no_mangle]
pub unsafe extern "C" fn vo_tap_cancel(ctx: *mut VoContext) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.tap.cancel() as c_int,
        None => 0,
    }
}

/// The dictation mode the current hold was started in.
#[no_mangle]
pub unsafe extern "C" fn vo_tap_mode(ctx: *mut VoContext) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.tap.mode as c_int,
        None => 0,
    }
}

// ---------------------------------------------------------------------------
// Conversation session
// ---------------------------------------------------------------------------

#[no_mangle]
pub unsafe extern "C" fn vo_session_state(ctx: *mut VoContext) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.session.state() as c_int,
        None => session::State::Off as c_int,
    }
}

#[no_mangle]
pub unsafe extern "C" fn vo_session_mode(ctx: *mut VoContext) -> c_int {
    match context(ctx) {
        Some(ctx) => ctx.session.mode() as c_int,
        None => Mode::Loop as c_int,
    }
}

/// The interval the host's watch timer should use right now.
#[no_mangle]
pub unsafe extern "C" fn vo_session_watch_interval(ctx: *mut VoContext) -> f64 {
    match context(ctx) {
        Some(ctx) => ctx.session.watch_interval(),
        None => session::WATCH_INTERVAL,
    }
}

/// How long to wait for speech before closing again. Negative means the
/// microphone should stay open: only one that opened by itself closes by
/// itself.
#[no_mangle]
pub unsafe extern "C" fn vo_session_idle_close_seconds(ctx: *mut VoContext) -> f64 {
    match context(ctx) {
        Some(ctx) => ctx.session.idle_close_seconds().unwrap_or(-1.0),
        None => -1.0,
    }
}

macro_rules! session_call {
    ($name:ident, |$session:ident| $body:expr) => {
        #[no_mangle]
        pub unsafe extern "C" fn $name(
            ctx: *mut VoContext,
            out: *mut c_int,
            cap: usize,
        ) -> c_int {
            let Some(ctx) = context(ctx) else { return -1 };
            let $session = &mut ctx.session;
            let actions = $body;
            write_actions(&actions, out, cap)
        }
    };
}

session_call!(vo_session_stop, |session| session.stop());
session_call!(vo_session_toggle_loop, |session| session.toggle_loop());
session_call!(vo_session_toggle_latched, |session| session.toggle_latched());
session_call!(vo_session_nothing_was_said, |session| session.nothing_was_said());
session_call!(vo_session_turn_handed_back, |session| session.turn_handed_back());
session_call!(vo_session_idle_timeout, |session| session.idle_timeout());

#[no_mangle]
pub unsafe extern "C" fn vo_session_start(
    ctx: *mut VoContext,
    mode: c_int,
    out: *mut c_int,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let actions = ctx.session.start(mode_from_int(mode));
    write_actions(&actions, out, cap)
}

/// A command phrase was heard. The host has already applied whatever silence
/// `vo_command_detect` asked for.
#[no_mangle]
pub unsafe extern "C" fn vo_session_command(
    ctx: *mut VoContext,
    command: c_int,
    out: *mut c_int,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let actions = ctx.session.command_heard(command_from_int(command));
    write_actions(&actions, out, cap)
}

#[no_mangle]
pub unsafe extern "C" fn vo_session_finish(
    ctx: *mut VoContext,
    send: c_int,
    review: c_int,
    out: *mut c_int,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let actions = ctx.session.finish(send != 0, review != 0);
    write_actions(&actions, out, cap)
}

#[no_mangle]
pub unsafe extern "C" fn vo_session_transcript_ready(
    ctx: *mut VoContext,
    review: c_int,
    out: *mut c_int,
    cap: usize,
) -> c_int {
    let Some(ctx) = context(ctx) else { return -1 };
    let actions = ctx.session.transcript_ready(review != 0);
    write_actions(&actions, out, cap)
}

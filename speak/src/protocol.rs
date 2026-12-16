//! How other programs reach the voice: one JSON line over a local TCP socket.
//!
//! The Claude Code hook, the Windows app and the `say`/`stop` commands all talk
//! to whichever program is holding the voice — the Linux app itself, or
//! `voiceos-speak serve` on Windows. TCP on 127.0.0.1 rather than a Unix socket
//! or a named pipe because it is the one thing that is the same on every
//! platform. It listens on the loopback address only, so nothing outside this
//! machine can reach it.
//!
//! A request is one line, the answer is one line, and the connection closes.
//!
//! ```text
//! {"cmd":"speak","text":"Hello.","source":"assistant"}   -> {"ok":true,"state":"generating"}
//! {"cmd":"stop"}                                          -> {"ok":true,"state":"idle"}
//! {"cmd":"config","voice":"af_heart","speed":1.1,"muted":false}
//! {"cmd":"status"}
//! ```

use crate::engine::Speech;
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// Chosen to be out of the way of anything common. Override with
/// VOICEOS_SPEAK_PORT if something else on the machine already uses it.
pub const DEFAULT_PORT: u16 = 47811;

pub fn port() -> u16 {
    std::env::var("VOICEOS_SPEAK_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(DEFAULT_PORT)
}

fn address(port: u16) -> SocketAddrV4 {
    SocketAddrV4::new(Ipv4Addr::LOCALHOST, port)
}

/// Who asked. Muting silences the assistant's replies; something the user
/// asked to hear by hand is always said.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    Assistant,
    #[default]
    User,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
pub enum Command {
    Speak {
        text: String,
        #[serde(default)]
        source: Source,
    },
    Stop,
    Config {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        voice: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        speed: Option<f32>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        muted: Option<bool>,
    },
    Status,
    /// Another copy of the app was started: bring the running one forward
    /// instead. Sets `SHOW_REQUESTED`, which the app's window watches.
    Show,
    /// `voiceos --toggle`: a tap of the dictation shortcut, for desktops where
    /// the shortcut is bound in the system settings (Wayland). Sets
    /// `TAP_REQUESTED`, which the Linux app watches.
    Tap,
}

/// Raised by a `tap` message; the Linux app turns it into a shortcut tap.
pub static TAP_REQUESTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Raised by a `show` message; the window that owns the voice clears it.
pub static SHOW_REQUESTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Reply {
    pub ok: bool,
    pub state: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default)]
    pub muted: bool,
}

/// How the voice is set up right now. Shared between the server and whoever
/// owns the settings (the Linux app's settings page, or `config` messages).
#[derive(Debug, Clone)]
pub struct VoiceSettings {
    pub voice: String,
    pub speed: f32,
    pub muted: bool,
}

impl Default for VoiceSettings {
    fn default() -> Self {
        VoiceSettings { voice: crate::engine::DEFAULT_VOICE.to_string(), speed: 1.1, muted: false }
    }
}

/// Starts listening on its own thread. Fails when the port is taken, which
/// almost always means another copy is already holding the voice.
pub fn serve(speech: Speech, settings: Arc<Mutex<VoiceSettings>>, port: u16) -> std::io::Result<()> {
    let listener = TcpListener::bind(address(port))?;
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            // Requests are tiny and handled at once, so one at a time is plenty.
            let _ = handle(stream, &speech, &settings);
        }
    });
    Ok(())
}

fn handle(stream: TcpStream, speech: &Speech, settings: &Arc<Mutex<VoiceSettings>>) -> std::io::Result<()> {
    stream.set_read_timeout(Some(Duration::from_secs(2)))?;
    let mut line = String::new();
    // A reply is at most a few kilobytes; a cap keeps a stray client from
    // feeding it forever.
    BufReader::new((&stream).take(256 * 1024)).read_line(&mut line)?;

    // Anything that is not one of our messages — a browser probing the port,
    // say — gets the connection closed and nothing else.
    let Ok(command) = serde_json::from_str::<Command>(line.trim()) else {
        return Ok(());
    };

    let current = settings.lock().map(|s| s.clone()).unwrap_or_default();
    match command {
        Command::Speak { text, source } => {
            if !(source == Source::Assistant && current.muted) {
                speech.speak(&text, "en", &current.voice, current.speed);
            }
        }
        Command::Stop => speech.stop(),
        Command::Config { voice, speed, muted } => {
            if let Ok(mut s) = settings.lock() {
                if let Some(voice) = voice {
                    s.voice = voice;
                }
                if let Some(speed) = speed {
                    s.speed = speed.clamp(0.5, 2.0);
                }
                if let Some(muted) = muted {
                    s.muted = muted;
                    if muted {
                        speech.stop();
                    }
                }
            }
        }
        Command::Status => {}
        Command::Show => SHOW_REQUESTED.store(true, std::sync::atomic::Ordering::Relaxed),
        Command::Tap => TAP_REQUESTED.store(true, std::sync::atomic::Ordering::Relaxed),
    }

    let state = speech.state();
    let muted = settings.lock().map(|s| s.muted).unwrap_or(false);
    let reply = Reply { ok: true, state: state.name().to_string(), detail: state.detail(), muted };
    let mut out = serde_json::to_string(&reply).unwrap_or_default();
    out.push('\n');
    (&stream).write_all(out.as_bytes())
}

/// Sends one command to whoever holds the voice. `None` when nobody does.
pub fn send(command: &Command, port: u16) -> Option<Reply> {
    let stream = TcpStream::connect_timeout(&address(port).into(), Duration::from_millis(500)).ok()?;
    stream.set_read_timeout(Some(Duration::from_secs(3))).ok()?;
    let mut line = serde_json::to_string(command).ok()?;
    line.push('\n');
    (&stream).write_all(line.as_bytes()).ok()?;
    let mut answer = String::new();
    BufReader::new(&stream).read_line(&mut answer).ok()?;
    serde_json::from_str(answer.trim()).ok()
}

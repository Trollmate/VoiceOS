//! `voiceos-speak`: the voice as a program of its own.
//!
//! The Windows app starts `voiceos-speak serve` and talks to it; Claude Code
//! runs `voiceos-speak hook` after every reply. On Linux the app holds the voice
//! itself, and this program is only the hook and a way to try things by hand.
//!
//! ```text
//! voiceos-speak serve [--model-dir DIR] [--voice V] [--speed S] [--muted] [--exit-with-stdin]
//! voiceos-speak hook                    Claude Code's Stop hook (JSON on stdin)
//! voiceos-speak say TEXT...             say something now
//! voiceos-speak stop                    stop speaking
//! voiceos-speak status
//! voiceos-speak download [--model-dir DIR]
//!                                       prints "progress DONE TOTAL" lines, then "done"
//! voiceos-speak installed [--model-dir DIR]   exit 0 when the voice is installed
//! voiceos-speak connect-claude | disconnect-claude | claude-status
//! ```

use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use voiceos_speak::protocol::{self, Command, Source, VoiceSettings};
use voiceos_speak::{claude, engine, hook, model};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let port = protocol::port();
    let code = match args.first().map(String::as_str) {
        Some("serve") => serve(&args[1..], port),
        Some("hook") => hook::run(port),
        Some("say") => send(Command::Speak { text: args[1..].join(" "), source: Source::User }, port),
        Some("stop") => send(Command::Stop, port),
        Some("status") => send(Command::Status, port),
        Some("download") => download(&args[1..]),
        Some("installed") => i32::from(!model::is_installed(&model_dir(&args[1..]))),
        Some("connect-claude") => connect(),
        Some("disconnect-claude") => report(claude::disconnect(), "disconnected"),
        Some("claude-status") => {
            let connected = claude::is_connected();
            println!("{}", if connected { "connected" } else { "not connected" });
            i32::from(!connected)
        }
        _ => {
            eprintln!("usage: voiceos-speak serve|hook|say|stop|status|download|installed|connect-claude|disconnect-claude|claude-status");
            64
        }
    };
    std::process::exit(code);
}

fn option(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn model_dir(args: &[String]) -> PathBuf {
    option(args, "--model-dir").map(PathBuf::from).unwrap_or_else(model::default_dir)
}

fn serve(args: &[String], port: u16) -> i32 {
    let mut settings = VoiceSettings::default();
    if let Some(voice) = option(args, "--voice") {
        settings.voice = voice;
    }
    if let Some(speed) = option(args, "--speed").and_then(|s| s.parse::<f32>().ok()) {
        settings.speed = speed.clamp(0.5, 2.0);
    }
    settings.muted = args.iter().any(|a| a == "--muted");

    let speech = engine::Speech::start(model_dir(args));
    if let Err(error) = protocol::serve(speech, Arc::new(Mutex::new(settings)), port) {
        // Port taken: almost always another copy already holding the voice.
        eprintln!("could not listen on 127.0.0.1:{port}: {error}");
        return 3;
    }
    println!("listening on 127.0.0.1:{port}");
    // Started by the Windows app with its stdin piped: when the app goes away,
    // however it goes, the pipe closes and the voice goes with it.
    if args.iter().any(|a| a == "--exit-with-stdin") {
        std::thread::spawn(|| {
            let mut sink = Vec::new();
            let _ = std::io::Read::read_to_end(&mut std::io::stdin(), &mut sink);
            std::process::exit(0);
        });
    }
    // The server runs on its own thread; this one only has to stay alive. The
    // Windows app ends this process when it quits.
    loop {
        std::thread::park();
    }
}

fn send(command: Command, port: u16) -> i32 {
    match protocol::send(&command, port) {
        Some(reply) => {
            println!("{}", serde_json::to_string(&reply).unwrap_or_default());
            0
        }
        None => {
            eprintln!("nothing is holding the voice: start VoiceOS first");
            1
        }
    }
}

fn download(args: &[String]) -> i32 {
    let dir = model_dir(args);
    let mut last_reported = 0u64;
    let result = model::download(&dir, |done, total| {
        // Every megabyte is plenty for a progress bar, and keeps the pipe quiet.
        if done == total || done - last_reported >= 1 << 20 || done < last_reported {
            last_reported = done;
            println!("progress {done} {total}");
        }
        true
    });
    match result {
        Ok(()) => {
            println!("done");
            0
        }
        Err(error) => {
            println!("error {error}");
            1
        }
    }
}

fn connect() -> i32 {
    match std::env::current_exe() {
        Ok(program) => report(claude::connect(&program), "connected"),
        Err(error) => report(Err(error.to_string()), ""),
    }
}

fn report(result: Result<(), String>, success: &str) -> i32 {
    match result {
        Ok(()) => {
            println!("{success}");
            0
        }
        Err(error) => {
            eprintln!("{error}");
            1
        }
    }
}

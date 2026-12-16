//! The application window.
//!
//! Unlike the macOS version, which lives in the menu bar and opens a dashboard
//! when asked, this is an ordinary desktop application: a window with tabs down
//! the side, which is what people expect on Windows. Closing it to the tray is
//! a setting, not the default.
//!
//! ## Where to change things
//!
//! Each tab is one function below — `home`, `models`, `settings`. They are
//! plain immediate-mode code: no layout files, no bindings, no separate view
//! model. If you want a fourth tab, write a function and add a line to `TABS`.

use crate::dictation::{Engine, Status, Update};
use crate::models::{self, Kind, Model, Progress};
use crate::{asr, hotkey, overlay, paths};
use eframe::egui;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use voiceos_core::config::Config;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tab {
    Home,
    Models,
    Vocabulary,
    Voice,
    Settings,
}

const TABS: [(Tab, &str); 5] = [
    (Tab::Home, "Dictation"),
    (Tab::Models, "Models"),
    (Tab::Vocabulary, "Vocabulary"),
    (Tab::Voice, "Voice"),
    (Tab::Settings, "Settings"),
];

pub struct App {
    tab: Tab,
    config: Arc<Mutex<Config>>,
    engine: Engine,
    updates: Receiver<Update>,
    transcriber: Arc<Mutex<Option<Box<dyn asr::Transcriber>>>>,

    model_dir: PathBuf,
    downloads: HashMap<String, Arc<Progress>>,
    /// Set once the user has been sent to the Models page by the program rather
    /// than by choice, so it only happens once per run.
    redirected: bool,

    whisper_path: Option<PathBuf>,
    input_devices: Vec<String>,
    /// Shown at the top of whichever page is open.
    notice: Option<String>,
    /// Set when the user actually asked to quit, so the close is allowed
    /// through instead of being turned into a minimise.
    quitting: bool,

    speech: crate::tts::Speech,
    voice_dir: PathBuf,
    /// Set while the voice is being fetched. The result lands in `notice`.
    voice_installing: Option<std::sync::mpsc::Receiver<Result<(), String>>>,
    /// Bytes of the voice fetched so far, for the progress bar.
    voice_progress: Arc<std::sync::atomic::AtomicU64>,
    /// What the local voice server answers with: voice, pace, and whether an
    /// assistant's replies are read out. Kept in step with the settings.
    voice_settings: Arc<Mutex<voiceos_speak::protocol::VoiceSettings>>,
    /// Whether Claude Code's settings carry our hook. Read when the Voice page
    /// opens rather than on every frame, since it means reading a file.
    claude_connected: Option<bool>,
    /// Started at login: minimise on the first frame.
    start_minimized: bool,
    /// The settings page is waiting for a new shortcut to be pressed.
    recording_shortcut: bool,

    history: Vec<crate::history::Entry>,
    /// True when something has been dictated since the list was last read, so
    /// the file is re-read once rather than on every frame.
    history_stale: bool,
}

impl App {
    pub fn new(
        config: Arc<Mutex<Config>>,
        engine: Engine,
        updates: Receiver<Update>,
        transcriber: Arc<Mutex<Option<Box<dyn asr::Transcriber>>>>,
        speech: crate::tts::Speech,
        voice_settings: Arc<Mutex<voiceos_speak::protocol::VoiceSettings>>,
        start_minimized: bool,
    ) -> Self {
        let model_dir = paths::model_dir();
        let whisper_path = asr::WhisperCli::locate(&paths::config_dir());

        App {
            tab: Tab::Home,
            config,
            engine,
            updates,
            transcriber,
            model_dir,
            downloads: HashMap::new(),
            redirected: false,
            whisper_path,
            input_devices: crate::audio::Recorder::input_devices(),
            notice: None,
            quitting: false,
            history: crate::history::recent(25),
            history_stale: true,
            speech,
            voice_dir: paths::model_dir().join("Kokoro-82M"),
            voice_installing: None,
            voice_progress: Arc::new(std::sync::atomic::AtomicU64::new(0)),
            voice_settings,
            claude_connected: None,
            start_minimized,
            recording_shortcut: false,
        }
    }

    /// True when the program has everything it needs to transcribe.
    fn ready(&self) -> bool {
        models::has_transcription_model(&self.model_dir) && self.whisper_path.is_some()
    }

    /// Rebuilds the transcriber after something is installed, so a freshly
    /// downloaded model can be used without restarting.
    fn refresh_transcriber(&mut self) {
        let Some(program) = self.whisper_path.clone() else { return };
        let Some(model) = models::first_transcription_model(&self.model_dir) else { return };
        if let Ok(mut slot) = self.transcriber.lock() {
            *slot = Some(Box::new(asr::WhisperCli::new(program, model)));
        }
    }

    fn save_config(&mut self) {
        if let Ok(config) = self.config.lock() {
            if let Err(error) = config.save(&paths::settings_path()) {
                self.notice = Some(format!("Settings could not be saved: {error}"));
            }
            if let Ok(mut voice) = self.voice_settings.lock() {
                *voice = voice_settings_from(&config);
            }
        }
    }
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        if std::mem::take(&mut self.start_minimized) {
            ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(true));
        }
        // Someone started VoiceOS again while this one was running.
        if voiceos_speak::protocol::SHOW_REQUESTED.swap(false, std::sync::atomic::Ordering::Relaxed) {
            ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
            ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
            ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
        }
        ctx.request_repaint_after(std::time::Duration::from_millis(500));
        // Drain whatever the dictation thread has reported since the last frame.
        while self.updates.try_recv().is_ok() {}

        // Nothing works without a model, so a first-time user is taken straight
        // to the page that installs one rather than being left to discover why
        // holding the key does nothing.
        if !self.redirected && !self.ready() {
            self.tab = Tab::Models;
            self.redirected = true;
        }

        self.reap_finished_downloads();

        // Two columns rather than a panel: egui's side panels have moved
        // between releases, and an explicit layout is one less thing to break
        // the next time this is updated.
        ui.horizontal_top(|ui| {
            ui.allocate_ui_with_layout(
                egui::vec2(180.0, ui.available_height()),
                egui::Layout::top_down(egui::Align::LEFT),
                |ui| self.sidebar(ui),
            );
            ui.separator();

            ui.vertical(|ui| {
            if let Some(problem) = crate::hotkey::problem() {
                ui.label(egui::RichText::new(problem).color(egui::Color32::from_rgb(220, 120, 90)));
                #[cfg(target_os = "linux")]
                if crate::hotkey::is_wayland() && ui.button("Set it up for me (GNOME)").clicked() {
                    let shortcut = self
                        .config
                        .lock()
                        .map(|c| hotkey::Shortcut::from_settings(&c.hotkey))
                        .unwrap_or(hotkey::Shortcut::DEFAULT);
                    self.notice = Some(match crate::linux::setup_gnome_shortcut(shortcut) {
                        Ok(()) => format!("Done: {} now starts dictation.", shortcut.label()),
                        Err(error) => error,
                    });
                }
                ui.separator();
            }
            if let Some(notice) = self.notice.clone() {
                ui.horizontal(|ui| {
                    ui.label(egui::RichText::new(notice).color(egui::Color32::from_rgb(220, 120, 90)));
                    if ui.small_button("Dismiss").clicked() {
                        self.notice = None;
                    }
                });
                ui.separator();
            }

            match self.tab {
                Tab::Home => self.home(ui),
                Tab::Models => self.models_page(ui),
                Tab::Vocabulary => self.vocabulary(ui),
                Tab::Voice => self.voice(ui),
                Tab::Settings => self.settings(ui),
            }
            });
        });

        self.handle_close_request(&ctx);

        // The floating pill, which is where the feedback actually has to be:
        // while you are dictating you are looking at another application, not
        // at this window. It shows itself only while there is something to say.
        overlay::show(&ctx, &self.engine.status(), self.engine.level());

        // While recording, repaint continuously so the level meter and the pill
        // both move. The rest of the time the window sleeps and costs nothing.
        if self.engine.status().is_open() || !self.downloads.is_empty() {
            ctx.request_repaint_after(std::time::Duration::from_millis(33));
        }
    }
}

impl App {
    fn sidebar(&mut self, ui: &mut egui::Ui) {
        ui.add_space(18.0);
        ui.heading("VoiceOS");
        ui.label(egui::RichText::new("Local dictation").weak().small());
        ui.add_space(18.0);

        for (tab, label) in TABS {
            let selected = self.tab == tab;
            // The Models tab carries a dot until there is something to run.
            let text = if tab == Tab::Models && !self.ready() {
                format!("{label}  •")
            } else {
                label.to_string()
            };
            if ui.selectable_label(selected, text).clicked() {
                self.tab = tab;
            }
        }

        ui.with_layout(egui::Layout::bottom_up(egui::Align::LEFT), |ui| {
            ui.add_space(12.0);
            ui.label(
                egui::RichText::new(if self.ready() { "Ready" } else { "Needs a model" })
                    .small()
                    .weak(),
            );
        });
    }

    // -----------------------------------------------------------------------
    // Dictation
    // -----------------------------------------------------------------------

    fn home(&mut self, ui: &mut egui::Ui) {
        let hotkey_label = self
            .config
            .lock()
            .map(|c| hotkey::Shortcut::from_settings(&c.hotkey).label())
            .unwrap_or_else(|_| hotkey::Shortcut::DEFAULT.label());

        ui.add_space(12.0);
        ui.heading("Dictation");
        ui.add_space(6.0);

        if !self.ready() {
            ui.label("A transcription model has to be installed before dictation will work.");
            ui.add_space(8.0);
            if ui.button("Go to Models").clicked() {
                self.tab = Tab::Models;
            }
            return;
        }

        ui.label(format!("Tap {hotkey_label} and speak. Tap it again and the words appear."));
        ui.label(
            egui::RichText::new(
                "Or hold it while you speak; the words appear when you let go. Escape cancels.",
            )
            .small()
            .weak(),
        );
        ui.add_space(10.0);

        ui.group(|ui| {
            ui.set_width(ui.available_width() - 8.0);
            ui.label(egui::RichText::new("Hands free").strong());
            ui.label(
                egui::RichText::new(format!(
                    "While the microphone is open, say \"send\" to put the words in and press Return, \
                     or \"scratch that\" to throw them away. Tap {hotkey_label} three times to keep \
                     going, dictation after dictation, until you say \"stop conversation\"."
                ))
                .small()
                .weak(),
            );
            ui.label(
                egui::RichText::new(
                    "Saying \"stop\" on its own puts the words on screen first, so you can read \
                     them before they go. Then say \"send\", or \"continue\" to add more.",
                )
                .small()
                .weak(),
            );
        });
        ui.add_space(16.0);

        let status = self.engine.status();
        let green = egui::Color32::from_rgb(110, 190, 130);
        let amber = egui::Color32::from_rgb(200, 180, 110);
        let (caption, colour) = match &status {
            Status::Idle => ("Waiting".to_string(), egui::Color32::GRAY),
            Status::Listening => ("Listening".to_string(), green),
            Status::ListeningHandsFree => ("Listening — hands free".to_string(), green),
            Status::Reviewing => ("Read it, then say send".to_string(), amber),
            Status::Waiting => ("Sent".to_string(), egui::Color32::GRAY),
            Status::Transcribing => ("Transcribing".to_string(), amber),
            Status::Inserted(_) => ("Inserted".to_string(), green),
            Status::Failed(error) => (error.clone(), egui::Color32::from_rgb(220, 120, 90)),
        };
        ui.label(egui::RichText::new(caption).color(colour).size(18.0));
        ui.add_space(10.0);

        // A level meter rather than a waveform: it says the same thing about
        // whether the microphone is hearing you, in a tenth of the code.
        let level = self.engine.level();
        ui.add(egui::ProgressBar::new(level.clamp(0.0, 1.0)).desired_width(320.0).show_percentage());

        ui.add_space(24.0);
        ui.separator();
        ui.add_space(10.0);

        ui.horizontal(|ui| {
            ui.label(egui::RichText::new("Recent").strong());
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.small_button("Clear").clicked() {
                    crate::history::clear();
                    self.history.clear();
                }
                if ui.small_button("Refresh").clicked() {
                    self.history = crate::history::recent(25);
                }
            });
        });
        ui.label(
            egui::RichText::new(
                "Kept in case a dictation lands somewhere it should not have. Click one to copy it.",
            )
            .small()
            .weak(),
        );
        ui.add_space(8.0);

        // Reloaded when something new was inserted, rather than on every frame:
        // reading a file sixty times a second to show the same list would be
        // silly.
        if let Status::Inserted(_) = &status {
            if self.history_stale {
                self.history = crate::history::recent(25);
                self.history_stale = false;
            }
        } else {
            self.history_stale = true;
        }

        if self.history.is_empty() {
            ui.label(egui::RichText::new("Nothing yet.").weak().small());
            return;
        }

        egui::ScrollArea::vertical().show(ui, |ui| {
            for entry in &self.history {
                ui.horizontal_top(|ui| {
                    ui.label(
                        egui::RichText::new(crate::history::describe_age(entry.at))
                            .small()
                            .weak(),
                    );
                    let label = ui.add(
                        egui::Label::new(&entry.text)
                            .sense(egui::Sense::click())
                            .wrap(),
                    );
                    if label.clicked() {
                        if let Ok(mut clipboard) = arboard::Clipboard::new() {
                            let _ = clipboard.set_text(entry.text.clone());
                        }
                    }
                });
                ui.add_space(4.0);
            }
        });
    }

    // -----------------------------------------------------------------------
    // Models
    // -----------------------------------------------------------------------

    fn models_page(&mut self, ui: &mut egui::Ui) {
        ui.add_space(12.0);
        ui.heading("Models");
        ui.add_space(4.0);
        ui.label("Nothing large ships with the program. Install what you need here; it is kept on this machine and never leaves it.");
        ui.add_space(14.0);

        self.whisper_section(ui);
        ui.add_space(18.0);

        egui::ScrollArea::vertical().show(ui, |ui| {
            let catalogue = models::catalogue();
            for kind in [Kind::Transcription] {
                let heading = match kind {
                    Kind::Transcription => "Transcription — one of these is required",
                    Kind::Voice => "Voices — only needed for conversation mode",
                    Kind::Engine => continue,
                };
                ui.label(egui::RichText::new(heading).strong());
                ui.add_space(6.0);

                for model in catalogue.iter().filter(|m| m.kind == kind) {
                    self.model_row(ui, model);
                }
                ui.add_space(14.0);
            }
        });
    }

    fn model_row(&mut self, ui: &mut egui::Ui, model: &Model) {
        let installed = models::installed(&self.model_dir, model);
        let progress = self.downloads.get(model.id).cloned();

        ui.group(|ui| {
            ui.set_width(ui.available_width() - 8.0);
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    ui.horizontal(|ui| {
                        ui.label(egui::RichText::new(model.name).strong());
                        if model.recommended && !installed {
                            ui.label(egui::RichText::new("recommended").small().weak());
                        }
                    });
                    ui.label(egui::RichText::new(model.description).small().weak());
                    ui.label(
                        egui::RichText::new(models::format_bytes(model.approximate_bytes))
                            .small()
                            .weak(),
                    );
                });

                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if let Some(progress) = progress {
                        ui.vertical(|ui| {
                            ui.add(egui::ProgressBar::new(progress.fraction()).desired_width(180.0));
                            ui.horizontal(|ui| {
                                ui.label(
                                    egui::RichText::new(format!(
                                        "{} of {}",
                                        models::format_bytes(
                                            progress.downloaded.load(std::sync::atomic::Ordering::Relaxed)
                                        ),
                                        models::format_bytes(
                                            progress.total.load(std::sync::atomic::Ordering::Relaxed)
                                        )
                                    ))
                                    .small()
                                    .weak(),
                                );
                                if ui.small_button("Cancel").clicked() {
                                    progress
                                        .cancelled
                                        .store(true, std::sync::atomic::Ordering::Relaxed);
                                }
                            });
                        });
                    } else if installed {
                        ui.label(egui::RichText::new("Installed").small());
                        if ui.small_button("Remove").clicked() {
                            let path = self.model_dir.join(model.file_name);
                            if let Err(error) = std::fs::remove_file(&path) {
                                self.notice = Some(format!("Could not remove it: {error}"));
                            }
                        }
                    } else if ui.button("Install").clicked() {
                        let progress = models::start_download(model, &self.model_dir);
                        self.downloads.insert(model.id.to_string(), progress);
                    }
                });
            });
        });
        ui.add_space(6.0);
    }

    /// whisper-cli is a separate program, not a model, and it cannot be
    /// downloaded from a stable address the way the models can. So it gets its
    /// own row, where it can be pointed at by hand.
    fn whisper_section(&mut self, ui: &mut egui::Ui) {
        ui.group(|ui| {
            ui.set_width(ui.available_width() - 8.0);
            ui.label(egui::RichText::new("Transcription engine").strong());
            ui.label(
                egui::RichText::new(
                    "whisper-cli, from whisper.cpp. The installer normally places it beside this program.",
                )
                .small()
                .weak(),
            );
            ui.add_space(6.0);

            match &self.whisper_path {
                Some(path) => {
                    ui.label(egui::RichText::new(format!("Found: {}", path.display())).small());
                }
                None => {
                    ui.label(
                        egui::RichText::new("Not found. Locate it, or reinstall the program.")
                            .small()
                            .color(egui::Color32::from_rgb(220, 120, 90)),
                    );
                }
            }

            ui.add_space(6.0);
            if ui.button("Locate whisper-cli…").clicked() {
                if let Some(path) = rfd::FileDialog::new().pick_file() {
                    self.whisper_path = Some(path);
                    self.refresh_transcriber();
                }
            }
        });
    }

    /// Turns finished downloads into installed models, and reports failures.
    fn reap_finished_downloads(&mut self) {
        let finished: Vec<String> = self
            .downloads
            .iter()
            .filter(|(_, progress)| progress.finished.load(std::sync::atomic::Ordering::Relaxed))
            .map(|(id, _)| id.clone())
            .collect();

        for id in finished {
            if let Some(progress) = self.downloads.remove(&id) {
                if let Some(error) = progress.failed() {
                    if error != "cancelled" {
                        self.notice = Some(format!("Download failed: {error}"));
                    }
                }
            }
        }
        if !self.downloads.is_empty() {
            return;
        }
        // Something may have just arrived; make it usable without a restart.
        if self.transcriber.lock().map(|t| t.is_none()).unwrap_or(false) {
            self.refresh_transcriber();
        }
    }

    // -----------------------------------------------------------------------
    // Voice
    // -----------------------------------------------------------------------

    /// Speaking. Off until the voice is installed, because switching it on with
    /// nothing to speak with would only produce errors.
    fn voice(&mut self, ui: &mut egui::Ui) {
        ui.add_space(12.0);
        ui.heading("Voice");
        ui.add_space(4.0);
        ui.label("Reads text aloud, entirely on this machine. Needed for the hands-free loop to be usable without looking at the screen.");
        ui.add_space(14.0);

        self.reap_voice_install();

        let installed = crate::tts::model_is_installed(&self.voice_dir);
        let mut config = match self.config.lock() {
            Ok(config) => config.clone(),
            Err(_) => return,
        };
        let mut changed = false;

        ui.group(|ui| {
            ui.set_width(ui.available_width() - 8.0);
            ui.label(egui::RichText::new("Kokoro").strong());
            ui.label(
                egui::RichText::new(
                    "A small, fast voice model. About 330 MB, downloaded once and kept.",
                )
                .small()
                .weak(),
            );
            ui.add_space(6.0);

            if self.voice_installing.is_some() {
                let done = self.voice_progress.load(std::sync::atomic::Ordering::Relaxed);
                let total = voiceos_speak::model::total_size().max(1);
                ui.add(
                    egui::ProgressBar::new(done as f32 / total as f32)
                        .text(format!("{} of {}", models::format_bytes(done), models::format_bytes(total))),
                );
                ui.ctx().request_repaint_after(std::time::Duration::from_millis(250));
            } else if installed {
                ui.label(egui::RichText::new("Installed").small());
            } else if ui.button("Install the voice").clicked() {
                self.start_voice_install();
            }
        });

        ui.add_space(16.0);
        ui.add_enabled_ui(installed, |ui| {
            changed |= ui
                .checkbox(&mut config.speech_enabled, "Speaking is on")
                .changed();

            ui.add_space(10.0);
            ui.label(egui::RichText::new("Voice").strong());
            let voices = crate::tts::VOICES;
            let current = voices
                .iter()
                .find(|(id, _)| *id == config.speech_voice)
                .map(|(_, label)| *label)
                .unwrap_or("Heart — American, warm");
            egui::ComboBox::from_id_salt("voice")
                .selected_text(current)
                .show_ui(ui, |ui| {
                    for (id, label) in voices {
                        if ui.selectable_label(config.speech_voice == *id, *label).clicked() {
                            config.speech_voice = id.to_string();
                            changed = true;
                        }
                    }
                });

            ui.add_space(10.0);
            ui.label(egui::RichText::new("Speed").strong());
            changed |= ui
                .add(egui::Slider::new(&mut config.speech_speed, 0.7..=1.8).text("×"))
                .changed();

            ui.add_space(16.0);
            ui.label(egui::RichText::new("When to speak").strong());
            changed |= ui
                .checkbox(
                    &mut config.speak_on_review,
                    "Read the words out when a hands-free dictation waits to be sent",
                )
                .changed();
            changed |= ui
                .checkbox(&mut config.speak_dictation, "Read every dictation back")
                .changed();

            ui.add_space(16.0);
            ui.label(egui::RichText::new("Your AI's replies").strong());
            ui.label(
                egui::RichText::new(
                    "Claude Code can hand every reply to VoiceOS, which reads it out. Code, tables and links are skipped. Kokoro speaks English: a German reply is announced rather than read.",
                )
                .small()
                .weak(),
            );
            changed |= ui
                .checkbox(&mut config.speak_replies, "Read the replies aloud")
                .changed();
            let connected = *self.claude_connected.get_or_insert_with(voiceos_speak::claude::is_connected);
            ui.horizontal(|ui| {
                if connected {
                    ui.label(egui::RichText::new("Claude Code is connected").small());
                    if ui.small_button("Disconnect").clicked() {
                        match voiceos_speak::claude::disconnect() {
                            Ok(()) => self.claude_connected = Some(false),
                            Err(error) => self.notice = Some(error),
                        }
                    }
                } else if ui.button("Connect Claude Code").clicked() {
                    match speak_program() {
                        Some(program) => match voiceos_speak::claude::connect(&program) {
                            Ok(()) => self.claude_connected = Some(true),
                            Err(error) => self.notice = Some(error),
                        },
                        None => {
                            self.notice = Some("voiceos-speak was not found beside VoiceOS. Reinstall VoiceOS.".into())
                        }
                    }
                }
            });
            ui.label(
                egui::RichText::new("Takes effect in Claude Code sessions started after connecting.")
                    .small()
                    .weak(),
            );

            ui.add_space(18.0);
            ui.horizontal(|ui| {
                if ui.button("Say something").clicked() {
                    self.speech.speak(
                        "This is the VoiceOS voice, running entirely on your own machine.",
                        &config.language,
                        &config.speech_voice,
                        config.speech_speed,
                    );
                }
                #[cfg(target_os = "linux")]
                if ui.button("Speak the selection").clicked() {
                    use arboard::{GetExtLinux, LinuxClipboardKind};
                    if let Ok(mut clipboard) = arboard::Clipboard::new() {
                        if let Ok(text) = clipboard.get().clipboard(LinuxClipboardKind::Primary).text() {
                            self.speech.speak(&text, "en", &config.speech_voice, config.speech_speed);
                        }
                    }
                }
                if ui.button("Speak the clipboard").clicked() {
                    if let Ok(mut clipboard) = arboard::Clipboard::new() {
                        if let Ok(text) = clipboard.get_text() {
                            self.speech.speak(
                                &text,
                                &config.language,
                                &config.speech_voice,
                                config.speech_speed,
                            );
                        }
                    }
                }
                if ui.button("Stop").clicked() {
                    self.speech.stop();
                }
            });
        });

        ui.add_space(12.0);
        let state = self.speech.state();
        let caption = match &state {
            crate::tts::SpeechState::Idle => String::new(),
            crate::tts::SpeechState::Loading => "Loading the voice…".to_string(),
            crate::tts::SpeechState::Generating => "Generating…".to_string(),
            crate::tts::SpeechState::Speaking => "Speaking".to_string(),
            crate::tts::SpeechState::Unavailable(why) => why.clone(),
            crate::tts::SpeechState::Failed(error) => format!("Failed: {error}"),
        };
        if !caption.is_empty() {
            ui.label(egui::RichText::new(caption).small().weak());
        }

        if changed {
            if let Ok(mut slot) = self.config.lock() {
                *slot = config;
            }
            self.save_config();
        }
    }

    /// The voice is fetched on its own thread; the interface only watches for
    /// the answer.
    fn start_voice_install(&mut self) {
        let (sender, receiver) = std::sync::mpsc::channel();
        let target = self.voice_dir.clone();
        let progress = Arc::clone(&self.voice_progress);
        std::thread::spawn(move || {
            let result = voiceos_speak::model::download(&target, |done, _| {
                progress.store(done, std::sync::atomic::Ordering::Relaxed);
                true
            });
            let _ = sender.send(result);
        });
        self.voice_installing = Some(receiver);
    }

    fn reap_voice_install(&mut self) {
        let Some(receiver) = &self.voice_installing else { return };
        match receiver.try_recv() {
            Ok(Ok(())) => {
                self.voice_installing = None;
            }
            Ok(Err(error)) => {
                self.notice = Some(format!("The voice could not be installed: {error}"));
                self.voice_installing = None;
            }
            Err(std::sync::mpsc::TryRecvError::Empty) => {}
            Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                self.voice_installing = None;
            }
        }
    }

    // -----------------------------------------------------------------------
    // Settings
    // -----------------------------------------------------------------------

    fn settings(&mut self, ui: &mut egui::Ui) {
        ui.add_space(12.0);
        ui.heading("Settings");
        ui.add_space(10.0);

        let mut changed = false;
        let mut quit_requested = false;
        let mut config = match self.config.lock() {
            Ok(config) => config.clone(),
            Err(_) => return,
        };

        egui::ScrollArea::vertical().show(ui, |ui| {
            ui.label(egui::RichText::new("Dictation shortcut").strong());
            ui.label(
                egui::RichText::new(
                    "Tap it to start, tap again to put the words in. Or hold it, and the words go in when you let go.",
                )
                .small()
                .weak(),
            );
            let current = hotkey::Shortcut::from_settings(&config.hotkey);
            ui.horizontal(|ui| {
                ui.label(egui::RichText::new(current.label()).monospace());
                if self.recording_shortcut {
                    ui.label(egui::RichText::new("Press the new shortcut… (Esc cancels)").small());
                    let pressed = ui.input(|input| {
                        input.events.iter().find_map(|event| match event {
                            egui::Event::Key { key, pressed: true, modifiers, .. } => Some((*key, *modifiers)),
                            _ => None,
                        })
                    });
                    if let Some((key, modifiers)) = pressed {
                        if key == egui::Key::Escape {
                            self.recording_shortcut = false;
                        } else if let Some(key) = hotkey::Key::from_egui(key) {
                            let chosen = hotkey::Shortcut {
                                ctrl: modifiers.ctrl,
                                alt: modifiers.alt,
                                shift: modifiers.shift,
                                super_key: false,
                                key,
                            };
                            if chosen.is_allowed() {
                                config.hotkey = chosen.settings_name();
                                hotkey::set_shortcut(chosen);
                                changed = true;
                                self.recording_shortcut = false;
                            } else {
                                self.notice = Some("Use Ctrl or Alt with it, or an F-key on its own.".into());
                            }
                        }
                    }
                } else if ui.button("Change").clicked() {
                    self.recording_shortcut = true;
                }
            });
            ui.add_space(16.0);

            ui.label(egui::RichText::new("Microphone").strong());
            egui::ComboBox::from_id_salt("microphone")
                .selected_text(if config.selected_mic_uid.is_empty() {
                    "System default".to_string()
                } else {
                    config.selected_mic_uid.clone()
                })
                .show_ui(ui, |ui| {
                    if ui.selectable_label(config.selected_mic_uid.is_empty(), "System default").clicked() {
                        config.selected_mic_uid.clear();
                        changed = true;
                    }
                    for name in &self.input_devices {
                        if ui.selectable_label(&config.selected_mic_uid == name, name).clicked() {
                            config.selected_mic_uid = name.clone();
                            changed = true;
                        }
                    }
                });
            ui.add_space(16.0);

            ui.label(egui::RichText::new("Language").strong());
            ui.label(
                egui::RichText::new(
                    "Auto-detect works well. Setting it explicitly is faster and more accurate, and it also decides which filler words get removed.",
                )
                .small()
                .weak(),
            );
            // Only the two languages actually dictated in. Whisper can do far
            // more, but every extra entry is one more way to leave the app in a
            // language that silently mistranscribes everything. "Auto-detect"
            // is clamped to these two as well, in `asr.rs`.
            let languages = [("auto", "Auto-detect"), ("en", "English"), ("de", "German")];
            egui::ComboBox::from_id_salt("language")
                .selected_text(
                    languages
                        .iter()
                        .find(|(code, _)| *code == config.language)
                        .map(|(_, label)| *label)
                        .unwrap_or("Auto-detect"),
                )
                .show_ui(ui, |ui| {
                    for (code, label) in languages {
                        if ui.selectable_label(config.language == code, label).clicked() {
                            config.language = code.to_string();
                            changed = true;
                        }
                    }
                });
            ui.add_space(20.0);

            ui.label(egui::RichText::new("Text").strong());
            changed |= ui.checkbox(&mut config.remove_fillers, "Remove filler words").changed();
            changed |= ui
                .checkbox(&mut config.smart_formatting, "Spoken commands become structure")
                .changed();
            ui.label(
                egui::RichText::new("\"new line\", \"new paragraph\", \"bullet point\", \"number one…\"")
                    .small()
                    .weak(),
            );
            changed |= ui
                .checkbox(
                    &mut config.plain_short_fragments,
                    "One or two words go in without a capital or a full stop",
                )
                .changed();
            changed |= ui
                .checkbox(
                    &mut config.return_ends_dictation,
                    "Return ends a hands-free dictation",
                )
                .changed();
            ui.label(
                egui::RichText::new(
                    "Once you have said something, the first Return stops the microphone and types your words instead of reaching the app. The next Return sends them. A short tap of the dictation key does the same. The loop is left alone.",
                )
                .small()
                .weak(),
            );
            changed |= ui.checkbox(&mut config.lowercase_output, "Always lowercase").changed();
            changed |= ui.checkbox(&mut config.remove_punctuation, "Remove punctuation").changed();

            ui.add_space(20.0);
            ui.label(egui::RichText::new("Window").strong());
            changed |= ui
                .checkbox(
                    &mut config.keep_running_on_close,
                    "Closing the window leaves VoiceOS running",
                )
                .changed();
            ui.label(
                egui::RichText::new(
                    "On, the window minimises and the dictation key keeps working. Off, closing the window quits.",
                )
                .small()
                .weak(),
            );
            #[cfg(target_os = "linux")]
            {
                let mut at_login = crate::linux::starts_at_login();
                if ui.checkbox(&mut at_login, "Start VoiceOS when I log in").changed() {
                    if let Err(error) = crate::linux::set_start_at_login(at_login) {
                        self.notice = Some(format!("Could not change it: {error}"));
                    }
                }
            }
            ui.add_space(8.0);
            if ui.button("Quit VoiceOS").clicked() {
                quit_requested = true;
            }

            ui.add_space(20.0);
            ui.label(egui::RichText::new("Where things are kept").strong());
            ui.label(egui::RichText::new(paths::config_dir().display().to_string()).small().weak());
            if ui.small_button("Open folder").clicked() {
                open_folder(&paths::config_dir());
            }
        });

        if changed {
            if let Ok(mut slot) = self.config.lock() {
                *slot = config;
            }
            self.save_config();
        }
        if quit_requested {
            self.quitting = true;
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
        }
    }

    /// Closing the window normally leaves the program running, because a
    /// dictation key that stops working when a window is closed is a genuinely
    /// unpleasant surprise. The window minimises instead and stays in the
    /// taskbar, which is how it is brought back. Quit is an explicit button in
    /// the settings, and the setting above turns this behaviour off for anyone
    /// who wants a close button that means close.
    fn handle_close_request(&mut self, ctx: &egui::Context) {
        if self.quitting {
            return;
        }
        if !ctx.input(|i| i.viewport().close_requested()) {
            return;
        }
        let keep = self
            .config
            .lock()
            .map(|c| c.keep_running_on_close)
            .unwrap_or(true);
        if !keep {
            return;
        }
        ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
        ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(true));
    }

    // -----------------------------------------------------------------------
    // Vocabulary
    // -----------------------------------------------------------------------

    /// Two lists of rules that run on every transcript, in the shared core.
    ///
    /// The dictionary fixes words whisper gets wrong — names, jargon, spellings
    /// it has never seen. Snippets go the other way: a short thing you say
    /// expands into a long thing you did not want to dictate.
    fn vocabulary(&mut self, ui: &mut egui::Ui) {
        ui.add_space(12.0);
        ui.heading("Vocabulary");
        ui.add_space(4.0);
        ui.label("Rules applied to every transcript, before the text reaches whatever you are typing in.");
        ui.add_space(14.0);

        let mut config = match self.config.lock() {
            Ok(config) => config.clone(),
            Err(_) => return,
        };
        let mut changed = false;

        egui::ScrollArea::vertical().show(ui, |ui| {
            changed |= Self::rule_list(
                ui,
                "Dictionary",
                "Whole words, ignoring case. For names and spellings whisper keeps getting wrong.",
                "heard",
                "written",
                &mut config.dictionary,
            );
            ui.add_space(20.0);
            changed |= Self::rule_list(
                ui,
                "Snippets",
                "Any phrase, anywhere. A short cue becomes something longer you did not want to say out loud.",
                "say this",
                "get this",
                &mut config.snippets,
            );
        });

        if changed {
            if let Ok(mut slot) = self.config.lock() {
                *slot = config;
            }
            self.save_config();
        }
    }

    /// One editable list. Returns true when anything was changed, so the caller
    /// can save; saving on every keystroke is cheap and means nothing is ever
    /// lost by closing the window mid-edit.
    fn rule_list(
        ui: &mut egui::Ui,
        title: &str,
        explanation: &str,
        left_hint: &str,
        right_hint: &str,
        rules: &mut Vec<voiceos_core::config::Replacement>,
    ) -> bool {
        let mut changed = false;
        let mut remove: Option<usize> = None;

        ui.label(egui::RichText::new(title).strong());
        ui.label(egui::RichText::new(explanation).small().weak());
        ui.add_space(8.0);

        for (index, rule) in rules.iter_mut().enumerate() {
            ui.horizontal(|ui| {
                changed |= ui
                    .add(
                        egui::TextEdit::singleline(&mut rule.from)
                            .hint_text(left_hint)
                            .desired_width(200.0),
                    )
                    .changed();
                ui.label("→");
                changed |= ui
                    .add(
                        egui::TextEdit::singleline(&mut rule.to)
                            .hint_text(right_hint)
                            .desired_width(260.0),
                    )
                    .changed();
                if ui.small_button("Remove").clicked() {
                    remove = Some(index);
                }
            });
        }

        if let Some(index) = remove {
            rules.remove(index);
            changed = true;
        }

        ui.add_space(6.0);
        if ui.button(format!("Add a {} rule", title.to_lowercase())).clicked() {
            rules.push(voiceos_core::config::Replacement {
                id: String::new(),
                from: String::new(),
                to: String::new(),
            });
            changed = true;
        }
        changed
    }
}

fn open_folder(path: &std::path::Path) {
    #[cfg(windows)]
    let _ = std::process::Command::new("explorer").arg(path).spawn();
    #[cfg(target_os = "macos")]
    let _ = std::process::Command::new("open").arg(path).spawn();
    #[cfg(all(not(windows), not(target_os = "macos")))]
    let _ = std::process::Command::new("xdg-open").arg(path).spawn();
}

/// What the voice server should know from the settings.
pub fn voice_settings_from(config: &Config) -> voiceos_speak::protocol::VoiceSettings {
    voiceos_speak::protocol::VoiceSettings {
        voice: config.speech_voice.clone(),
        speed: config.speech_speed,
        muted: !(config.speech_enabled && config.speak_replies),
    }
}

/// voiceos-speak, which Claude Code runs as its hook, lives beside this program.
fn speak_program() -> Option<PathBuf> {
    let name = if cfg!(windows) { "voiceos-speak.exe" } else { "voiceos-speak" };
    let dir = std::env::current_exe().ok()?.parent()?.to_path_buf();
    let program = dir.join(name);
    program.is_file().then_some(program)
}

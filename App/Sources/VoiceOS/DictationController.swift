import AppKit

/// Orchestrates one dictation cycle: record while key held, transcribe on
/// release, insert result into the frontmost app.
final class DictationController {
    private let recorder = AudioRecorder()
    private let overlay = OverlayController()
    private var transcriber: WhisperTranscriber?
    private var startedAt: Date?
    private var busy = false
    private var mode: DictationMode = .normal

    private let transcribeQueue = DispatchQueue(label: "voiceos.transcribe", qos: .userInitiated)

    init() {
        recorder.onLevel = { [weak self] level in
            self?.overlay.model.pushLevel(level)
        }
    }

    /// Brings the audio engine up before it is needed, so the first press does
    /// not wait for it.
    /// Kept as a call site so the launch sequence reads the same, but the
    /// warm-up itself now does nothing. See `AudioRecorder.warmUp`.
    func prewarm() { recorder.warmUp() }

    func startListening(mode: DictationMode = .normal) {
        guard !busy, !recorder.isRecording else { return }
        self.mode = mode
        do {
            try recorder.start()
            startedAt = Date()
            overlay.show(.listening)
        } catch {
            overlay.show(.error("Microphone unavailable"))
            overlay.hide(after: 1.6)
        }
    }

    func stopAndTranscribe() {
        guard recorder.isRecording else { return }
        let samples = recorder.stop()
        let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0

        // Ignore accidental taps.
        guard duration > 0.3, samples.count > 4800 else {
            overlay.hide()
            return
        }

        // Whisper invents a phrase when handed silence, so silence never
        // reaches it.
        guard !SpeechGate.isSilent(samples) else {
            overlay.update(.error("No speech detected"))
            overlay.hide(after: 1.4)
            return
        }

        busy = true
        overlay.update(.processing)

        // Frontmost app now = the target we'll paste into (we're an accessory app).
        let targetApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown"
        let mode = self.mode

        transcribeQueue.async { [weak self] in
            guard let self else { return }
            let result: Result<String, Error> = Result {
                if self.transcriber == nil {
                    self.transcriber = try WhisperTranscriber()
                }
                let wavURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("voiceos-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: wavURL) }
                try WAVWriter.write(samples: samples, to: wavURL)
                return try self.transcriber!.transcribe(wavURL: wavURL)
            }

            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let raw) where !raw.isEmpty && !SpeechGate.isPhantom(raw):
                    let clean = mode == .cleanup
                    let text = TextProcessor.process(raw, forceLowercase: clean, forceRemovePunctuation: clean)
                    if text.isEmpty {
                        self.overlay.update(.error("No speech detected"))
                        self.overlay.hide(after: 1.4)
                        return
                    }
                    if mode == .quickNote {
                        QuickNote.create(text)
                        HistoryStore.shared.add(text: text, appName: "Notes", duration: duration)
                    } else {
                        TextInserter.insert(text)
                        HistoryStore.shared.add(text: text, appName: targetApp, duration: duration)
                    }
                    self.overlay.update(.done)
                    self.overlay.hide(after: 0.7)
                case .success:
                    self.overlay.update(.error("No speech detected"))
                    self.overlay.hide(after: 1.4)
                case .failure(let error):
                    NSLog("VoiceOS transcription error: \(error.localizedDescription)")
                    self.overlay.update(.error("Transcription failed"))
                    self.overlay.hide(after: 1.6)
                }
            }
        }
    }

    func cancel() {
        guard recorder.isRecording else { return }
        _ = recorder.stop()
        overlay.hide()
    }
}

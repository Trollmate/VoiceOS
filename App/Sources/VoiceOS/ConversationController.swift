import AppKit
import Carbon.HIToolbox

/// Hands-free back and forth: the microphone stays open while you think, closes
/// on a spoken phrase, and reopens by itself when Claude asks something.
///
/// Ordinary dictation records while a key is held and transcribes once on
/// release. That cannot work here — to hear "stop dictation" the audio has to
/// be transcribed while it is still being spoken. So this keeps recording and
/// transcribes a short rolling window every couple of seconds, purely to watch
/// for command phrases. The final text still comes from one transcription of
/// the whole recording, which is more accurate than stitching windows together.
final class ConversationController: ObservableObject {
    static let shared = ConversationController()

    enum State: Equatable {
        case off
        case listening
        case thinking       // transcribing what was said
        case waiting        // Claude is working or speaking
    }

    /// Latched is one hands-free dictation: it sends once and stops. Loop keeps
    /// handing the turn back and forth until it is switched off.
    enum Mode: Equatable {
        case latched
        case loop
    }

    @Published private(set) var state: State = .off {
        didSet { LoopIndicatorController.shared.update(state: state) }
    }
    @Published private(set) var mode: Mode = .loop
    @Published private(set) var heard = ""

    private let recorder = AudioRecorder()
    private var transcriber: WhisperTranscriber?

    private var captured: [Float] = []
    private let sampleLock = NSLock()

    private var watchTimer: Timer?
    private var turnTimer: Timer?
    private var openedAt: Date?
    /// Turn handovers older than this are stale and must not reopen the mic.
    private var turnValidFrom: TimeInterval = 0

    private let queue = DispatchQueue(label: "voiceos.conversation", qos: .userInitiated)
    private let sampleRate = 16000

    /// Phrases that end a dictation. Whisper punctuates inconsistently, so
    /// matching is done on letters only.
    private static let sendPhrases = [
        "stop dictation", "stop diction", "end dictation", "dictation end",
    ]
    private static let cancelPhrases = ["scratch that", "forget that", "cancel dictation"]
    /// Leaves conversation mode altogether rather than ending one dictation.
    private static let exitPhrases = ["stop conversation", "conversation stop", "end conversation"]
    /// "send" is an ordinary word, so it only counts when it is the last thing
    /// said — otherwise a sentence mentioning it would submit halfway through.
    private static let trailingSendPhrases = ["send", "send it", "send that"]

    private init() {}

    var isActive: Bool { state != .off }

    // MARK: - Mode

    /// Triple tap, or the keyboard shortcut.
    func toggleLoop() {
        if isActive && mode == .loop {
            stop(reason: "Conversation mode off")
        } else {
            start(mode: .loop)
        }
    }

    /// Double tap. Tapping again while it is listening sends what was said,
    /// which is how he asked for it to work: no key held, no reach back.
    func toggleLatched() {
        if isActive {
            if state == .listening {
                finish(send: true)
            } else {
                stop(reason: "Dictation off")
            }
            return
        }
        start(mode: .latched)
    }

    func toggle() { toggleLoop() }

    func start(mode: Mode = .loop) {
        guard state == .off else { return }
        self.mode = mode
        LoopIndicatorController.shared.setLoop(mode == .loop)
        LoopIndicatorController.shared.show()
        openMic()
        if mode == .loop { startTurnPolling() }
    }

    func stop(reason: String?) {
        watchTimer?.invalidate(); watchTimer = nil
        turnTimer?.invalidate(); turnTimer = nil
        if recorder.isRecording { _ = recorder.stop() }
        LoopIndicatorController.shared.hide()
        state = .off
    }

    // MARK: - Microphone

    private func openMic() {
        guard !recorder.isRecording else { return }

        sampleLock.lock(); captured.removeAll(keepingCapacity: true); sampleLock.unlock()

        recorder.onLevel = { level in LoopIndicatorController.shared.pushLevel(level) }
        recorder.onSamples = { [weak self] chunk in
            guard let self else { return }
            self.sampleLock.lock()
            self.captured.append(contentsOf: chunk)
            self.sampleLock.unlock()
        }

        do {
            try recorder.start()
        } catch {
            LoopIndicatorController.shared.flash(.error("Microphone unavailable"))
            stop(reason: nil)
            return
        }

        openedAt = Date()
        state = .listening
        heard = ""

        // Long enough that a window holds a whole phrase, short enough that the
        // end of a dictation is noticed promptly.
        watchTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.checkForCommand()
        }
    }

    // MARK: - Watching for the end phrase

    private func checkForCommand() {
        guard state == .listening, recorder.isRecording else { return }

        sampleLock.lock()
        // The last six seconds is plenty to contain a short command phrase, and
        // keeps the cost of each check flat no matter how long the dictation runs.
        let window = Array(captured.suffix(sampleRate * 6))
        sampleLock.unlock()

        guard window.count > sampleRate / 2 else { return }

        queue.async { [weak self] in
            guard let self, let text = self.transcribe(window)?.lowercased() else { return }

            let letters = text.filter { $0.isLetter || $0.isWhitespace }
                .trimmingCharacters(in: .whitespaces)

            if Self.exitPhrases.contains(where: letters.contains) {
                DispatchQueue.main.async { self.stop(reason: "Conversation mode off") }
                return
            }

            if Self.cancelPhrases.contains(where: letters.contains) {
                DispatchQueue.main.async { self.finish(send: false) }
                return
            }

            if Self.sendPhrases.contains(where: letters.contains) {
                DispatchQueue.main.async { self.finish(send: true) }
                return
            }

            // "send" only ends a dictation when he has actually stopped talking
            // after it. Without this, saying "send me the file" submits on the
            // word itself, because it is the last thing in the window so far.
            if Self.endsWithSend(letters), self.tailIsSilent() {
                DispatchQueue.main.async { self.finish(send: true) }
            }
        }
    }

    // MARK: - Finishing a turn

    private func finish(send: Bool) {
        guard recorder.isRecording else { return }

        watchTimer?.invalidate(); watchTimer = nil
        _ = recorder.stop()

        sampleLock.lock()
        let all = captured
        sampleLock.unlock()

        guard send else {
            openMic()
            return
        }

        state = .thinking

        // Silence never reaches whisper: fed nothing, it invents a phrase.
        guard !SpeechGate.isSilent(all) else {
            LoopIndicatorController.shared.flash(.error("Nothing was said"))
            if mode == .latched { stop(reason: nil) } else { openMic() }
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            let raw = self.transcribe(all) ?? ""
            let text = Self.stripCommandPhrases(TextProcessor.process(raw))

            DispatchQueue.main.async {
                guard !text.isEmpty, !SpeechGate.isPhantom(text) else {
                    LoopIndicatorController.shared.flash(.error("Nothing was said"))
                    // Latched mode is one dictation: reopening on an empty
                    // result would leave the mic open with nothing to end it.
                    if self.mode == .latched {
                        self.stop(reason: "Nothing was said")
                    } else {
                        self.openMic()
                    }
                    return
                }

                self.heard = text

                // Anything the daemon is already holding belongs to an earlier
                // exchange. Left there, it reopens the microphone the instant
                // this turn starts — while the reply is still being spoken —
                // and the microphone then records the reply itself.
                self.turnValidFrom = Date().timeIntervalSince1970
                self.queue.async { _ = VoiceClaude.request(["command": "turn"], timeoutSeconds: 2) }

                self.state = .waiting
                HistoryStore.shared.add(
                    text: text,
                    appName: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown",
                    duration: Date().timeIntervalSince(self.openedAt ?? Date())
                )

                // Insert, then Return — the point of the loop is that nothing
                // needs a keyboard.
                TextInserter.insert(text)

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    switch self.mode {
                    case .latched:
                        // Text only — no Return. He reads it, fixes anything
                        // the transcription got wrong, and sends it himself.
                        self.stop(reason: nil)
                        LoopIndicatorController.shared.flash(.done, for: 0.9)

                    case .loop:
                        // Hands-free is the whole point here, so this one sends.
                        Self.pressReturn()
                    }
                }
            }
        }
    }

    /// True when the last stretch of audio is quiet — he has stopped speaking.
    private func tailIsSilent(seconds: Double = 0.9, threshold: Float = 0.012) -> Bool {
        sampleLock.lock()
        let tail = Array(captured.suffix(Int(Double(sampleRate) * seconds)))
        sampleLock.unlock()

        guard tail.count > sampleRate / 4 else { return false }

        var sum: Float = 0
        for sample in tail { sum += sample * sample }
        return sqrt(sum / Float(tail.count)) < threshold
    }

    /// True when the window ends on "send" — the last word, not one in passing.
    static func endsWithSend(_ letters: String) -> Bool {
        let words = letters.split(separator: " ").map(String.init)
        guard let last = words.last else { return false }

        if last == "send" { return true }
        // "send it" / "send that" also read as finished.
        if words.count >= 2, words[words.count - 2] == "send",
           last == "it" || last == "that" {
            return true
        }
        return false
    }

    /// Whisper hears the end phrase too, so it has to come back off the text.
    static func stripCommandPhrases(_ text: String) -> String {
        var out = text
        for phrase in sendPhrases + cancelPhrases + exitPhrases + trailingSendPhrases {
            guard let range = out.range(of: phrase, options: [.caseInsensitive, .backwards]) else { continue }
            out.removeSubrange(range)
        }
        return out
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",.;: "))
    }

    // MARK: - Waiting for Claude

    /// The daemon reports when a spoken reply ended in a question. That is the
    /// signal to open the microphone again — a statement does not reopen it.
    private func startTurnPolling() {
        turnTimer?.invalidate()
        turnTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self, self.state == .waiting else { return }

            self.queue.async {
                // Any finished reply hands the turn back, not only one that ends
                // in a question. Requiring a question mark stranded the loop
                // whenever a reply happened to end in a full stop — which is
                // most of them.
                guard let data = VoiceClaude.request(["command": "turn"], timeoutSeconds: 2),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      object["at"] != nil
                else { return }

                // A handover from before this turn began is stale.
                let at = (object["at"] as? Double) ?? 0
                guard at >= self.turnValidFrom else { return }

                // And nothing may still be speaking or queued, or the mic would
                // open into the middle of it.
                guard VoiceClaude.pendingCount() == 0 else { return }

                DispatchQueue.main.async {
                    guard self.state == .waiting else { return }
                    // A short beat so the tail of the audio is not caught.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard self.state == .waiting else { return }
                        self.openMic()
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func transcribe(_ samples: [Float]) -> String? {
        do {
            if transcriber == nil { transcriber = try WhisperTranscriber() }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("voiceos-loop-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            try WAVWriter.write(samples: samples, to: url)
            return try transcriber?.transcribe(wavURL: url)
        } catch {
            NSLog("VoiceOS conversation transcription failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func pressReturn() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_Return)
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)?.post(tap: .cghidEventTap)
    }
}

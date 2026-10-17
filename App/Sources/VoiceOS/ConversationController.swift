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
        case review         // text is on screen, waiting for "send"
        case waiting        // Claude is working or speaking
    }

    /// Latched is one hands-free dictation: it sends once and stops. Loop keeps
    /// handing the turn back and forth until it is switched off.
    enum Mode: Equatable {
        case latched
        case loop
        /// Opened by itself because Claude asked something. Closes again on its
        /// own if nothing is said, so an unattended machine does not sit there
        /// recording the room.
        case autoQuestion
    }

    @Published private(set) var state: State = .off {
        didSet {
            LoopIndicatorController.shared.update(state: state)
            refreshReturnKey()
        }
    }
    @Published private(set) var mode: Mode = .loop
    @Published private(set) var heard = ""

    private let recorder = AudioRecorder()
    private var transcriber: WhisperTranscriber?

    private var captured: [Float] = []
    private let sampleLock = NSLock()

    private var watchTimer: Timer?
    private var turnTimer: Timer?
    private var questionTimer: Timer?
    private var idleCloseTimer: Timer?
    private var heardSpeech = false
    /// Level frames loud enough to be speech since the microphone opened. One
    /// frame is a cough or a key being struck; a few in a row is somebody
    /// talking, and only then may a key press end the dictation.
    private var speechFrames = 0
    private static let speechFramesForKey = 3
    /// A dictation the push-to-talk key interrupted, kept until the key comes
    /// back up and shows whether that was a tap or the start of a hold.
    private var parked: Parked?
    private var keyFinishAt: Date?

    private struct Parked {
        let samples: [Float]
        let appending: Bool
        let openedAt: Date?
        let mode: Mode
    }
    /// The next reviewed text is being added to words already on screen.
    private var appendingToReview = false
    /// Turn timestamps at or below this have already been acted on.
    private var lastHandledTurn: TimeInterval = 0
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
    /// Bare "stop" ends the dictation but does NOT submit: the text goes on
    /// screen to be read first. It only counts as the last word said, so
    /// "stop dictation" and "stop conversation" are unaffected.
    private static let reviewWord = "stop"
    /// Said while reading the text back: reopens the microphone so more can be
    /// added to what is already on screen.
    private static let resumePhrases = ["continue", "keep going", "carry on", "add to that"]

    /// How long the room has to stay quiet after "stop" before it counts.
    private static let stopSilenceSeconds = 1.0
    /// How long an automatically opened mic waits for speech before closing.
    private static let autoCloseSeconds = 10.0
    /// Longer while reviewing — reading the text takes more time than deciding
    /// to start talking.
    private static let reviewCloseSeconds = 30.0

    private init() {}

    var isActive: Bool { state != .off }

    // MARK: - Opening on a question

    /// Runs for the whole life of the app, not just inside conversation mode.
    /// When a spoken reply ends in a question, the microphone opens by itself.
    func startQuestionWatch() {
        questionTimer?.invalidate()
        // Anything the daemon is already holding belongs to before we started.
        lastHandledTurn = Date().timeIntervalSince1970
        questionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.pollForQuestion()
        }
    }

    private func pollForQuestion() {
        guard Prefs.shared.autoOpenOnQuestion, state == .off else { return }
        queue.async { [weak self] in
            guard let self,
                  let data = VoiceClaude.request(["command": "turn"], timeoutSeconds: 1),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let at = object["at"] as? Double,
                  (object["question"] as? Bool) == true
            else { return }
            // Nothing may still be speaking, or the mic opens into the reply.
            guard VoiceClaude.pendingCount() == 0 else { return }

            DispatchQueue.main.async {
                guard self.state == .off, Prefs.shared.autoOpenOnQuestion,
                      at > self.lastHandledTurn else { return }
                self.lastHandledTurn = at
                self.start(mode: .autoQuestion)
            }
        }
    }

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
        idleCloseTimer?.invalidate(); idleCloseTimer = nil
        appendingToReview = false
        if recorder.isRecording { _ = recorder.stop() }
        LoopIndicatorController.shared.hide()
        state = .off
    }

    // MARK: - Microphone

    private func openMic(reviewing: Bool = false) {
        guard !recorder.isRecording else { return }

        sampleLock.lock(); captured.removeAll(keepingCapacity: true); sampleLock.unlock()

        recorder.onLevel = { [weak self] level in
            LoopIndicatorController.shared.pushLevel(level)
            if level > 0.02, let self {
                self.heardSpeech = true
                self.speechFrames += 1
                // The moment there is something to finish, Return starts to mean it.
                if self.speechFrames == Self.speechFramesForKey { self.refreshReturnKey() }
            }
        }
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
        // Reset before the state changes: the change re-decides whether Return
        // is caught, and must not decide it on the last dictation's count.
        heardSpeech = false
        speechFrames = 0
        state = reviewing ? .review : .listening
        if !reviewing { heard = "" }

        // Nothing said at all after the mic opened itself: close again rather
        // than record an empty room.
        idleCloseTimer?.invalidate()
        if mode == .autoQuestion {
            let limit = reviewing ? Self.reviewCloseSeconds : Self.autoCloseSeconds
            idleCloseTimer = Timer.scheduledTimer(withTimeInterval: limit, repeats: false) { [weak self] _ in
                guard let self, !self.heardSpeech else { return }
                guard self.state == .listening || self.state == .review else { return }
                // In review the words are already on screen, so closing the mic
                // costs nothing — he can still press Return himself.
                self.stop(reason: nil)
            }
        }

        // Polled often, because the wait for a command to register is the poll
        // interval plus the silence it requires — a two-second poll made a
        // one-second rule feel like three. Transcribing that often would be
        // wasteful, so checkForCommand gates on a cheap silence test first and
        // only transcribes once he has actually paused.
        watchTimer = Timer.scheduledTimer(withTimeInterval: reviewing ? 0.5 : 0.6,
                                          repeats: true) { [weak self] _ in
            self?.checkForCommand()
        }
    }

    // MARK: - Watching for the end phrase

    private func checkForCommand() {
        guard state == .listening || state == .review, recorder.isRecording else { return }

        // Nobody ends a dictation mid-word, so a command can only be there once
        // he has stopped talking. Checking that first costs an RMS over a
        // fraction of a second and skips the transcription entirely while he is
        // still speaking — which is most of the time.
        guard tailIsSilent(seconds: 0.3, threshold: 0.02) else { return }

        sampleLock.lock()
        // Four seconds holds any of the command phrases with room to spare, and
        // keeps each check cheap no matter how long the dictation runs.
        let window = Array(captured.suffix(sampleRate * 4))
        sampleLock.unlock()

        guard window.count > sampleRate / 2 else { return }
        let reviewing = state == .review

        queue.async { [weak self] in
            guard let self, let text = self.transcribe(window)?.lowercased() else { return }

            let letters = text.filter { $0.isLetter || $0.isWhitespace }
                .trimmingCharacters(in: .whitespaces)

            if Self.exitPhrases.contains(where: letters.contains) {
                DispatchQueue.main.async { self.stop(reason: "Conversation mode off") }
                return
            }

            // Reviewing: the text is already on screen, so the only thing left
            // to hear is the word that submits it. No silence check here — he
            // asked for it to go the moment it is said.
            if reviewing {
                if Self.resumePhrases.contains(where: letters.contains) {
                    DispatchQueue.main.async { self.resumeFromReview() }
                    return
                }
                if Self.endsWithSend(letters) {
                    DispatchQueue.main.async { self.sendReviewed() }
                }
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
                return
            }

            // Bare "stop" ends the dictation but holds it back for reading.
            // Two seconds of quiet, so it is not caught mid-sentence.
            if Self.endsWithWord(letters, Self.reviewWord),
               self.tailIsSilent(seconds: Self.stopSilenceSeconds) {
                DispatchQueue.main.async { self.finish(send: true, review: true) }
            }
        }
    }

    // MARK: - Finishing a turn

    /// `review` holds the text back: it is inserted for reading, and only goes
    /// when "send" is heard.
    private func finish(send: Bool, review: Bool = false) {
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
            var text = Self.stripCommandPhrases(TextProcessor.process(raw))
            if review { text = Self.stripTrailingWord(text, Self.reviewWord) }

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

                // Reviewing stops here: put the words on screen and wait to be
                // told to send them. Nothing is submitted yet.
                if review {
                    // Continuing a review types on after what is already there,
                    // so the two need a space between them.
                    let addition = self.appendingToReview && !text.hasPrefix(" ") ? " " + text : text
                    self.appendingToReview = false
                    self.deliver(addition, mode: self.mode) { self.openMic(reviewing: true) }
                    return
                }

                // Anything the daemon is already holding belongs to an earlier
                // exchange. Left there, it reopens the microphone the instant
                // this turn starts — while the reply is still being spoken —
                // and the microphone then records the reply itself.
                self.turnValidFrom = Date().timeIntervalSince1970
                self.queue.async { _ = VoiceClaude.request(["command": "turn"], timeoutSeconds: 2) }

                self.state = .waiting
                let duration = Date().timeIntervalSince(self.openedAt ?? Date())

                // Insert, then Return — the point of the loop is that nothing
                // needs a keyboard.
                self.deliver(text, mode: self.mode) {
                    HistoryStore.shared.add(
                        text: text,
                        appName: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown",
                        duration: duration
                    )

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                        switch self.mode {
                        case .autoQuestion, .latched:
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
    }

    // MARK: - Where the words go

    /// Types the words, then calls `then`. A microphone that opened because
    /// Claude asked something is answering Claude, so Claude is brought forward
    /// first if he has wandered off to another window in the meantime. Every
    /// other mode was started by hand, wherever the cursor already was, and
    /// types right there.
    private func deliver(_ text: String, mode: Mode, then: @escaping () -> Void) {
        guard mode == .autoQuestion, Prefs.shared.answerInClaude else {
            TextInserter.insert(text)
            then()
            return
        }
        ClaudeWindow.bringForward {
            TextInserter.insert(text)
            then()
        }
    }

    // MARK: - Ending by key

    /// True when a key press may end the dictation: the microphone is open, in
    /// a mode that types the words and leaves the sending to him, and he has
    /// actually said something. That last part matters — the microphone opens
    /// by itself, quite possibly while he is typing somewhere else, and a
    /// Return he meant for that must not be taken away for a dictation that
    /// never started.
    var canFinishByKey: Bool {
        state == .listening && mode != .loop && recorder.isRecording
            && speechFrames >= Self.speechFramesForKey
    }

    /// The words are on screen and the microphone is only waiting for "send".
    var isReviewing: Bool { state == .review && mode != .loop }

    /// A key-ended dictation is on its way to the screen, or only just got
    /// there. A second tap arriving in that moment is the tail of the same
    /// gesture, not a request to start a new dictation.
    var recentlyFinishedByKey: Bool {
        keyFinishAt.map { Date().timeIntervalSince($0) < 1.5 } ?? false
    }

    /// Return, pressed while dictating. Ends the dictation the way "stop
    /// dictation" would, without the phrase and without the wait.
    func finishByKey() {
        guard canFinishByKey else { return }
        watchTimer?.invalidate(); watchTimer = nil
        idleCloseTimer?.invalidate(); idleCloseTimer = nil
        _ = recorder.stop()

        sampleLock.lock()
        let all = captured
        sampleLock.unlock()

        finishByHand(samples: all, appending: appendingToReview, openedAt: openedAt, mode: mode)
    }

    /// The push-to-talk key went down. It always gets the microphone, at once —
    /// a hold must not lose its first word waiting to see whether it was a tap.
    /// But what was said so far is kept rather than thrown away, because if the
    /// key comes straight back up it was a tap, and a tap means "I am done".
    /// Returns true when something was kept.
    func yieldToPushToTalk() -> Bool {
        let keep = canFinishByKey
        let appending = appendingToReview
        let opened = openedAt
        let current = mode

        stop(reason: nil)

        guard keep else {
            parked = nil
            return false
        }
        sampleLock.lock()
        parked = Parked(samples: captured, appending: appending, openedAt: opened, mode: current)
        sampleLock.unlock()
        return true
    }

    /// The key came straight back up: finish what was interrupted.
    func finishParked() {
        guard let kept = parked else { return }
        parked = nil
        mode = kept.mode
        LoopIndicatorController.shared.show()
        finishByHand(samples: kept.samples, appending: kept.appending,
                     openedAt: kept.openedAt, mode: kept.mode)
    }

    /// The key was held: that was push-to-talk, and the interrupted dictation
    /// is dropped, as it always was.
    func discardParked() { parked = nil }

    /// Return pressed while the words were already on screen. He has sent them
    /// himself, so the microphone that was waiting to hear "send" closes.
    func closeAfterManualSend() {
        guard isReviewing else { return }
        lastHandledTurn = Date().timeIntervalSince1970
        stop(reason: nil)
    }

    /// Transcribes and types a dictation that a key ended. No command phrase was
    /// spoken, so none is stripped — "send me the file" keeps its "send".
    private func finishByHand(samples: [Float], appending: Bool, openedAt: Date?, mode: Mode) {
        appendingToReview = false
        keyFinishAt = Date()
        state = .thinking

        let fail = { [weak self] in
            self?.stop(reason: nil)
            LoopIndicatorController.shared.flash(.error("Nothing was said"))
        }

        // Silence never reaches whisper: fed nothing, it invents a phrase.
        guard !SpeechGate.isSilent(samples) else {
            fail()
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            let raw = self.transcribe(samples) ?? ""
            let text = TextProcessor.process(raw)

            DispatchQueue.main.async {
                guard !text.isEmpty, !SpeechGate.isPhantom(text) else {
                    fail()
                    return
                }

                self.heard = text
                self.keyFinishAt = Date()
                let addition = appending && !text.hasPrefix(" ") ? " " + text : text

                self.deliver(addition, mode: mode) {
                    HistoryStore.shared.add(
                        text: text,
                        appName: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown",
                        duration: Date().timeIntervalSince(openedAt ?? Date())
                    )
                    // The question that opened the microphone has its answer.
                    self.lastHandledTurn = Date().timeIntervalSince1970
                    self.stop(reason: nil)
                    LoopIndicatorController.shared.flash(.done, for: 0.9)
                }
            }
        }
    }

    /// Return is caught only while catching it could mean something: there is
    /// a dictation to finish, or words on screen waiting to be sent.
    func refreshReturnKey() {
        ReturnKeyTap.shared.setArmed((canFinishByKey || isReviewing) && Prefs.shared.returnEndsDictation)
    }

    /// Heard while reading the text back: go on dictating. The cursor is still
    /// at the end of the inserted words, so whatever is said next continues
    /// them. This only ever adds — correcting what is already there is a job
    /// for the keyboard, or for push-to-talk.
    private func resumeFromReview() {
        guard state == .review else { return }
        watchTimer?.invalidate(); watchTimer = nil
        idleCloseTimer?.invalidate(); idleCloseTimer = nil
        if recorder.isRecording { _ = recorder.stop() }
        appendingToReview = true
        openMic(reviewing: false)
    }

    /// "send" heard while the text was on screen: submit it and hand the turn
    /// back. The words were inserted when the review started, so this is only
    /// the Return.
    private func sendReviewed() {
        guard state == .review else { return }
        watchTimer?.invalidate(); watchTimer = nil
        idleCloseTimer?.invalidate(); idleCloseTimer = nil
        if recorder.isRecording { _ = recorder.stop() }

        // This Return is the app's own and must reach the chat.
        ReturnKeyTap.shared.setArmed(false)
        Self.pressReturn()

        switch mode {
        case .loop:
            turnValidFrom = Date().timeIntervalSince1970
            queue.async { _ = VoiceClaude.request(["command": "turn"], timeoutSeconds: 2) }
            state = .waiting
        case .autoQuestion, .latched:
            // Back to idle; the question watcher reopens the mic if the next
            // reply asks something.
            lastHandledTurn = Date().timeIntervalSince1970
            stop(reason: nil)
            LoopIndicatorController.shared.flash(.done, for: 0.9)
        }
    }

    /// True when the window ends on `word` — said last, not in passing.
    static func endsWithWord(_ letters: String, _ word: String) -> Bool {
        letters.split(separator: " ").map(String.init).last == word
    }

    /// Removes a command word from the end only, so an ordinary use of the same
    /// word earlier in the sentence survives.
    static func stripTrailingWord(_ text: String, _ word: String) -> String {
        let punctuation = CharacterSet(charactersIn: ".,!?;: ")
        let trimmed = text.trimmingCharacters(in: punctuation)
        guard trimmed.lowercased().hasSuffix(word) else { return text }
        let cut = trimmed.dropLast(word.count)
        // Only strip when "stop" really is its own word.
        guard cut.isEmpty || cut.last == " " else { return text }
        return String(cut).trimmingCharacters(in: punctuation)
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

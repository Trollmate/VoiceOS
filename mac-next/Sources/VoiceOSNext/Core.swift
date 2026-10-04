import CVoiceOSCore
import Foundation

/// Swift's side of the shared core.
///
/// Everything below is a thin wrapper: no logic lives here, only the work of
/// getting strings and arrays across the C boundary safely. The rule the core
/// uses everywhere is that a call returns the number of bytes or elements it
/// needs, so a first call with no buffer sizes the second one.
enum Core {

    // MARK: - Lifetime

    /// One context for the whole app. The core holds the settings, the tap
    /// counter and the conversation state, so there must be exactly one.
    /// `VoContext` is opaque on the C side, so Swift sees it as an
    /// OpaquePointer. Its settings live in their own directory, which is what
    /// keeps this app from disturbing the original's.
    private static let context: OpaquePointer? = {
        let base = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VoiceOS Next")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.path.withCString { configDir in
            vo_init(configDir, nil)
        }
    }()

    // MARK: - Calling conventions

    /// Runs a core call that returns text. The call is made twice: once to
    /// learn the size, once to fill the buffer.
    private static func string(_ call: (UnsafeMutablePointer<CChar>?, Int) -> Int32) -> String {
        let needed = call(nil, 0)
        guard needed > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: Int(needed))
        let written = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            call(pointer.baseAddress, Int(needed))
        }
        guard written > 0 else { return "" }
        return String(cString: buffer)
    }

    /// Runs a core call that returns a list of actions, the same way.
    private static func actions(_ call: (UnsafeMutablePointer<Int32>?, Int) -> Int32) -> [Action] {
        let count = call(nil, 0)
        guard count > 0 else { return [] }
        var buffer = [Int32](repeating: 0, count: Int(count))
        let written = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            call(pointer.baseAddress, Int(count))
        }
        guard written > 0 else { return [] }
        return buffer.prefix(Int(written)).compactMap(Action.init(rawValue:))
    }

    // MARK: - Settings

    /// The core owns the settings file. The dashboard still edits `Prefs`, so
    /// the two are kept in step by pushing the whole object across before any
    /// call that depends on it.
    static func pushSettings(_ json: String) {
        guard let context else { return }
        json.withCString { _ = vo_config_set(context, $0) }
    }

    static func settingsJSON() -> String {
        guard let context else { return "{}" }
        return string { out, cap in vo_config_get(context, out, cap) }
    }

    // MARK: - Text

    struct ProcessFlags: OptionSet {
        let rawValue: UInt32
        static let lowercase = ProcessFlags(rawValue: VO_FORCE_LOWERCASE)
        static let removePunctuation = ProcessFlags(rawValue: VO_FORCE_REMOVE_PUNCTUATION)
    }

    static func process(_ raw: String, flags: ProcessFlags = []) -> String {
        guard let context else { return raw }
        return raw.withCString { input in
            string { out, cap in vo_text_process(context, input, flags.rawValue, out, cap) }
        }
    }

    static func cleanTranscript(_ raw: String) -> String {
        guard let context else { return raw }
        return raw.withCString { input in
            string { out, cap in vo_text_clean(context, input, out, cap) }
        }
    }

    // MARK: - Spoken commands

    enum Command: Int32 {
        case none = 0, send = 1, discard = 2, exit = 3, review = 4, resume = 5
    }

    /// A command, and how long the room must have been quiet for it to count.
    struct Detection {
        let command: Command
        let silenceSeconds: Double
    }

    static func detect(_ window: String, reviewing: Bool) -> Detection {
        guard let context else { return Detection(command: .none, silenceSeconds: 0) }
        var silence: Double = 0
        let raw = window.withCString { text in
            vo_command_detect(context, text, reviewing ? 1 : 0, &silence)
        }
        return Detection(command: Command(rawValue: raw) ?? .none, silenceSeconds: silence)
    }

    static func stripCommandPhrases(_ text: String) -> String {
        guard let context else { return text }
        return text.withCString { input in
            string { out, cap in vo_command_strip(context, input, out, cap) }
        }
    }

    static func stripTrailingWord(_ text: String, _ word: String) -> String {
        guard let context else { return text }
        return text.withCString { input in
            word.withCString { wordInput in
                string { out, cap in
                    vo_command_strip_trailing(context, input, wordInput, out, cap)
                }
            }
        }
    }

    // MARK: - Audio judgements

    static func isSilent(_ samples: [Float], threshold: Float = VO_SILENCE_THRESHOLD) -> Bool {
        samples.withUnsafeBufferPointer { pointer in
            vo_audio_is_silent(pointer.baseAddress, samples.count, threshold) != 0
        }
    }

    static func tailIsSilent(_ samples: [Float],
                             sampleRate: Int = 16000,
                             seconds: Double = 0.9,
                             threshold: Float = VO_TAIL_THRESHOLD) -> Bool {
        samples.withUnsafeBufferPointer { pointer in
            vo_audio_tail_is_silent(pointer.baseAddress, samples.count, sampleRate,
                                    seconds, threshold) != 0
        }
    }

    static func isPhantom(_ text: String) -> Bool {
        text.withCString { vo_audio_is_phantom($0) != 0 }
    }

    // MARK: - Tap counting

    enum TapEvent: Int32 {
        case none = 0, holdStart = 1, holdEnd = 2, doubleTap = 3, tripleTap = 4, cancel = 5
    }

    enum TapMode: Int32 {
        case normal = 0, cleanup = 1, quickNote = 2
    }

    /// The core reads no clock, so every call carries the time. Uptime is used
    /// rather than wall time: it cannot jump when the system clock is adjusted.
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    static func tapDown(mode: TapMode) -> TapEvent {
        guard let context else { return .none }
        return TapEvent(rawValue: vo_tap_down(context, now, mode.rawValue)) ?? .none
    }

    static func tapUp() -> TapEvent {
        guard let context else { return .none }
        return TapEvent(rawValue: vo_tap_up(context, now)) ?? .none
    }

    /// Must keep being called: this is what lets a third tap claim a sequence
    /// that already looked like a double.
    static func tapTick() -> TapEvent {
        guard let context else { return .none }
        return TapEvent(rawValue: vo_tap_tick(context, now)) ?? .none
    }

    static func tapCancel() -> TapEvent {
        guard let context else { return .none }
        return TapEvent(rawValue: vo_tap_cancel(context)) ?? .none
    }

    // MARK: - Conversation session

    enum Action: Int32 {
        case openMic = 0, openMicReviewing = 1, closeMic = 2, transcribeAll = 3
        case showIndicator = 4, hideIndicator = 5
        case insertText = 6, insertAppended = 7, pressReturn = 8
        case handOverTurn = 9, startTurnPolling = 10, stopTurnPolling = 11
        case recordHistory = 12, flashDone = 13, flashNothingSaid = 14
    }

    enum SessionMode: Int32 {
        case latched = 0, loop = 1, autoQuestion = 2
    }

    enum SessionState: Int32 {
        case off = 0, listening = 1, thinking = 2, review = 3, waiting = 4
    }

    static var sessionState: SessionState {
        guard let context else { return .off }
        return SessionState(rawValue: vo_session_state(context)) ?? .off
    }

    static var sessionMode: SessionMode {
        guard let context else { return .loop }
        return SessionMode(rawValue: vo_session_mode(context)) ?? .loop
    }

    static var watchInterval: Double {
        guard let context else { return 0.6 }
        return vo_session_watch_interval(context)
    }

    /// Nil when the microphone should stay open: only one that opened by itself
    /// closes by itself.
    static var idleCloseSeconds: Double? {
        guard let context else { return nil }
        let value = vo_session_idle_close_seconds(context)
        return value < 0 ? nil : value
    }

    static func sessionStart(_ mode: SessionMode) -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_start(context, mode.rawValue, out, cap) }
    }

    static func sessionStop() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_stop(context, out, cap) }
    }

    static func sessionToggleLoop() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_toggle_loop(context, out, cap) }
    }

    static func sessionToggleLatched() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_toggle_latched(context, out, cap) }
    }

    static func sessionCommand(_ command: Command) -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_command(context, command.rawValue, out, cap) }
    }

    static func sessionFinish(send: Bool, review: Bool) -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in
            vo_session_finish(context, send ? 1 : 0, review ? 1 : 0, out, cap)
        }
    }

    static func sessionTranscriptReady(review: Bool) -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in
            vo_session_transcript_ready(context, review ? 1 : 0, out, cap)
        }
    }

    static func sessionNothingWasSaid() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_nothing_was_said(context, out, cap) }
    }

    static func sessionTurnHandedBack() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_turn_handed_back(context, out, cap) }
    }

    static func sessionIdleTimeout() -> [Action] {
        guard let context else { return [] }
        return actions { out, cap in vo_session_idle_timeout(context, out, cap) }
    }
}

import Foundation
import Combine

/// Records a 1:1 call as two separate tracks — your mic and the Mac's output —
/// then transcribes each and interleaves them by timestamp.
///
/// Keeping the sides on separate tracks is what makes speaker labels exact: no
/// diarization model is involved, because who-said-what is known from which
/// device the audio came off.
@MainActor
final class CallRecorder: ObservableObject {
    static let shared = CallRecorder()

    enum Phase: Equatable {
        case idle
        case recording
        case transcribing(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var systemLevel: Float = 0
    /// Set when a track has been silent long enough that something is probably
    /// wrong — a dead mic reads exactly like a quiet one otherwise.
    @Published private(set) var warning: String?

    private var lastMicSound = Date()
    private var lastSystemSound = Date()
    private static let silenceGrace: TimeInterval = 12

    var isRecording: Bool { phase == .recording }
    var isBusy: Bool {
        if case .transcribing = phase { return true }
        return phase == .recording
    }

    private let mic = AudioRecorder()
    private let system = SystemAudioRecorder()
    private var micWriter: StreamingWAVWriter?
    private var systemWriter: StreamingWAVWriter?
    private var startedAt: Date?
    private var timer: Timer?
    private var folder: URL?

    // MARK: - Start

    func start() async {
        guard phase == .idle || isFailed else { return }

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let dir = CallStore.recordingsRoot
            .appendingPathComponent(stamp.string(from: Date()), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            folder = dir

            let micW = try StreamingWAVWriter(url: dir.appendingPathComponent("mic.wav"))
            let sysW = try StreamingWAVWriter(url: dir.appendingPathComponent("system.wav"))
            micWriter = micW
            systemWriter = sysW

            mic.onSamples = { [weak micW] in micW?.append($0) }
            mic.onLevel = { [weak self] level in
                guard let self else { return }
                self.micLevel = level
                if level > 0.005 { self.lastMicSound = Date() }
            }
            mic.onError = { [weak self] message in self?.warning = message }
            system.onSamples = { [weak sysW] in sysW?.append($0) }
            system.onLevel = { [weak self] level in
                guard let self else { return }
                self.systemLevel = level
                if level > 0.005 { self.lastSystemSound = Date() }
            }

            // System audio first: it's the one that can fail on permissions, and
            // failing before the mic is live keeps the state clean.
            try await system.start()
            try mic.start()

            startedAt = Date()
            elapsed = 0
            warning = nil
            lastMicSound = Date()
            lastSystemSound = Date()
            phase = .recording
            startTimer()
        } catch {
            await teardown()
            phase = .failed(error.localizedDescription)
        }
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let recorder = self else { return }
            Task { @MainActor in
                guard let startedAt = recorder.startedAt else { return }
                recorder.elapsed = Date().timeIntervalSince(startedAt)
                recorder.checkForSilence()
            }
        }
    }

    private func checkForSilence() {
        guard phase == .recording, elapsed > Self.silenceGrace else { return }
        let now = Date()
        let micDead = now.timeIntervalSince(lastMicSound) > Self.silenceGrace
        let systemDead = now.timeIntervalSince(lastSystemSound) > Self.silenceGrace

        switch (micDead, systemDead) {
        case (true, true):
            warning = "Neither track has picked up sound. Check the mic and that call audio plays through the Mac."
        case (true, false):
            warning = "Your mic has been silent — if you changed audio device when the call started, stop and start again."
        case (false, true):
            warning = "The other side is silent. Their audio isn't reaching the Mac's output — check the call app's output device."
        case (false, false):
            warning = nil
        }
    }

    // MARK: - Stop and transcribe

    func stop() async {
        guard phase == .recording else { return }
        let duration = elapsed
        let micURL = micWriter?.finish()
        let systemURL = systemWriter?.finish()
        let dir = folder
        await teardown()

        guard let micURL, let systemURL else {
            phase = .failed("Recording produced no audio.")
            return
        }

        phase = .transcribing("Transcribing your side…")
        let keepAudio = Prefs.shared.keepCallAudio

        do {
            let yours = try await transcribe(micURL)
            phase = .transcribing("Transcribing the other side…")
            let theirs = try await transcribe(systemURL)

            let lines = CallTranscript.merge(mic: yours, system: theirs)
            guard !lines.isEmpty else {
                phase = .failed("No speech detected on either track.")
                if !keepAudio, let dir { try? FileManager.default.removeItem(at: dir) }
                return
            }

            let date = startedAt ?? Date()
            CallStore.shared.add(CallEntry(
                title: CallStore.defaultTitle(for: date),
                date: date,
                duration: duration,
                lines: lines,
                audioFolder: keepAudio ? dir?.path : nil
            ))
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }

        // The transcript is the artefact worth keeping; the audio is scratch.
        if !keepAudio, let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// Cancels an in-flight recording and throws the audio away.
    func cancel() async {
        guard phase == .recording else { return }
        micWriter?.finish()
        systemWriter?.finish()
        let dir = folder
        await teardown()
        if let dir { try? FileManager.default.removeItem(at: dir) }
        phase = .idle
    }

    private func transcribe(_ url: URL) async throws -> [TranscriptSegment] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try WhisperTranscriber().transcribeSegments(wavURL: url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func teardown() async {
        timer?.invalidate()
        timer = nil
        _ = mic.stop()
        mic.onSamples = nil
        mic.onLevel = nil
        await system.stop()
        system.onSamples = nil
        system.onLevel = nil
        micWriter = nil
        systemWriter = nil
        micLevel = 0
        systemLevel = 0
    }
}

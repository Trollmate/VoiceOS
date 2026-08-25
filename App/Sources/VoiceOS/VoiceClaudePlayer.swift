import Foundation
import AVFoundation
import Combine
import Accelerate

/// One sentence of a rendered file and where it sits in time.
struct SpokenChunk: Identifiable {
    let id: Int
    let text: String
    let start: TimeInterval
    let duration: TimeInterval
    var end: TimeInterval { start + duration }
}

/// Plays audio VoiceClaude rendered, with pause, resume and seeking.
///
/// The daemon cannot offer this: it plays through `afplay`, a process that can
/// only be killed. Rendering to a file first and playing it here is what buys
/// the transport controls.
final class VoiceClaudePlayer: NSObject, ObservableObject {
    static let shared = VoiceClaudePlayer()

    enum State: Equatable {
        case idle
        case rendering
        case playing
        case paused
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var chunks: [SpokenChunk] = []
    /// Normalised peaks for the scrubber, one per horizontal step.
    @Published private(set) var waveform: [Float] = []
    /// Which language the engine settled on — shown so an auto choice is visible.
    @Published private(set) var spokenLanguage: String?

    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var fileURL: URL?

    var isPlaying: Bool { state == .playing }
    var hasAudio: Bool { player != nil }

    /// The sentence being spoken right now, if any.
    var currentChunk: SpokenChunk? {
        chunks.first { position >= $0.start && position < $0.end }
    }

    /// Roughly where inside the current sentence we are, 0...1. Kokoro gives no
    /// word timings, so this interpolates by position — good enough to follow,
    /// not good enough to trust to the syllable.
    var progressInCurrentChunk: Double {
        guard let chunk = currentChunk, chunk.duration > 0 else { return 0 }
        return min(1, max(0, (position - chunk.start) / chunk.duration))
    }

    // MARK: - Loading

    /// Renders text and starts playing it. Runs off the main thread.
    /// `language` is "en", "de", or nil to let the engine decide from the text.
    func speak(_ text: String, voice: String? = nil, speed: Double? = nil,
               language: String? = nil, clean: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stop()
        state = .rendering

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            var message: [String: Any] = ["command": "synth", "text": trimmed]
            if let voice { message["voice"] = voice }
            if let speed { message["speed"] = speed }
            if let language { message["lang"] = language }
            message["clean"] = clean

            guard let data = VoiceClaude.request(message, timeoutSeconds: 600),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                DispatchQueue.main.async {
                    self.state = .failed("No speech engine running. Start it in the Status pane.")
                }
                return
            }

            if let failure = object["error"] as? String {
                DispatchQueue.main.async { self.state = .failed(failure) }
                return
            }

            guard let path = object["path"] as? String else {
                DispatchQueue.main.async { self.state = .failed("The engine returned no audio.") }
                return
            }

            let url = URL(fileURLWithPath: path)
            let chunks = Self.parseChunks(object["chunks"])
            let peaks = Self.peaks(of: url)
            let detected = object["language"] as? String

            DispatchQueue.main.async {
                self.spokenLanguage = detected
                self.load(url: url, chunks: chunks, peaks: peaks)
                self.play()
            }
        }
    }

    private func load(url: URL, chunks: [SpokenChunk], peaks: [Float]) {
        guard let player = try? AVAudioPlayer(contentsOf: url) else {
            state = .failed("Could not open the rendered audio.")
            return
        }
        player.delegate = self
        player.prepareToPlay()

        self.player = player
        self.fileURL = url
        self.chunks = chunks
        self.waveform = peaks
        self.duration = player.duration
        self.position = 0
    }

    // MARK: - Transport

    func play() {
        guard let player else { return }
        let settings = VoiceClaudeSettingsStore.shared
        if settings.duckEnabled {
            AudioDucking.duck(level: settings.duckLevel, pause: settings.duckPause)
        }
        player.play()
        state = .playing
        startTicking()
    }

    func pause() {
        guard let player, player.isPlaying else { return }
        player.pause()
        state = .paused
        stopTicking()
        AudioDucking.restore()
    }

    func togglePlayPause() {
        switch state {
        case .playing: pause()
        case .paused: play()
        default: break
        }
    }

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(0, seconds), player.duration)
        player.currentTime = clamped
        position = clamped
    }

    /// Jumps to the start of a sentence — the same "start from here" move the
    /// history pane offers, but inside audio that is already rendered.
    func seek(toChunk chunk: SpokenChunk) { seek(to: chunk.start) }

    func skip(by seconds: TimeInterval) { seek(to: position + seconds) }

    func stop() {
        player?.stop()
        player = nil
        stopTicking()
        AudioDucking.restore()
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        chunks = []
        waveform = []
        spokenLanguage = nil
        duration = 0
        position = 0
        state = .idle
    }

    // MARK: - Ticking

    private func startTicking() {
        stopTicking()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let player = self.player else { return }
            self.position = player.currentTime
        }
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: - Parsing

    private static func parseChunks(_ raw: Any?) -> [SpokenChunk] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            guard let text = item["text"] as? String,
                  let start = item["start"] as? Double,
                  let duration = item["duration"] as? Double
            else { return nil }
            return SpokenChunk(id: index, text: text, start: start, duration: duration)
        }
    }

    /// Downsamples the file to a few hundred peaks for the scrubber.
    private static func peaks(of url: URL, buckets: Int = 320) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              (try? file.read(into: buffer)) != nil,
              let samples = buffer.floatChannelData?[0]
        else { return [] }

        let count = Int(buffer.frameLength)
        let perBucket = max(1, count / buckets)
        var out: [Float] = []
        out.reserveCapacity(buckets)

        var index = 0
        while index < count {
            let size = min(perBucket, count - index)
            var peak: Float = 0
            vDSP_maxmgv(samples + index, 1, &peak, vDSP_Length(size))
            out.append(peak)
            index += size
        }

        let loudest = out.max() ?? 1
        guard loudest > 0 else { return out }
        return out.map { $0 / loudest }
    }
}

extension VoiceClaudePlayer: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.position = self.duration
            self.state = .paused
            self.stopTicking()
            AudioDucking.restore()
        }
    }
}

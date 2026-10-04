import AVFoundation

/// Records microphone input, resamples to 16 kHz mono Float32 (whisper's input
/// format), and reports live RMS levels for the waveform UI.
final class AudioRecorder {
    var onLevel: ((Float) -> Void)?

    /// When set, converted samples are handed off instead of accumulated. Call
    /// recording uses this so an hour of audio streams to disk rather than
    /// sitting in memory; dictation leaves it nil and reads `stop()`.
    var onSamples: (([Float]) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var configObserver: NSObjectProtocol?
    private var samples: [Float] = []
    private let queue = DispatchQueue(label: "voiceos.audio")

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!

    private(set) var isRecording = false

    /// True once the engine is running with its tap installed. Kept separate
    /// from `isRecording`: the engine can be warm and capturing nothing.
    private(set) var isWarm = false
    private var coolDown: DispatchWorkItem?

    /// How long the engine stays running after a dictation. Zero means the
    /// microphone is released the moment recording stops, which is the default:
    /// holding it open shows the microphone as in use even when nothing is
    /// being captured, and that is worse than a tenth of a second of delay.
    private var warmSeconds: TimeInterval {
        UserDefaults.standard.object(forKey: "micWarmSeconds") as? Double ?? 0
    }

    /// Builds the audio graph without opening the microphone.
    ///
    /// Two costs stand between a key press and recording: constructing the
    /// engine graph, and waking the input device. Only the second one requires
    /// holding the microphone, so only the first is paid ahead of time here.
    /// Preallocating the audio graph is deliberately not done any more.
    ///
    /// `AVAudioEngine.prepare()` on an engine with nothing attached to it
    /// reaches for the default input device and initialises the whole graph. On
    /// this machine that fails, and it fails in the worst available way: it
    /// raises an Objective-C exception, which Swift cannot catch. On the main
    /// thread it stalled the rest of the launch; moved to a background thread it
    /// terminated the process outright.
    ///
    /// The only thing it ever bought was a slightly faster first dictation of
    /// the session, because `start()` builds the tap itself anyway. That is not
    /// worth an uncatchable crash, so the warm-up is now a deliberate no-op and
    /// the first dictation builds the graph like every other one.
    ///
    /// If you want it back, do not call `prepare()` on an empty engine — attach
    /// the input node and install the tap first, the way `beginTap()` does.
    func warmUp() {}

    func start() throws {
        guard !isRecording else { return }

        coolDown?.cancel()
        coolDown = nil

        queue.sync { samples.removeAll(keepingCapacity: true) }
        if !isWarm { try beginTap() }

        // Joining a call reconfigures the input device — a Bluetooth headset
        // flips from A2DP to HFP, sample rates change. The tap keeps firing but
        // against a format the converter no longer matches, which silently
        // yields zero samples. Rebuild the whole chain when that happens.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.rebuildAfterConfigurationChange()
        }

        isRecording = true
    }

    private func beginTap() throws {
        // Route to the user-selected microphone, if any (empty = system default).
        let micUID = Prefs.shared.selectedMicUID
        if !micUID.isEmpty, let deviceID = AudioDevices.deviceID(forUID: micUID) {
            try? engine.inputNode.auAudioUnit.setDeviceID(deviceID)
        }

        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0 else {
            throw NSError(domain: "VoiceOS", code: 1, userInfo: [NSLocalizedDescriptionKey: "No audio input device"])
        }
        converter = AVAudioConverter(from: inFormat, to: targetFormat)
        converterInputFormat = inFormat

        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            self?.queue.async { self?.process(buffer) }
        }

        engine.prepare()
        try engine.start()
        isWarm = true
    }

    private func rebuildAfterConfigurationChange() {
        guard isWarm else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try beginTap()
        } catch {
            onError?("Lost the microphone when the audio device changed: \(error.localizedDescription)")
        }
    }

    /// Stops recording and returns the captured samples (16 kHz mono).
    ///
    /// The engine keeps running for a while afterwards so the next dictation
    /// starts immediately. It is not capturing anything in that window —
    /// `isRecording` is false, so buffers are discarded as they arrive.
    func stop() -> [Float] {
        guard isRecording else { return [] }
        isRecording = false
        let captured = queue.sync { samples }
        scheduleCoolDown()
        return captured
    }

    /// Shuts the engine down completely. Called when it has been idle a while,
    /// so the microphone is not held open indefinitely.
    func shutDown() {
        coolDown?.cancel()
        coolDown = nil
        guard isWarm else { return }

        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isWarm = false
        isRecording = false
    }

    private func scheduleCoolDown() {
        coolDown?.cancel()

        // Nothing to wait for: release the microphone immediately.
        guard warmSeconds > 0 else {
            shutDown()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isRecording else { return }
            self.shutDown()
        }
        coolDown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + warmSeconds, execute: work)
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        // Warm but not armed: the engine is running only so the next press is
        // instant, so whatever arrives now is thrown away immediately.
        guard isRecording else { return }

        // Belt and braces: if a format change slipped past the notification, the
        // buffer itself tells us, so rebuild rather than convert into silence.
        if converterInputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converterInputFormat = buffer.format
        }
        guard let converter else { return }

        // Live level for the waveform.
        if let data = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = n > 0 ? sqrtf(sum / Float(n)) : 0
            DispatchQueue.main.async { [weak self] in self?.onLevel?(rms) }
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let out = outBuffer.floatChannelData?[0] else { return }
        let chunk = UnsafeBufferPointer(start: out, count: Int(outBuffer.frameLength))
        if let onSamples {
            onSamples(Array(chunk))
        } else {
            samples.append(contentsOf: chunk)
        }
    }
}

enum WAVWriter {
    /// Writes 16 kHz mono 16-bit PCM WAV.
    static func write(samples: [Float], to url: URL) throws {
        let sampleRate: UInt32 = 16000
        let bitsPerSample: UInt16 = 16
        let channels: UInt16 = 1
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)

        var data = Data(capacity: 44 + samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE(&data, UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE(&data, UInt32(16))
        appendLE(&data, UInt16(1)) // PCM
        appendLE(&data, channels)
        appendLE(&data, sampleRate)
        appendLE(&data, byteRate)
        appendLE(&data, blockAlign)
        appendLE(&data, bitsPerSample)
        data.append(contentsOf: Array("data".utf8))
        appendLE(&data, dataSize)

        for s in samples {
            let clamped = max(-1, min(1, s))
            appendLE(&data, UInt16(bitPattern: Int16(clamped * 32767)))
        }
        try data.write(to: url)
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
}

import AVFoundation
import CoreGraphics
import ScreenCaptureKit

/// Captures what the Mac is playing — i.e. the far end of a call — via
/// ScreenCaptureKit, resampled to the same 16 kHz mono Float32 the mic path uses.
///
/// This grabs *all* system output, so anything else making noise during a call
/// lands in this track too. `excludesCurrentProcessAudio` at least keeps VoiceOS
/// itself out of it.
final class SystemAudioRecorder: NSObject, SCStreamOutput {
    /// Converted 16 kHz mono samples, delivered on `queue`.
    var onSamples: (([Float]) -> Void)?
    var onLevel: ((Float) -> Void)?

    private var stream: SCStream?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let queue = DispatchQueue(label: "voiceos.systemaudio")

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!

    private(set) var isRecording = false

    enum CaptureError: LocalizedError {
        case noDisplay
        case permissionDenied

        var errorDescription: String? {
            switch self {
            case .noDisplay:
                return "No display available to attach the audio capture to."
            case .permissionDenied:
                return "Screen Recording permission is required to capture the other side of the call. "
                     + "Grant it in System Settings → Privacy & Security → Screen Recording, then relaunch VoiceOS."
            }
        }
    }

    /// True once the user has granted Screen Recording. Triggers the system
    /// prompt the first time it's called.
    @discardableResult
    static func requestPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }

    func start() async throws {
        guard !isRecording else { return }
        guard Self.requestPermission() else { throw CaptureError.permissionDenied }

        // SCStream needs a content filter even for an audio-only capture. Any
        // display works — no video output is registered, so no frames are ever
        // produced or copied.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.width = 2   // minimum-cost video config; unused, but SCStream wants sane values
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let s = SCStream(filter: filter, configuration: config, delegate: nil)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await s.startCapture()

        stream = s
        isRecording = true
    }

    func stop() async {
        guard isRecording, let s = stream else { return }
        isRecording = false
        try? await s.stopCapture()
        stream = nil
        converter = nil
        converterInputFormat = nil
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard let formatDesc = sampleBuffer.formatDescription,
              var asbd = formatDesc.audioStreamBasicDescription.map({ $0 }),
              let inFormat = AVAudioFormat(streamDescription: &asbd) else { return }

        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let pcm = AVAudioPCMBuffer(pcmFormat: inFormat, bufferListNoCopy: list.unsafePointer) else { return }
            process(pcm, inFormat: inFormat)
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer, inFormat: AVAudioFormat) {
        // Rebuild the converter if the system output format changed mid-call
        // (happens when the default output device switches).
        if converter == nil || converterInputFormat != inFormat {
            converter = AVAudioConverter(from: inFormat, to: targetFormat)
            converterInputFormat = inFormat
        }
        guard let converter else { return }

        let ratio = targetFormat.sampleRate / inFormat.sampleRate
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

        let n = Int(outBuffer.frameLength)
        guard n > 0 else { return }
        let samples = Array(UnsafeBufferPointer(start: out, count: n))

        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = sqrtf(sum / Float(n))
        DispatchQueue.main.async { [weak self] in self?.onLevel?(rms) }

        onSamples?(samples)
    }
}

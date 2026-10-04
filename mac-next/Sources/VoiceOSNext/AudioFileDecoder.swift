import AVFoundation

/// Decodes any macOS-supported audio or video file (mp3, m4a, wav, aac, aiff,
/// caf, flac, mp4, mov) to 16 kHz mono Float32 samples — the format whisper
/// wants. AVAssetReader does the format decode and sample-rate conversion, so
/// no ffmpeg is needed.
enum AudioFileDecoder {
    enum DecodeError: LocalizedError {
        case noAudioTrack
        case readFailed(String)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "That file has no audio track."
            case .readFailed(let msg): return "Could not read audio: \(msg)"
            }
        }
    }

    static func decodeToSamples(url: URL) throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            throw DecodeError.noAudioTrack
        }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()

        var samples: [Float] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                CMSampleBufferInvalidate(sampleBuffer)
                continue
            }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            samples.append(contentsOf: chunk)
            CMSampleBufferInvalidate(sampleBuffer)
        }

        if reader.status == .failed {
            throw DecodeError.readFailed(reader.error?.localizedDescription ?? "unknown")
        }
        return samples
    }
}

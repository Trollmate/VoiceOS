import Foundation

/// Appends 16 kHz mono samples straight to disk as they arrive.
///
/// `WAVWriter` builds the whole file in memory, which is fine for a few seconds
/// of dictation but not for a call — an hour of 16 kHz Float32 is ~230 MB per
/// track. This writes a placeholder RIFF header up front, streams Int16 frames
/// as they come in, then patches the two size fields on close.
final class StreamingWAVWriter {
    let url: URL

    private let handle: FileHandle
    private let lock = NSLock()
    private var frameCount = 0
    private var closed = false

    private static let sampleRate: UInt32 = 16000
    private static let channels: UInt16 = 1
    private static let bitsPerSample: UInt16 = 16
    private static let headerSize = 44

    init(url: URL) throws {
        self.url = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
        handle.write(Self.header(dataSize: 0))
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1, min(1, s))
            appendLE(&data, UInt16(bitPattern: Int16(clamped * 32767)))
        }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        handle.write(data)
        frameCount += samples.count
    }

    /// Patches the RIFF/data sizes and closes the file. Safe to call twice.
    @discardableResult
    func finish() -> URL {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return url }
        closed = true

        let dataSize = UInt32(frameCount * 2)
        var riff = Data(); appendLE(&riff, UInt32(36) + dataSize)
        var chunk = Data(); appendLE(&chunk, dataSize)

        try? handle.seek(toOffset: 4)
        handle.write(riff)
        try? handle.seek(toOffset: 40)
        handle.write(chunk)
        try? handle.close()
        return url
    }

    /// Seconds of audio written so far.
    var duration: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return TimeInterval(frameCount) / TimeInterval(Self.sampleRate)
    }

    // MARK: - Header

    private static func header(dataSize: UInt32) -> Data {
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)

        var data = Data(capacity: headerSize)
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE(&data, UInt32(36) + dataSize)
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
        return data
    }
}

private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}

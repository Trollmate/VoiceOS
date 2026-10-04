import Foundation

/// Runs the bundled whisper-cli on a WAV file and returns the transcript.
final class WhisperTranscriber {
    enum TranscriberError: LocalizedError {
        case missingResources
        case whisperFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingResources: return "whisper-cli or model not found"
            case .whisperFailed(let msg): return "whisper failed: \(msg)"
            }
        }
    }

    private let cliURL: URL
    private let modelURL: URL

    init() throws {
        guard let cli = Self.locate("whisper-cli"), let model = Self.locate("ggml-base.bin") else {
            throw TranscriberError.missingResources
        }
        cliURL = cli
        modelURL = model
    }

    /// Search order: app bundle Resources, then dev-checkout paths relative to
    /// the executable so `swift run` works during development.
    private static func locate(_ name: String) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(name))
        }
        let exeDir = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(exeDir.appendingPathComponent(name))

        // Development fallbacks. The checkout is found by walking up from the
        // executable rather than being written down, so this build runs from
        // anywhere and on anyone's machine.
        var root = exeDir
        for _ in 0..<6 {
            candidates.append(root.appendingPathComponent("whisper.cpp/build/bin/\(name)"))
            candidates.append(root.appendingPathComponent("models/\(name)"))
            root = root.deletingLastPathComponent()
        }

        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    func transcribe(wavURL: URL) throws -> String {
        try run(wavURL: wavURL, timestamps: false)
    }

    /// Same run, but keeps whisper's `[hh:mm:ss.mmm --> …]` markers and parses
    /// them into segments. Call recording needs these to interleave two tracks.
    func transcribeSegments(wavURL: URL) throws -> [TranscriptSegment] {
        let raw = try run(wavURL: wavURL, timestamps: true)
        return TranscriptSegment.parse(raw)
    }

    private func run(wavURL: URL, timestamps: Bool) throws -> String {
        let process = Process()
        process.executableURL = cliURL
        let threads = max(4, ProcessInfo.processInfo.activeProcessorCount - 2)
        var arguments = [
            "-m", modelURL.path,
            "-f", wavURL.path,
            "-l", Settings.language,
            "-t", "\(threads)",
            "--no-prints",
        ]
        if !timestamps { arguments.append("--no-timestamps") }
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8) ?? "unknown"
            throw TranscriberError.whisperFailed(String(msg.suffix(300)))
        }

        let raw = String(data: outData, encoding: .utf8) ?? ""
        // clean() strips bracketed text, which would eat the timestamp markers —
        // the segment parser cleans each line's text itself instead.
        return timestamps ? raw : Self.clean(raw)
    }

    /// Strips whisper artifacts: leading/trailing whitespace, bracketed
    /// non-speech annotations like [BLANK_AUDIO] or (wind blowing).
    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return text
    }
}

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
        let projectRoot = URL(fileURLWithPath: "/Users/habibiblocksberg/Documents/Claude/VoiceOS")
        candidates.append(exeDir.appendingPathComponent(name))
        candidates.append(projectRoot.appendingPathComponent("whisper.cpp/build/bin/\(name)"))
        candidates.append(projectRoot.appendingPathComponent("models/\(name)"))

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

    /// The only two languages this app dictates in. Whisper's auto-detect ranges
    /// over ninety-nine, so a German sentence comes back as Dutch or Danish and
    /// an English one as Welsh — and whisper then transcribes it in that wrong
    /// language, which is what makes the output garbage rather than merely
    /// mislabelled.
    private static let dictationLanguages: Set<String> = ["en", "de"]

    /// Languages close enough to German that a misdetection is far more likely
    /// to have been German than English. Everything else falls back to English.
    private static let germanNeighbours: Set<String> = [
        "nl", "af", "da", "sv", "no", "nn", "nb", "is", "fo", "lb", "fy", "yi",
    ]

    private static func fallbackLanguage(for detected: String) -> String {
        germanNeighbours.contains(detected) ? "de" : "en"
    }

    private func run(wavURL: URL, timestamps: Bool) throws -> String {
        let requested = Settings.language
        guard requested == "auto" else {
            return try invoke(wavURL: wavURL, timestamps: timestamps, language: requested).text
        }

        // Auto-detect runs first and costs nothing extra: whisper reports what it
        // settled on, and in the ordinary case that is English or German and the
        // transcript stands. Only a detection outside those two pays for a second
        // pass with the nearer of the two forced.
        let attempt = try invoke(wavURL: wavURL, timestamps: timestamps,
                                 language: "auto", reportDetection: true)
        guard let detected = attempt.detected,
              !Self.dictationLanguages.contains(detected) else { return attempt.text }

        return try invoke(wavURL: wavURL, timestamps: timestamps,
                          language: Self.fallbackLanguage(for: detected)).text
    }

    /// One whisper-cli run. `reportDetection` drops `--no-prints` so the
    /// "auto-detected language" line reaches stderr, where it can be read back.
    private func invoke(wavURL: URL, timestamps: Bool, language: String,
                        reportDetection: Bool = false) throws -> (text: String, detected: String?) {
        let process = Process()
        process.executableURL = cliURL
        let threads = max(4, ProcessInfo.processInfo.activeProcessorCount - 2)
        var arguments = [
            "-m", modelURL.path,
            "-f", wavURL.path,
            "-l", language,
            "-t", "\(threads)",
        ]
        if !reportDetection { arguments.append("--no-prints") }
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

        let log = String(data: errData, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw TranscriberError.whisperFailed(String(log.suffix(300)))
        }

        let raw = String(data: outData, encoding: .utf8) ?? ""
        // clean() strips bracketed text, which would eat the timestamp markers —
        // the segment parser cleans each line's text itself instead.
        let text = timestamps ? raw : Self.clean(raw)
        return (text, reportDetection ? Self.detectedLanguage(in: log) : nil)
    }

    /// Reads whisper's own line: "auto-detected language: de (p = 0.90)".
    static func detectedLanguage(in log: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: #"auto-detected language:\s*([a-z]{2,3})"#,
                                                options: [.caseInsensitive]),
              let match = re.firstMatch(in: log, range: NSRange(log.startIndex..., in: log)),
              let range = Range(match.range(at: 1), in: log) else { return nil }
        return String(log[range]).lowercased()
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

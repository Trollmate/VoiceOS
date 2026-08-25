import Foundation

/// One timed chunk of whisper output.
struct TranscriptSegment: Codable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    /// Parses whisper-cli's timestamped stdout:
    /// `[00:00:03.400 --> 00:00:07.120]   Hey, can you hear me?`
    static func parse(_ raw: String) -> [TranscriptSegment] {
        let pattern = #"\[(\d+):(\d{2}):(\d{2})\.(\d{3})\s*-->\s*(\d+):(\d{2}):(\d{2})\.(\d{3})\]\s*(.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var out: [TranscriptSegment] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(line)
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            guard let m = regex.firstMatch(in: s, range: range) else { continue }

            func value(_ i: Int) -> Double {
                guard let r = Range(m.range(at: i), in: s) else { return 0 }
                return Double(s[r]) ?? 0
            }
            guard let textRange = Range(m.range(at: 9), in: s) else { continue }

            // Bracketed non-speech markers ([BLANK_AUDIO], (music)) carry no words.
            let text = WhisperTranscriber.clean(String(s[textRange]))
            guard !text.isEmpty else { continue }

            let start = value(1) * 3600 + value(2) * 60 + value(3) + value(4) / 1000
            let end = value(5) * 3600 + value(6) * 60 + value(7) + value(8) / 1000
            out.append(TranscriptSegment(start: start, end: end, text: text))
        }
        return out
    }
}

enum Speaker: String, Codable {
    case you = "You"
    case them = "Them"
}

struct SpokenLine: Codable, Equatable, Identifiable {
    var id: String { "\(speaker.rawValue)-\(start)" }
    let speaker: Speaker
    let start: TimeInterval
    let text: String
}

enum CallTranscript {
    /// Interleaves the two tracks by time. Speaker labels are exact, not
    /// guessed: the mic track is only ever Habibi, the system track is only ever
    /// the far end. Runs of the same speaker collapse into one line.
    static func merge(mic: [TranscriptSegment], system: [TranscriptSegment]) -> [SpokenLine] {
        let tagged = mic.map { (Speaker.you, $0) } + system.map { (Speaker.them, $0) }
        let ordered = tagged.sorted { $0.1.start < $1.1.start }

        var lines: [SpokenLine] = []
        for (speaker, segment) in ordered {
            if let last = lines.last, last.speaker == speaker {
                lines[lines.count - 1] = SpokenLine(
                    speaker: speaker, start: last.start, text: last.text + " " + segment.text
                )
            } else {
                lines.append(SpokenLine(speaker: speaker, start: segment.start, text: segment.text))
            }
        }
        return lines
    }

    /// Plain-text rendering used for copy, export, and the stored transcript.
    static func render(_ lines: [SpokenLine]) -> String {
        lines.map { "[\(timestamp($0.start))] \($0.speaker.rawValue): \($0.text)" }
            .joined(separator: "\n\n")
    }

    static func timestamp(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

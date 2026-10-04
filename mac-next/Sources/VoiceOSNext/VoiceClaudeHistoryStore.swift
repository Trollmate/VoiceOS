import Foundation
import Combine

/// One line VoiceClaude spoke aloud.
struct VoiceClaudeLine: Identifiable, Equatable {
    let id: Int          // line number in the file, which is stable and unique
    let text: String
    let date: Date
}

/// Reads VoiceClaude's spoken history.
///
/// The file is a JSONL append log written by the Python side — one object per
/// line, `{"at": epoch, "text": "..."}`. VoiceOS only reads it, except when the
/// user deletes a line, which rewrites the file. Keeping the format as-is means
/// the shell tools (`voice history`, `replay.py`) keep working unchanged.
final class VoiceClaudeHistoryStore: ObservableObject {
    static let shared = VoiceClaudeHistoryStore()

    @Published private(set) var lines: [VoiceClaudeLine] = []

    private var path: String { VoiceClaude.historyPath }

    private init() {}

    /// Newest first, since that is the order anyone wants to read it in.
    func reload() {
        let parsed = Self.parse(path: path).reversed()
        DispatchQueue.main.async { self.lines = Array(parsed) }
    }

    /// Cheap count for the status pane — avoids publishing the whole log.
    func countLines() -> Int {
        guard let data = FileManager.default.contents(atPath: path) else { return 0 }
        return data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
    }

    func delete(_ line: VoiceClaudeLine) {
        var remaining = Self.rawLines(path: path)
        guard line.id < remaining.count else { return }
        remaining.remove(at: line.id)
        write(remaining)
    }

    func clear() { write([]) }

    /// Speaks a stored line again, through the daemon.
    func replay(_ line: VoiceClaudeLine) {
        DispatchQueue.global(qos: .userInitiated).async {
            VoiceClaude.speak(line.text)
        }
    }

    // MARK: - File

    private func write(_ rawLines: [String]) {
        let body = rawLines.isEmpty ? "" : rawLines.joined(separator: "\n") + "\n"
        try? body.write(toFile: path, atomically: true, encoding: .utf8)
        reload()
    }

    private static func rawLines(path: String) -> [String] {
        guard let body = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return body.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private static func parse(path: String) -> [VoiceClaudeLine] {
        rawLines(path: path).enumerated().compactMap { index, raw in
            guard let data = raw.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = object["text"] as? String, !text.isEmpty
            else { return nil }

            let at = (object["at"] as? Double) ?? 0
            return VoiceClaudeLine(id: index, text: text, date: Date(timeIntervalSince1970: at))
        }
    }
}

import Foundation
import Combine

struct CallEntry: Codable, Identifiable {
    let id: UUID
    var title: String
    let date: Date
    let duration: TimeInterval
    let lines: [SpokenLine]
    /// Where the two WAV tracks were kept, when "Keep call audio" was on.
    /// Optional so entries written before this existed still decode.
    var audioFolder: String?

    init(title: String, date: Date = Date(), duration: TimeInterval, lines: [SpokenLine],
         audioFolder: String? = nil) {
        self.id = UUID()
        self.title = title
        self.date = date
        self.duration = duration
        self.lines = lines
        self.audioFolder = audioFolder
    }

    var text: String { CallTranscript.render(lines) }
    var wordCount: Int { lines.reduce(0) { $0 + $1.text.split(separator: " ").count } }

    /// The folder, but only if it's actually still there.
    var audioURL: URL? {
        guard let audioFolder else { return nil }
        let url = URL(fileURLWithPath: audioFolder)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// Persists call transcripts next to the dictation history. Text only — the
/// recorded audio is scratch and is deleted once transcription finishes, unless
/// `Prefs.shared.keepCallAudio` is on.
final class CallStore: ObservableObject {
    static let shared = CallStore()

    @Published private(set) var calls: [CallEntry] = []

    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("calls.json")
        load()
    }

    func add(_ call: CallEntry) {
        DispatchQueue.main.async {
            self.calls.insert(call, at: 0)
            self.save()
        }
    }

    func rename(_ call: CallEntry, to title: String) {
        guard let i = calls.firstIndex(where: { $0.id == call.id }) else { return }
        calls[i].title = title.isEmpty ? Self.defaultTitle(for: calls[i].date) : title
        save()
    }

    func delete(_ call: CallEntry) {
        calls.removeAll { $0.id == call.id }
        save()
    }

    static func defaultTitle(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE d MMM, HH:mm"
        return "Call — " + f.string(from: date)
    }

    /// `~/Library/Application Support/VoiceOS/Recordings/` — a findable home, not
    /// the temp directory macOS purges behind your back.
    static var recordingsRoot: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceOS/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([CallEntry].self, from: data) else { return }
        calls = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let data = try? encoder.encode(calls) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

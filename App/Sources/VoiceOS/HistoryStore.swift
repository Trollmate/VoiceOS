import Foundation
import Combine

struct DictationEntry: Codable, Identifiable {
    let id: UUID
    let text: String
    let date: Date
    let appName: String
    let wordCount: Int
    let duration: TimeInterval

    init(text: String, date: Date = Date(), appName: String, duration: TimeInterval) {
        self.id = UUID()
        self.text = text
        self.date = date
        self.appName = appName
        self.wordCount = text.split { $0 == " " || $0 == "\n" }.count
        self.duration = duration
    }
}

/// Persists dictation history to Application Support as JSON. Shared singleton
/// so the dictation cycle can append and the dashboard can observe.
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var entries: [DictationEntry] = []

    private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("history.json")
        load()
    }

    func add(text: String, appName: String, duration: TimeInterval) {
        let entry = DictationEntry(text: text, appName: appName, duration: duration)
        DispatchQueue.main.async {
            self.entries.insert(entry, at: 0)
            self.save()
        }
    }

    func delete(_ entry: DictationEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    // MARK: - Stats

    var totalDictations: Int { entries.count }
    var totalWords: Int { entries.reduce(0) { $0 + $1.wordCount } }

    /// Rough time saved: words dictated vs. typing at 40 wpm, minus speaking time.
    var timeSavedSeconds: TimeInterval {
        let typingSeconds = Double(totalWords) / 40.0 * 60.0
        let spokenSeconds = entries.reduce(0) { $0 + $1.duration }
        return max(0, typingSeconds - spokenSeconds)
    }

    var appUsage: [(app: String, count: Int)] {
        Dictionary(grouping: entries, by: { $0.appName })
            .map { (app: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([DictationEntry].self, from: data) else { return }
        entries = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

import Foundation
import Combine

/// A pattern whose matches are dropped before speaking.
struct SkipRule: Identifiable, Hashable {
    var id = UUID()
    var label: String
    var pattern: String
    var enabled: Bool
}

/// A word the model says wrongly, and what to say instead.
struct Pronunciation: Identifiable, Hashable {
    var id = UUID()
    var from: String
    var to: String
    var regex: Bool
}

/// One selectable voice, with a name a person can read.
struct VoiceOption: Identifiable, Hashable {
    let id: String          // what the engine wants, e.g. "af_heart"
    let label: String       // what the pane shows, e.g. "Heart · American female"
    let group: String       // e.g. "American English"
}

/// Reads and writes the settings file VoiceClaude's Python side uses.
///
/// The file is the single source of truth, not UserDefaults: the shell tools and
/// the hook read it too, and the daemon re-reads it per request, so a change
/// here is heard on the next line spoken without restarting anything.
final class VoiceClaudeSettingsStore: ObservableObject {
    static let shared = VoiceClaudeSettingsStore()

    @Published var englishVoice = "af_heart"
    @Published var englishSpeed = 1.25
    @Published var germanVoice = "de_DE-thorsten-medium"
    @Published var germanSpeed = 1.0

    @Published var duckEnabled = false
    @Published var duckLevel = 25
    @Published var duckPause = false
    @Published var queueReplies = false

    @Published var skipRules: [SkipRule] = []
    @Published var pronunciations: [Pronunciation] = []

    @Published private(set) var englishVoices: [VoiceOption] = []
    @Published private(set) var germanVoices: [VoiceOption] = []
    @Published private(set) var loadFailed = false

    private var path: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".voice-claude.json").path
    }

    private init() {
        loadFromDisk()
        englishVoices = Self.cachedVoices(key: "voiceClaudeEnglishVoices", isGerman: false)
        germanVoices = Self.cachedVoices(key: "voiceClaudeGermanVoices", isGerman: true)
    }

    // MARK: - The settings file

    func loadFromDisk() {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let value = object["voice"] as? String { englishVoice = value }
        if let value = object["speed"] as? Double { englishSpeed = value }
        if let value = object["german_voice"] as? String { germanVoice = value }
        if let value = object["german_speed"] as? Double { germanSpeed = value }
        if let value = object["duck_enabled"] as? Bool { duckEnabled = value }
        if let value = object["duck_level"] as? Int { duckLevel = value }
        if let value = object["duck_pause"] as? Bool { duckPause = value }
        if let value = object["queue_replies"] as? Bool { queueReplies = value }

        if let rules = object["skip_rules"] as? [[String: Any]] {
            skipRules = rules.compactMap { rule in
                guard let pattern = rule["pattern"] as? String else { return nil }
                return SkipRule(label: (rule["label"] as? String) ?? "Rule",
                                pattern: pattern,
                                enabled: (rule["enabled"] as? Bool) ?? true)
            }
        }

        if let entries = object["pronunciations"] as? [[String: Any]] {
            pronunciations = entries.compactMap { entry in
                guard let from = entry["from"] as? String else { return nil }
                return Pronunciation(from: from,
                                     to: (entry["to"] as? String) ?? "",
                                     regex: (entry["regex"] as? Bool) ?? false)
            }
        }
    }

    func save() {
        var object: [String: Any] = [
            "voice": englishVoice,
            "speed": englishSpeed,
            "german_voice": germanVoice,
            "german_speed": germanSpeed,
            "duck_enabled": duckEnabled,
            "duck_level": duckLevel,
            "duck_pause": duckPause,
            "queue_replies": queueReplies,
            "pronunciations": pronunciations.map {
                ["from": $0.from, "to": $0.to, "regex": $0.regex]
            },
        ]

        // Leaving the rules out entirely means "use the built-in set", which is
        // how a fresh install behaves.
        if !skipRules.isEmpty {
            object["skip_rules"] = skipRules.map {
                ["label": $0.label, "pattern": $0.pattern, "enabled": $0.enabled]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    // MARK: - Available voices

    /// Asks the daemon what it has. The answer is cached, so the pickers still
    /// work when the engine is cold.
    func refreshVoices() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self,
                  let data = VoiceClaude.request(["command": "info"], timeoutSeconds: 10),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                DispatchQueue.main.async { self?.loadFailed = true }
                return
            }

            let english = (object["english_voices"] as? [String]) ?? []
            let german = (object["german_voices"] as? [String]) ?? []

            UserDefaults.standard.set(english, forKey: "voiceClaudeEnglishVoices")
            UserDefaults.standard.set(german, forKey: "voiceClaudeGermanVoices")

            DispatchQueue.main.async {
                self.loadFailed = false
                self.englishVoices = english.map(Self.describeKokoro)
                self.germanVoices = german.map(Self.describePiper)
                // The daemon's own view of the settings wins on first read.
                if let settings = object["config"] as? [String: Any] {
                    if let value = settings["voice"] as? String { self.englishVoice = value }
                    if let value = settings["speed"] as? Double { self.englishSpeed = value }
                    if let value = settings["german_voice"] as? String { self.germanVoice = value }
                    if let value = settings["german_speed"] as? Double { self.germanSpeed = value }
                    if let value = settings["duck_enabled"] as? Bool { self.duckEnabled = value }
                    if let value = settings["duck_level"] as? Int { self.duckLevel = value }
                    if let value = settings["duck_pause"] as? Bool { self.duckPause = value }
                    if let value = settings["queue_replies"] as? Bool { self.queueReplies = value }

                    // The daemon fills in the built-in rules, so this is where
                    // the pane first learns what they are.
                    if self.skipRules.isEmpty,
                       let rules = settings["skip_rules"] as? [[String: Any]] {
                        self.skipRules = rules.compactMap { rule in
                            guard let pattern = rule["pattern"] as? String else { return nil }
                            return SkipRule(label: (rule["label"] as? String) ?? "Rule",
                                            pattern: pattern,
                                            enabled: (rule["enabled"] as? Bool) ?? true)
                        }
                    }
                }
            }
        }
    }

    /// Speaks a sample in the given voice without disturbing the stored setting.
    func audition(voice: String, language: String) {
        let sample = language == "de"
            ? "Hallo, ich bin die Stimme, die deine Antworten vorliest."
            : "This is the voice that will read your replies aloud."
        VoiceClaudePlayer.shared.speak(sample, voice: voice, language: language)
    }

    /// Brings the dictation dictionary across, so a name only has to be taught
    /// once for both halves of the app.
    func importFromVocabulary() -> Int {
        let existing = Set(pronunciations.map { $0.from.lowercased() })
        var added = 0

        for entry in Prefs.shared.dictionary
        where !entry.from.isEmpty && !existing.contains(entry.from.lowercased()) {
            pronunciations.append(Pronunciation(from: entry.from, to: entry.to, regex: false))
            added += 1
        }

        if added > 0 { save() }
        return added
    }

    private static func cachedVoices(key: String, isGerman: Bool) -> [VoiceOption] {
        let names = UserDefaults.standard.stringArray(forKey: key) ?? []
        return names.map { isGerman ? describePiper($0) : describeKokoro($0) }
    }

    // MARK: - Names

    /// Kokoro encodes language and gender in the first two letters: "af_heart"
    /// is an American female called Heart.
    static func describeKokoro(_ name: String) -> VoiceOption {
        let languages: [Character: String] = [
            "a": "American English", "b": "British English", "e": "Spanish",
            "f": "French", "h": "Hindi", "i": "Italian", "j": "Japanese",
            "p": "Portuguese", "z": "Mandarin",
        ]

        let group = languages[name.first ?? "a"] ?? "Other"
        let gender: String = {
            let letters = Array(name)
            guard letters.count > 1 else { return "" }
            return letters[1] == "f" ? "female" : "male"
        }()

        let given = name.split(separator: "_").dropFirst().joined(separator: " ").capitalized
        let display = given.isEmpty ? name : given

        return VoiceOption(id: name, label: "\(display) · \(gender)", group: group)
    }

    /// Piper names look like "de_DE-thorsten-medium".
    static func describePiper(_ name: String) -> VoiceOption {
        let parts = name.split(separator: "-").map(String.init)
        guard parts.count >= 3 else {
            return VoiceOption(id: name, label: name, group: "German")
        }
        let person = parts[1].replacingOccurrences(of: "_", with: " ").capitalized
        let quality = parts[2].replacingOccurrences(of: "_", with: " ")
        return VoiceOption(id: name, label: "\(person) · \(quality) quality", group: "German")
    }
}

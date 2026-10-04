import Foundation
import Combine

struct Replacement: Codable, Identifiable, Equatable {
    var id = UUID()
    var from: String = ""
    var to: String = ""
}

/// User text-processing preferences, persisted to UserDefaults as JSON so the
/// dashboard can edit them live and the dictation path can read them.
final class Prefs: ObservableObject {
    static let shared = Prefs()

    @Published var removeFillers: Bool { didSet { UserDefaults.standard.set(removeFillers, forKey: "removeFillers") } }
    @Published var smartFormatting: Bool { didSet { UserDefaults.standard.set(smartFormatting, forKey: "smartFormatting") } }
    @Published var lowercaseOutput: Bool { didSet { UserDefaults.standard.set(lowercaseOutput, forKey: "lowercaseOutput") } }
    @Published var removePunctuation: Bool { didSet { UserDefaults.standard.set(removePunctuation, forKey: "removePunctuation") } }
    @Published var selectedMicUID: String { didSet { UserDefaults.standard.set(selectedMicUID, forKey: "selectedMicUID") } }
    @Published var keepCallAudio: Bool { didSet { UserDefaults.standard.set(keepCallAudio, forKey: "keepCallAudio") } }
    @Published var plainShortFragments: Bool { didSet { UserDefaults.standard.set(plainShortFragments, forKey: "plainShortFragments") } }
    @Published var autoOpenOnQuestion: Bool { didSet { UserDefaults.standard.set(autoOpenOnQuestion, forKey: "autoOpenOnQuestion") } }
    /// Command ids the user has switched off. Absent = on, so a newly added
    /// command is enabled by default.
    @Published var disabledCommands: Set<String> {
        didSet { UserDefaults.standard.set(Array(disabledCommands), forKey: "disabledCommands") }
    }
    @Published var dictionary: [Replacement] { didSet { save(dictionary, "dictionary") } }
    @Published var snippets: [Replacement] { didSet { save(snippets, "snippets") } }

    private init() {
        removeFillers = UserDefaults.standard.object(forKey: "removeFillers") as? Bool ?? true
        smartFormatting = UserDefaults.standard.object(forKey: "smartFormatting") as? Bool ?? true
        lowercaseOutput = UserDefaults.standard.object(forKey: "lowercaseOutput") as? Bool ?? false
        removePunctuation = UserDefaults.standard.object(forKey: "removePunctuation") as? Bool ?? false
        selectedMicUID = UserDefaults.standard.string(forKey: "selectedMicUID") ?? ""
        keepCallAudio = UserDefaults.standard.object(forKey: "keepCallAudio") as? Bool ?? false
        plainShortFragments = UserDefaults.standard.object(forKey: "plainShortFragments") as? Bool ?? true
        autoOpenOnQuestion = UserDefaults.standard.object(forKey: "autoOpenOnQuestion") as? Bool ?? true
        disabledCommands = Set(UserDefaults.standard.stringArray(forKey: "disabledCommands") ?? [])
        dictionary = Prefs.load("dictionary")
        snippets = Prefs.load("snippets")
    }

    private func save(_ list: [Replacement], _ key: String) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    func isCommandEnabled(_ id: String) -> Bool { !disabledCommands.contains(id) }

    func setCommand(_ id: String, enabled: Bool) {
        if enabled { disabledCommands.remove(id) } else { disabledCommands.insert(id) }
    }

    private static func load(_ key: String) -> [Replacement] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Replacement].self, from: data) else { return [] }
        return list
    }
}

/// Turns a raw whisper transcript into the final text to insert.
///
/// In this build the work happens in the shared Rust core, so the same rules
/// run here and on Windows. What stays on this side is keeping the core's copy
/// of the settings in step with the dashboard's, which still edits `Prefs`.
enum TextProcessor {
    static func process(_ raw: String,
                        forceLowercase: Bool = false,
                        forceRemovePunctuation: Bool = false) -> String {
        Prefs.shared.pushToCore()

        var flags: Core.ProcessFlags = []
        if forceLowercase { flags.insert(.lowercase) }
        if forceRemovePunctuation { flags.insert(.removePunctuation) }
        return Core.process(raw, flags: flags)
    }
}

extension Prefs {
    /// The core owns the settings file, so the whole object goes across before
    /// anything that depends on it. Cheap enough to do on every dictation, and
    /// far safer than trying to observe every individual change.
    func pushToCore() {
        let replacements: ([Replacement]) -> [[String: String]] = { list in
            list.map { ["id": $0.id.uuidString, "from": $0.from, "to": $0.to] }
        }

        let settings: [String: Any] = [
            "removeFillers": removeFillers,
            "smartFormatting": smartFormatting,
            "lowercaseOutput": lowercaseOutput,
            "removePunctuation": removePunctuation,
            "plainShortFragments": plainShortFragments,
            "autoOpenOnQuestion": autoOpenOnQuestion,
            "keepCallAudio": keepCallAudio,
            "selectedMicUid": selectedMicUID,
            "language": Settings.language,
            "hotkey": Settings.hotkey.rawValue,
            "disabledCommands": Array(disabledCommands),
            "dictionary": replacements(dictionary),
            "snippets": replacements(snippets),
            "voiceClaudeRoot": UserDefaults.standard.string(forKey: "voiceClaudeRoot") ?? "",
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: settings),
              let json = String(data: data, encoding: .utf8) else { return }
        Core.pushSettings(json)
    }
}

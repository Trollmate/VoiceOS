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
    @Published var returnEndsDictation: Bool { didSet { UserDefaults.standard.set(returnEndsDictation, forKey: "returnEndsDictation") } }
    @Published var answerInClaude: Bool { didSet { UserDefaults.standard.set(answerInClaude, forKey: "answerInClaude") } }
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
        returnEndsDictation = UserDefaults.standard.object(forKey: "returnEndsDictation") as? Bool ?? true
        answerInClaude = UserDefaults.standard.object(forKey: "answerInClaude") as? Bool ?? true
        disabledCommands = Set(UserDefaults.standard.stringArray(forKey: "disabledCommands") ?? [])
        dictionary = Prefs.load("dictionary")
        snippets = Prefs.seededSnippets()
    }

    /// The stored snippet list, with any built-in default it has never been
    /// offered before merged in. Every cue that has been offered once is
    /// remembered by name, so a default the user deletes stays deleted while a
    /// default added in a later version still arrives.
    private static func seededSnippets() -> [Replacement] {
        var list = Prefs.load("snippets")
        var offered = Set(UserDefaults.standard.stringArray(forKey: "seededSnippetCues") ?? [])
        // Builds before this one recorded the first seeding as a single flag,
        // without saying which cues it covered — whatever is in the list now is.
        if offered.isEmpty, UserDefaults.standard.bool(forKey: "snippetsSeeded") {
            offered = Set(list.map { $0.from.lowercased() })
        }

        let present = Set(list.map { $0.from.lowercased() })
        let additions = defaultSnippets.filter {
            !offered.contains($0.from.lowercased()) && !present.contains($0.from.lowercased())
        }

        offered.formUnion(defaultSnippets.map { $0.from.lowercased() })
        UserDefaults.standard.set(Array(offered), forKey: "seededSnippetCues")

        guard !additions.isEmpty else { return list }
        list += additions
        // didSet does not fire during init, so the merged list is written here —
        // otherwise the cues would be marked offered and the rules lost.
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: "snippets")
        }
        return list
    }

    /// Seeded once, only when the user has never edited the snippet list. Whisper
    /// spells the same cue several ways, so each spelling gets its own rule.
    static let defaultSnippets: [Replacement] = {
        let addresses: [(String, [String])] = [
            ("ai.blocksberg@gmail.com", ["AI email", "AI e-mail", "AI Mail", "KI E-Mail"]),
            ("vfxjohannes.business@gmail.com", ["VFX email", "VFX e-mail", "VFX Mail"]),
            ("privat.blocksberg@gmail.com",
             ["private email", "privat email", "private e-mail", "privat e-mail", "Privat Mail"]),
            ("businessblocksberg@gmail.com", ["business email", "business e-mail", "Business Mail"]),
            ("habibiblocksberg69@yahoo.com",
             ["69 email", "69 e-mail", "six nine email", "sixty-nine email", "sixty nine email"]),
            ("habibiblocksberg96@yahoo.com",
             ["96 email", "96 e-mail", "nine six email", "ninety-six email", "ninety six email"]),
        ]
        return addresses.flatMap { address, cues in
            cues.map { Replacement(from: $0, to: address) }
        }
    }()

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

/// Turns a raw whisper transcript into the final text to insert. Every step is
/// a pure string operation — no model, no network — so it adds no latency.
enum TextProcessor {
    /// A fragment this short is a word being dropped into existing text, not a
    /// sentence, so it gets no leading capital and no trailing full stop.
    private static let fragmentWordLimit = 2

    static func process(_ raw: String,
                        forceLowercase: Bool = false,
                        forceRemovePunctuation: Bool = false) -> String {
        let prefs = Prefs.shared
        var text = raw

        if prefs.removeFillers { text = removeFillers(text) }
        text = applyReplacements(text, prefs.dictionary)   // dictionary: whole-word, case-insensitive
        let snippet = applySnippets(text, prefs.snippets)    // snippets: cue phrase -> expansion
        text = snippet.text
        if prefs.smartFormatting { text = applyFormatting(text, prefs: prefs) }

        text = tidy(text)

        // A fired snippet is literal text the user wrote out by hand. Stripping
        // its capital or its full stop would corrupt an address or a signature,
        // so the short-fragment rule stands down.
        if prefs.plainShortFragments && !snippet.fired {
            text = plainifyFragment(text, spokenWords: wordCount(raw))
        }

        if prefs.removePunctuation || forceRemovePunctuation {
            text = text.replacingOccurrences(of: #"[.,!?;:]"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        }
        if prefs.lowercaseOutput || forceLowercase { text = text.lowercased() }

        return text
    }

    // MARK: - Filler removal

    /// Fillers that are not real words in any language we dictate in.
    private static let neutralFillers = ["u+h+", "u+h+m+", "e+r+m+", "ä+h+m*", "ö+h+m*", "h+m+", "m+h+m+"]
    /// English fillers that are ordinary German words — "um" (at/around), "er"
    /// (he), "ah". Removing these from German dictation silently eats words, so
    /// they only apply when the language is explicitly English.
    private static let englishOnlyFillers = ["u+m+", "e+r+", "a+h+"]

    private static var cachedFillerRegex: (language: String, regex: NSRegularExpression?)?

    private static func fillerRegex() -> NSRegularExpression? {
        let language = Settings.language
        if let cached = cachedFillerRegex, cached.language == language { return cached.regex }

        var alternatives = neutralFillers
        if language == "en" { alternatives += englishOnlyFillers }
        // Only a trailing comma is swallowed — taking a period here is what used
        // to strip the full stop off "I think so, um."
        let pattern = #"\b("# + alternatives.joined(separator: "|") + #")\b,?"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        cachedFillerRegex = (language, regex)
        return regex
    }

    private static func removeFillers(_ text: String) -> String {
        guard let regex = fillerRegex() else { return text }
        let range = NSRange(text.startIndex..., in: text)
        var result = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        // A filler at the very start ("Uh, we should go") leaves the next word
        // lowercased once it's gone.
        if let first = text.first, first.isUppercase { result = capitalizingFirstLetter(result) }
        return result
    }

    private static func capitalizingFirstLetter(_ text: String) -> String {
        guard let index = text.firstIndex(where: { $0.isLetter }) else { return text }
        guard text[index].isLowercase else { return text }
        return text.replacingCharacters(in: index...index, with: text[index].uppercased())
    }

    // MARK: - Dictionary (word replacements)

    private static func applyReplacements(_ text: String, _ rules: [Replacement]) -> String {
        var result = text
        for rule in rules where !rule.from.isEmpty {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: rule.from) + "\\b"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            let template = NSRegularExpression.escapedTemplate(for: rule.to)
            result = re.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }

    // MARK: - Snippets (cue phrase -> full text)

    static func applySnippets(_ text: String, _ snippets: [Replacement]) -> (text: String, fired: Bool) {
        var result = text
        var fired = false
        for snippet in snippets where !snippet.from.isEmpty {
            let cue = NSRegularExpression.escapedPattern(for: snippet.from)
            // Whisper ends every utterance with a full stop, so a cue spoken on
            // its own arrives as "AI email." — the stop is punctuation it added,
            // not something to leave hanging off an address. It is swallowed only
            // when the cue is the whole utterance; a cue inside a sentence keeps
            // the sentence's own stop, so "Send it to my address." still ends.
            let pattern = #"^[ \t]*"# + cue + #"\.?[ \t]*$|"# + cue
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            guard re.firstMatch(in: result, range: range) != nil else { continue }
            let template = NSRegularExpression.escapedTemplate(for: snippet.to)
            result = re.stringByReplacingMatches(in: result, range: range, withTemplate: template)
            fired = true
        }
        return (result, fired)
    }

    // MARK: - Smart formatting (spoken commands -> structure), all rule-based

    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    ]

    private static func applyFormatting(_ text: String, prefs: Prefs) -> String {
        var t = text

        // "enter" is Habibi's paragraph break and is spoken far more often as a
        // command than written as prose, so it stays unconditional. The cost is
        // that "I will enter the building" splits in two; turn Smart formatting
        // off if that ever matters more than the command does.
        if prefs.isCommandEnabled("enter") { t = replacePhrase(t, "enter", with: "\n\n") }
        if prefs.isCommandEnabled("newParagraph") { t = replacePhrase(t, "new paragraph", with: "\n\n") }
        if prefs.isCommandEnabled("newLine") { t = replacePhrase(t, "new line", with: "\n") }
        if prefs.isCommandEnabled("numberedList") { t = applyNumberedList(t) }
        if prefs.isCommandEnabled("bullets") { t = applyBullets(t) }
        return t
    }

    /// "Number one … number two …" -> "1. …\n2. …" whenever there are at least
    /// two cues. Position and ordering gates were tried and removed — they broke
    /// lists dictated mid-sentence, which is how Habibi actually speaks them.
    private static func applyNumberedList(_ text: String) -> String {
        var digits = "(\\d+"
        for word in numberWords.keys { digits += "|" + word }
        digits += ")"
        guard let re = try? NSRegularExpression(pattern: "\\bnumber \(digits)\\b[,.]?", options: [.caseInsensitive])
        else { return text }

        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else { return text }

        let values = matches.map { m -> Int in
            let token = ns.substring(with: m.range(at: 1)).lowercased()
            return Int(token) ?? numberWords[token] ?? 0
        }

        var out = ""
        var last = 0
        for (m, value) in zip(matches, values) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += "\n\(value). "
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func applyBullets(_ text: String) -> String {
        guard text.range(of: "bullet point", options: .caseInsensitive) != nil else { return text }
        return replacePhrase(text, "bullet point", with: "\n- ")
    }

    private static func replacePhrase(_ text: String, _ phrase: String, with replacement: String) -> String {
        let pattern = "\\s*\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b[,.]?\\s*"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return re.stringByReplacingMatches(in: text, range: range,
                                           withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    // MARK: - Short fragments

    /// One or two words dictated into the middle of existing text. Whisper always
    /// returns them as a sentence — "Test." — which then has to be hand-fixed.
    private static func plainifyFragment(_ text: String, spokenWords: Int) -> String {
        guard !text.contains("\n") else { return text }
        // Judge what was actually said, not what survived filler removal —
        // otherwise "That works, uh." shrinks to two words and loses its stop.
        guard spokenWords <= fragmentWordLimit else { return text }
        let words = text.split(separator: " ").filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= fragmentWordLimit else { return text }

        // Only a full stop is stripped. Whisper ends every utterance with one,
        // so it carries no intent — but "?" and "!" it only writes when it heard
        // the intonation, so those mark a complete utterance and are left alone.
        var body = text
        if body.hasSuffix(".") { body.removeLast() } else { return text }
        guard !body.contains(where: { ".!?".contains($0) }) else { return text }

        var result = body
        // Leave acronyms and names that are already mixed case ("NASA", "iPhone").
        if let first = result.first, first.isUppercase {
            let firstWord = result.split(separator: " ").first.map(String.init) ?? result
            if firstWord.dropFirst().allSatisfy({ !$0.isUppercase }) {
                result = result.prefix(1).lowercased() + result.dropFirst()
            }
        }
        // A fragment is being dropped into the middle of a sentence, so it needs
        // the space that would otherwise be typed by hand straight afterwards.
        return result + " "
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
    }

    // MARK: - Tidy

    private static func tidy(_ text: String) -> String {
        var t = text
        // Collapse runs of spaces/tabs.
        t = t.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        // Trim spaces around newlines.
        t = t.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        // Collapse 3+ newlines to a paragraph break.
        t = t.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        // A comma orphaned by filler removal, now sitting before the real
        // sentence punctuation: "I think so, ." -> "I think so."
        t = t.replacingOccurrences(of: #",(\s*[,.!?;:])"#, with: "$1", options: .regularExpression)
        // Space before sentence punctuation left by filler removal.
        t = t.replacingOccurrences(of: " +([,.!?;:])", with: "$1", options: .regularExpression)
        // Leading comma left where a filler opened the sentence. Deliberately
        // does not touch newlines — a spoken "new line" at the very start must
        // survive.
        t = t.replacingOccurrences(of: #"^[ \t]*,[ \t]*"#, with: "", options: .regularExpression)
        // Trim only spaces/tabs at the ends — keep leading/trailing newlines so a
        // spoken "new line" at the very start still inserts a break.
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }
}

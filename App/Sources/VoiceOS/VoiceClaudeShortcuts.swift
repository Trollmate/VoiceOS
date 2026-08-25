import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A key combination the user can record and the system can register.
struct Shortcut: Equatable, Codable {
    var keyCode: UInt32
    var modifiers: UInt32          // Carbon modifier mask

    /// What the user sees, e.g. "⌃⌥⌘R".
    var label: String {
        var out = ""
        if modifiers & UInt32(controlKey) != 0 { out += "\u{2303}" }
        if modifiers & UInt32(optionKey) != 0 { out += "\u{2325}" }
        if modifiers & UInt32(shiftKey) != 0 { out += "\u{21E7}" }
        if modifiers & UInt32(cmdKey) != 0 { out += "\u{2318}" }
        return out + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "\u{21A9}"
        case kVK_Escape: return "\u{238B}"
        case kVK_Tab: return "\u{21E5}"
        case kVK_ANSI_A: return "A"; case kVK_ANSI_B: return "B"; case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"; case kVK_ANSI_E: return "E"; case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"; case kVK_ANSI_H: return "H"; case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"; case kVK_ANSI_K: return "K"; case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"; case kVK_ANSI_N: return "N"; case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"; case kVK_ANSI_Q: return "Q"; case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"; case kVK_ANSI_T: return "T"; case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"; case kVK_ANSI_W: return "W"; case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"; case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"; case kVK_ANSI_1: return "1"; case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"; case kVK_ANSI_4: return "4"; case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"; case kVK_ANSI_7: return "7"; case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Period: return "."; case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Slash: return "/"; case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"; case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_LeftBracket: return "["; case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Minus: return "-"; case kVK_ANSI_Equal: return "="
        default: return "Key \(code)"
        }
    }

    /// Translates an NSEvent from the recorder into Carbon's world.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }

        // A bare key would swallow ordinary typing everywhere, so at least one
        // modifier is required.
        guard carbon != 0 else { return nil }

        self.keyCode = UInt32(event.keyCode)
        self.modifiers = carbon
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// The things a global shortcut can trigger.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    case conversation
    case readSelection
    case readClipboard
    case playPause
    case stopSpeaking

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conversation: return "Conversation mode"
        case .readSelection: return "Read selection aloud"
        case .readClipboard: return "Read clipboard aloud"
        case .playPause: return "Play / pause speech"
        case .stopSpeaking: return "Stop speaking"
        }
    }

    var caption: String {
        switch self {
        case .conversation: return "Opens the mic and keeps it open. Say \"stop dictation\" to send."
        case .readSelection: return "Reads whatever text is selected in the frontmost app."
        case .readClipboard: return "Reads whatever you last copied."
        case .playPause: return "Pauses or resumes the current playback."
        case .stopSpeaking: return "Cuts off speech immediately."
        }
    }

    var icon: String {
        switch self {
        case .conversation: return "bubble.left.and.bubble.right.fill"
        case .readSelection: return "text.cursor"
        case .readClipboard: return "doc.on.clipboard"
        case .playPause: return "playpause.fill"
        case .stopSpeaking: return "stop.fill"
        }
    }

    /// Sensible out-of-the-box combinations, none of which collide with common
    /// system shortcuts.
    var defaultShortcut: Shortcut? {
        switch self {
        case .conversation: return Shortcut(keyCode: UInt32(kVK_ANSI_C),
                                            modifiers: UInt32(controlKey | optionKey | cmdKey))
        case .readSelection: return Shortcut(keyCode: UInt32(kVK_ANSI_S),
                                             modifiers: UInt32(controlKey | optionKey | cmdKey))
        case .readClipboard: return Shortcut(keyCode: UInt32(kVK_ANSI_V),
                                             modifiers: UInt32(controlKey | optionKey | cmdKey))
        case .playPause: return Shortcut(keyCode: UInt32(kVK_ANSI_P),
                                         modifiers: UInt32(controlKey | optionKey | cmdKey))
        case .stopSpeaking: return Shortcut(keyCode: UInt32(kVK_Escape),
                                            modifiers: UInt32(controlKey | optionKey | cmdKey))
        }
    }
}

/// Registers the speaking shortcuts system-wide.
///
/// Carbon's hot key API is used rather than an event monitor because it works
/// without Accessibility permission and does not see every keystroke the user
/// types — it only fires on the combinations registered here.
final class VoiceClaudeShortcuts: ObservableObject {
    static let shared = VoiceClaudeShortcuts()

    @Published private(set) var bindings: [ShortcutAction: Shortcut] = [:]
    /// Set when a shortcut fired but could not be carried out, so the pane can say so.
    @Published var lastProblem: String?

    private var handlers: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: ShortcutAction] = [:]
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?
    private let defaultsKey = "voiceClaudeShortcuts"

    private init() { load() }

    // MARK: - Lifecycle

    func start() {
        installEventHandler()
        reregisterAll()
    }

    func set(_ shortcut: Shortcut?, for action: ShortcutAction) {
        if let shortcut {
            bindings[action] = shortcut
        } else {
            bindings.removeValue(forKey: action)
        }
        save()
        reregisterAll()
    }

    func resetToDefaults() {
        bindings = [:]
        for action in ShortcutAction.allCases {
            if let shortcut = action.defaultShortcut { bindings[action] = shortcut }
        }
        save()
        reregisterAll()
    }

    /// The action already using this combination, if any.
    func conflict(for shortcut: Shortcut, excluding action: ShortcutAction) -> ShortcutAction? {
        bindings.first { $0.key != action && $0.value == shortcut }?.key
    }

    // MARK: - Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode([String: Shortcut].self, from: data)
        else {
            for action in ShortcutAction.allCases {
                if let shortcut = action.defaultShortcut { bindings[action] = shortcut }
            }
            return
        }

        for (key, shortcut) in stored {
            if let action = ShortcutAction(rawValue: key) { bindings[action] = shortcut }
        }
    }

    private func save() {
        let stored = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    // MARK: - Registration

    private func reregisterAll() {
        for (_, ref) in handlers { UnregisterEventHotKey(ref) }
        handlers = [:]
        actions = [:]

        for (action, shortcut) in bindings {
            let id = nextID
            nextID += 1

            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: OSType(0x56434C44), id: id)  // 'VCLD'
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                             hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                handlers[id] = ref
                actions[id] = action
            }
        }
    }

    private func installEventHandler() {
        guard eventHandler == nil else { return }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }

            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)

            let manager = Unmanaged<VoiceClaudeShortcuts>.fromOpaque(userData).takeUnretainedValue()
            if let action = manager.actions[hotKeyID.id] {
                DispatchQueue.main.async { manager.perform(action) }
            }
            return noErr
        }

        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    // MARK: - Actions

    func perform(_ action: ShortcutAction) {
        lastProblem = nil

        switch action {
        case .conversation:
            ConversationController.shared.toggle()

        case .playPause:
            guard VoiceClaudePlayer.shared.hasAudio else {
                report("Nothing is playing.")
                return
            }
            VoiceClaudePlayer.shared.togglePlayPause()

        case .stopSpeaking:
            VoiceClaudePlayer.shared.stop()
            DispatchQueue.global(qos: .userInitiated).async { VoiceClaude.stopSpeaking() }

        case .readClipboard:
            speak(NSPasteboard.general.string(forType: .string), source: "clipboard")

        case .readSelection:
            // Reading a selection means synthesizing Cmd+C into another app,
            // which macOS only allows with Accessibility permission.
            guard AXIsProcessTrusted() else {
                report("VoiceOS needs Accessibility permission to read a selection.")
                DispatchQueue.main.async {
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                    AXIsProcessTrustedWithOptions(options as CFDictionary)
                }
                return
            }

            VoiceClaudeToast.shared.show("Reading selection…")
            SelectionReader.copySelection { [weak self] text in
                self?.speak(text, source: "selection")
            }
        }
    }

    private func speak(_ text: String?, source: String) {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            report(source == "selection"
                   ? "No text was selected. Select some text, then press the shortcut."
                   : "The clipboard has no text in it.")
            return
        }

        VoiceClaudeToast.shared.show(String(text.prefix(60)))
        VoiceClaudePlayer.shared.speak(text)
    }

    private func report(_ message: String) {
        lastProblem = message
        VoiceClaudeToast.shared.show(message, isError: true)
    }
}

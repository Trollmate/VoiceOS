import AppKit
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let controller = DictationController()
    private let hotkey = HotkeyManager()
    private lazy var dashboard = DashboardWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        requestPermissions()

        // A hands-free mode already owns the microphone. Letting push-to-talk
        // start a second recorder on the same input left both stuck open.
        hotkey.onKeyDown = { [weak self] mode in
            guard !ConversationController.shared.isActive else { return }
            self?.controller.startListening(mode: mode)
        }
        hotkey.onKeyUp = { [weak self] in
            guard !ConversationController.shared.isActive else { return }
            self?.controller.stopAndTranscribe()
        }
        hotkey.onCancel = { [weak self] in self?.controller.cancel() }
        // Double-tapping the dictation key is the fastest way into the loop —
        // no second shortcut to remember.
        hotkey.onDoubleTap = { ConversationController.shared.toggleLatched() }
        hotkey.onTripleTap = { ConversationController.shared.toggleLoop() }
        hotkey.start()

        // The speaking shortcuts are registered system-wide, so they work while
        // the dashboard is closed.
        VoiceClaudeShortcuts.shared.start()

        // The audio engine takes a moment to come up; doing it now means the
        // first dictation of the session starts as fast as every later one.
        controller.prewarm()

        if CommandLine.arguments.contains("--dashboard") {
            DispatchQueue.main.async { [weak self] in self?.dashboard.show() }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "VoiceOS")
        }

        let menu = NSMenu()

        let hint = NSMenuItem(title: "Hold \(Settings.hotkey.label) to dictate", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)

        menu.addItem(.separator())

        // Quick hotkey submenu.
        let keyMenu = NSMenu()
        for choice in HotkeyChoice.allCases {
            let item = NSMenuItem(title: choice.label, action: #selector(setHotkey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = Settings.hotkey == choice ? .on : .off
            keyMenu.addItem(item)
        }
        let keyItem = NSMenuItem(title: "Push-to-talk Key", action: nil, keyEquivalent: "")
        menu.setSubmenu(keyMenu, for: keyItem)
        menu.addItem(keyItem)

        // Quick language submenu.
        let langMenu = NSMenu()
        for (title, code) in Self.languages {
            let item = NSMenuItem(title: title, action: #selector(setLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = Settings.language == code ? .on : .off
            langMenu.addItem(item)
        }
        let langItem = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        menu.setSubmenu(langMenu, for: langItem)
        menu.addItem(langItem)

        menu.addItem(.separator())

        let dash = NSMenuItem(title: "Open Dashboard\u{2026}", action: #selector(openDashboard), keyEquivalent: "d")
        dash.target = self
        menu.addItem(dash)

        let permItem = NSMenuItem(title: "Accessibility Settings\u{2026}", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        permItem.target = self
        menu.addItem(permItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit VoiceOS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        menu.delegate = self
        statusItem.menu = menu
    }

    static let languages: [(String, String)] = [
        ("Auto-detect", "auto"), ("English", "en"), ("Deutsch", "de"),
        ("Espa\u{00F1}ol", "es"), ("Fran\u{00E7}ais", "fr"), ("Italiano", "it"),
        ("Portugu\u{00EA}s", "pt"), ("Nederlands", "nl"),
    ]

    @objc private func openDashboard() {
        dashboard.show()
    }

    @objc private func setHotkey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let choice = HotkeyChoice(rawValue: raw) else { return }
        Settings.hotkey = choice
    }

    @objc private func setLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        Settings.language = code
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if !granted {
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = "Microphone access required"
                    alert.informativeText = "VoiceOS needs the microphone to transcribe speech. Grant access in System Settings > Privacy & Security > Microphone."
                    alert.runModal()
                }
            }
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    /// Refresh the hint text and submenu checkmarks when the menu opens, so
    /// changes made in the dashboard are reflected here too.
    func menuWillOpen(_ menu: NSMenu) {
        menu.items.first?.title = "Hold \(Settings.hotkey.label) to dictate"
        for item in menu.items {
            if item.title == "Push-to-talk Key" {
                item.submenu?.items.forEach { $0.state = ($0.representedObject as? String) == Settings.hotkey.rawValue ? .on : .off }
            } else if item.title == "Language" {
                item.submenu?.items.forEach { $0.state = ($0.representedObject as? String) == Settings.language ? .on : .off }
            }
        }
    }
}

enum Settings {
    static var hotkey: HotkeyChoice {
        get { HotkeyChoice(rawValue: UserDefaults.standard.string(forKey: "hotkey") ?? "") ?? .rightOption }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "hotkey") }
    }

    static var language: String {
        get { UserDefaults.standard.string(forKey: "language") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }
}

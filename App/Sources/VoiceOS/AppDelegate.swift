import AppKit
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let controller = DictationController()
    private let hotkey = HotkeyManager()
    private lazy var dashboard = DashboardWindowController()
    private var keyDownAt: Date?
    /// A hands-free dictation was interrupted by this press and is being kept
    /// until the release shows whether it was a tap.
    private var parkedByKey = false
    private var pendingTakeover: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {

        // The dashboard opens on every launch, and it does so BEFORE anything
        // else is set up. Everything below this can block: the microphone
        // permission prompt, the accessibility prompt, the audio engine warming
        // up, a socket the speech tool is not answering on. Any one of those
        // stalling means the window never appears, which looks like a broken
        // feature rather than something merely waiting its turn.
        //
        // "--no-dashboard" suppresses it, and so does turning the setting off,
        // for a login-item launch that should stay out of the way.
        let suppressed = CommandLine.arguments.contains("--no-dashboard")
        let wanted = UserDefaults.standard.object(forKey: "openDashboardAtLaunch") as? Bool ?? true
        if !suppressed && wanted {
            dashboard.show()
        }
        setupStatusItem()
        requestPermissions()

        // Push-to-talk always wins. A hands-free mode owns the microphone, so
        // it is closed first — two recorders on one input left both stuck open —
        // but the key is never simply ignored, which used to strand him inside
        // the review state with no way back to ordinary dictation.
        //
        // What the hands-free mode had heard so far is kept, not dropped: if
        // the key comes straight back up it was a tap, and a tap ends that
        // dictation and types it, the same as Return does.
        hotkey.onKeyDown = { [weak self] mode in
            guard let self else { return }
            self.keyDownAt = Date()
            self.pendingTakeover?.cancel()
            self.pendingTakeover = nil

            if ConversationController.shared.isActive {
                self.parkedByKey = ConversationController.shared.yieldToPushToTalk()
                // A beat for the audio engine to let go of the input before a
                // second one claims it. Held as a work item so a tap shorter
                // than the beat can call it off — otherwise the recorder starts
                // after the key is already up, with nothing left to stop it.
                let takeover = DispatchWorkItem { [weak self] in
                    self?.pendingTakeover = nil
                    self?.controller.startListening(mode: mode)
                }
                self.pendingTakeover = takeover
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: takeover)
                return
            }
            self.parkedByKey = false
            self.controller.startListening(mode: mode)
        }
        hotkey.onKeyUp = { [weak self] in
            guard let self else { return }
            self.pendingTakeover?.cancel()
            self.pendingTakeover = nil

            let held = self.keyDownAt.map { Date().timeIntervalSince($0) } ?? 1
            if self.parkedByKey {
                self.parkedByKey = false
                if held < self.hotkey.tapWindow && Prefs.shared.returnEndsDictation {
                    // A tap. The sliver push-to-talk recorded is nothing; the
                    // dictation it interrupted is what he meant to finish.
                    self.controller.cancel()
                    ConversationController.shared.finishParked()
                    return
                }
                ConversationController.shared.discardParked()
            }
            self.controller.stopAndTranscribe()
        }
        hotkey.onCancel = { [weak self] in
            self?.pendingTakeover?.cancel()
            self?.pendingTakeover = nil
            self?.controller.cancel()
        }
        // Double-tapping the dictation key is the fastest way into the loop —
        // no second shortcut to remember. A tap that has just ended a dictation
        // is not the first half of a double tap, though: without the check,
        // finishing one dictation by key would immediately start another.
        hotkey.onDoubleTap = {
            guard !ConversationController.shared.recentlyFinishedByKey else { return }
            ConversationController.shared.toggleLatched()
        }
        hotkey.onTripleTap = {
            guard !ConversationController.shared.recentlyFinishedByKey else { return }
            ConversationController.shared.toggleLoop()
        }
        hotkey.start()

        // The speaking shortcuts are registered system-wide, so they work while
        // the dashboard is closed.
        VoiceClaudeShortcuts.shared.start()
        // Watches for a spoken reply that ended in a question, and opens the
        // microphone by itself. Runs whether or not conversation mode is on.
        ConversationController.shared.startQuestionWatch()

        // The audio engine takes a moment to come up; doing it now means the
        // first dictation of the session starts as fast as every later one.
        controller.prewarm()

    }

    /// Clicking the app when it is already running does not launch it again —
    /// macOS simply reactivates it, and none of the launch code above runs. That
    /// is why opening the app a second time appeared to do nothing at all. This
    /// is the hook that fires instead, and it opens the dashboard the same way.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        dashboard.show()
        return true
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

    /// Only the two languages Habibi dictates in. Whisper can do far more, but
    /// every extra entry is one more way to leave the app in a language that
    /// silently mistranscribes everything.
    static let languages: [(String, String)] = [
        ("Auto-detect", "auto"), ("English", "en"), ("Deutsch", "de"),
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

    /// Codes still offered in the UI. A stored value outside this set is a
    /// leftover from when more languages were listed, and reads back as "auto".
    static let supportedLanguages: Set<String> = ["auto", "en", "de"]

    static var language: String {
        get {
            let stored = UserDefaults.standard.string(forKey: "language") ?? "auto"
            return supportedLanguages.contains(stored) ? stored : "auto"
        }
        set { UserDefaults.standard.set(newValue, forKey: "language") }
    }
}

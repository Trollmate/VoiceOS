import AppKit

/// Puts the Claude desktop app in front, so an answer lands in its chat.
///
/// A spoken reply that ends in a question opens the microphone wherever he
/// happens to be — often another window, because he went off to do something
/// while Claude was working. The answer belongs in the chat that asked, not in
/// whatever is in front, so Claude is brought forward before the text is typed.
enum ClaudeWindow {
    /// Overridable from the command line (`defaults write com.johannes.voiceos
    /// claudeBundleID …`), which is how this is tested: Claude cannot be driven
    /// from outside, so a plain text editor stands in for it.
    static var bundleID: String {
        UserDefaults.standard.string(forKey: "claudeBundleID") ?? "com.anthropic.claudefordesktop"
    }

    static var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
    }

    /// Calls `then` on the main queue once Claude is in front. When it already
    /// is, or is not running at all, `then` runs straight away and the text
    /// goes where the cursor is, exactly as it did before this existed.
    static func bringForward(then: @escaping () -> Void) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            then()
            return
        }
        // Asked for early, because Claude builds its accessibility tree only
        // once someone asks for it, and that takes a moment.
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        // Being in front is not enough: the cursor has to be in the message
        // box, and after he has been elsewhere it usually is not.
        let typeIntoPrompt = { focusPrompt(in: element, then: then) }

        guard !isFrontmost else {
            typeIntoPrompt()
            return
        }

        if app.isHidden { app.unhide() }

        // Asking Launch Services to open an app that is already running is the
        // dependable way to front it. A background app activating another one
        // directly is something macOS 14 is free to refuse.
        if let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                if error != nil { DispatchQueue.main.async { app.activate(options: [.activateAllWindows]) } }
            }
        } else {
            app.activate(options: [.activateAllWindows])
        }

        waitUntilFrontmost(attempts: 40, then: typeIntoPrompt)
    }

    /// Puts the cursor at the end of Claude's message box. The box announces
    /// itself to Accessibility as a text area described as "Prompt". If it
    /// cannot be found — a different Claude version, a window without one —
    /// the words go wherever the cursor already is, as before.
    private static func focusPrompt(in app: AXUIElement, then: @escaping () -> Void) {
        guard let window = copy(app, kAXFocusedWindowAttribute) ?? copy(app, kAXMainWindowAttribute),
              let prompt = findPrompt(in: window as! AXUIElement, depth: 0)
        else {
            then()
            return
        }

        AXUIElementSetAttributeValue(prompt, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        // At the end, so anything already drafted there is added to, not split.
        if let length = copy(prompt, kAXNumberOfCharactersAttribute) as? Int {
            var range = CFRange(location: length, length: 0)
            if let value = AXValueCreate(.cfRange, &range) {
                AXUIElementSetAttributeValue(prompt, kAXSelectedTextRangeAttribute as CFString, value)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: then)
    }

    private static func findPrompt(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 40 else { return nil }
        if copy(element, kAXRoleAttribute) as? String == kAXTextAreaRole,
           copy(element, kAXDescriptionAttribute) as? String == "Prompt" {
            return element
        }
        for child in (copy(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            if let found = findPrompt(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func waitUntilFrontmost(attempts: Int, then: @escaping () -> Void) {
        if isFrontmost {
            // In front is not yet ready to type into: the window still has to
            // become key and hand the focus back to the message box.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: then)
            return
        }
        guard attempts > 0 else {
            // Never came forward. Typing where the cursor is beats losing the
            // words altogether.
            then()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            waitUntilFrontmost(attempts: attempts - 1, then: then)
        }
    }
}

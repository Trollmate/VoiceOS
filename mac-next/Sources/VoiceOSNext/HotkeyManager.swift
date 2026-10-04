import AppKit

/// The push-to-talk key options the user can pick in the dashboard.
enum HotkeyChoice: String, CaseIterable, Identifiable {
    case rightOption
    case leftOption
    case fn
    case rightCommand
    case rightControl

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rightOption: return "Right Option \u{2325}"
        case .leftOption: return "Left Option \u{2325}"
        case .fn: return "Fn"
        case .rightCommand: return "Right Command \u{2318}"
        case .rightControl: return "Right Control \u{2303}"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .leftOption: return 58
        case .fn: return 63
        case .rightCommand: return 54
        case .rightControl: return 62
        }
    }

    /// The modifier flag the key raises, used to tell press from release.
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption, .leftOption: return .option
        case .fn: return .function
        case .rightCommand: return .command
        case .rightControl: return .control
        }
    }

    /// Device-specific bit for this exact physical key. The generic `flag` above
    /// cannot tell left from right, so holding left Option and releasing right
    /// Option leaves `.option` set and the release is never seen — the dictation
    /// sticks on. Fn is the one key with no device bit, so it falls back.
    var deviceMask: UInt? {
        switch self {
        case .leftOption: return 0x20      // NX_DEVICELALTKEYMASK
        case .rightOption: return 0x40     // NX_DEVICERALTKEYMASK
        case .rightCommand: return 0x10    // NX_DEVICERCMDKEYMASK
        case .rightControl: return 0x2000  // NX_DEVICERCTLKEYMASK
        case .fn: return nil
        }
    }
}

/// How a dictation session was triggered, decided by co-held modifiers when the
/// push-to-talk key goes down.
enum DictationMode {
    case normal       // just the dictation key
    case cleanup      // + Shift: force lowercase + remove punctuation
    case quickNote    // + Left Option: send the result to a new Apple Note
}

/// Watches globally for the push-to-talk key held down. Esc while held cancels.
final class HotkeyManager {
    var onKeyDown: ((DictationMode) -> Void)?
    var onKeyUp: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Two quick taps of the dictation key, with no dictation in between.
    var onDoubleTap: (() -> Void)?
    /// Three quick taps.
    var onTripleTap: (() -> Void)?

    private var isHeld = false
    private var lastReleasedAt: Date?
    private var pressedAt: Date?
    private var suppressNextRelease = false
    private var tapCount = 0
    private var pendingCommit: DispatchWorkItem?

    /// Every tap in a sequence has to be quick: a real dictation is a hold, and
    /// holding must never be mistaken for tapping.
    private let tapWindow: TimeInterval = 0.38
    private var monitors: [Any] = []
    private let escKeyCode: UInt16 = 53

    func start() {
        let flagsHandler: (NSEvent) -> Void = { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        let keyHandler: (NSEvent) -> Void = { [weak self] event in
            guard let self, self.isHeld, event.keyCode == self.escKeyCode else { return }
            self.isHeld = false
            self.onCancel?()
        }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flagsHandler) {
            monitors.append(m)
        }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            flagsHandler(event)
            return event
        } as Any)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keyHandler) {
            monitors.append(m)
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let choice = Settings.hotkey
        guard event.keyCode == choice.keyCode else { return }

        // Prefer the device-specific bit so the correct physical key is tracked.
        let pressed: Bool
        if let mask = choice.deviceMask {
            pressed = (event.modifierFlags.rawValue & mask) != 0
        } else {
            pressed = event.modifierFlags.contains(choice.flag)
        }

        if pressed && !isHeld {
            isHeld = true
            pressedAt = Date()

            // A press arriving hard on the heels of a short one continues a tap
            // sequence rather than starting a dictation.
            if let released = lastReleasedAt, Date().timeIntervalSince(released) < tapWindow {
                pendingCommit?.cancel()
                pendingCommit = nil
                suppressNextRelease = true
                tapCount += 1

                // The first tap already started a dictation; cancel it once.
                if tapCount == 2 { onCancel?() }
                return
            }

            tapCount = 1
            onKeyDown?(mode(for: event))
            return
        }

        guard !pressed && isHeld else { return }
        isHeld = false

        let wasShort = pressedAt.map { Date().timeIntervalSince($0) < tapWindow } ?? false
        pressedAt = nil

        if suppressNextRelease {
            suppressNextRelease = false
            lastReleasedAt = Date()
            // The window is measured from the RELEASE, not the press: a person
            // triple-tapping needs time to lift the key and press it again, and
            // measuring from the press left almost none of it.
            scheduleCommit()
            return
        }

        if wasShort {
            lastReleasedAt = Date()
        } else {
            lastReleasedAt = nil
            tapCount = 0
        }

        onKeyUp?()
    }

    /// Waits out the window, then acts on however many taps arrived.
    private func scheduleCommit() {
        pendingCommit?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingCommit = nil
            let count = self.tapCount
            self.tapCount = 0
            self.lastReleasedAt = nil

            if count >= 3 {
                self.onTripleTap?()
            } else if count == 2 {
                self.onDoubleTap?()
            }
        }
        pendingCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + tapWindow, execute: work)
    }

    /// Reads co-held modifiers from the same key-down event. 0x20 is the
    /// device-specific bit for the left Option key.
    private func mode(for event: NSEvent) -> DictationMode {
        let flags = event.modifierFlags
        if flags.contains(.shift) { return .cleanup }
        let leftOptionHeld = (flags.rawValue & 0x20) != 0
        if leftOptionHeld && Settings.hotkey.keyCode != 58 { return .quickNote }
        return .normal
    }
}

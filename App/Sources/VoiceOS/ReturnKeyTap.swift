import AppKit
import Carbon.HIToolbox

/// Lets a plain Return end a hands-free dictation.
///
/// Saying "stop" and waiting out the silence is the right way to end a
/// dictation with no hands. At the keyboard it is slow: the key is right there.
/// So once something has been said into the open microphone, the next Return is
/// taken away from the app in front and ends the dictation instead. The words
/// land where the cursor is, and the Return after that is an ordinary one that
/// sends them.
///
/// Built on a system hot key rather than an event tap. A tap that can hold a
/// key back counts as Input Monitoring to macOS, a separate permission this app
/// does not have and should not need; a hot key needs none. The cost is that a
/// hot key takes every Return while it is registered, so it is registered only
/// in the moments a Return means something here, and one that turns out not to
/// be ours is typed straight back out.
final class ReturnKeyTap {
    static let shared = ReturnKeyTap()

    private static let signature = OSType(0x56525431)  // 'VRT1'
    private static let keys = [kVK_Return, kVK_ANSI_KeypadEnter]

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    private init() {}

    var isArmed: Bool { !refs.isEmpty }

    func setArmed(_ wanted: Bool) {
        guard wanted != isArmed else { return }
        if wanted { register() } else { unregister() }
    }

    private func register() {
        installHandler()
        for (index, code) in Self.keys.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
            let status = RegisterEventHotKey(UInt32(code), 0, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
            } else {
                NSLog("VoiceOS: Return hot key could not be registered (code \(code), status \(status))")
            }
        }
    }

    private func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
    }

    /// Installed on first use, after the speaking shortcuts' handler, so this
    /// one is asked first. A hot key that is not ours is passed on to them.
    private func installHandler() {
        guard handler == nil else { return }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard hotKeyID.signature == ReturnKeyTap.signature else { return OSStatus(eventNotHandledErr) }

            let code = ReturnKeyTap.keys[Int(hotKeyID.id) - 1]
            DispatchQueue.main.async { ReturnKeyTap.shared.pressed(code) }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, &handler)
    }

    private func pressed(_ code: Int) {
        let conversation = ConversationController.shared

        if conversation.canFinishByKey {
            conversation.finishByKey()
            return
        }

        // Not one to keep. In review the words are already on screen and this
        // Return sends them, so the microphone waiting to hear "send" closes.
        if conversation.isReviewing { conversation.closeAfterManualSend() }

        // Off first, or the Return typed back out would land here again.
        unregister()
        Self.type(code)
        // And back on, once that Return has gone through, if it is still wanted.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            ConversationController.shared.refreshReturnKey()
        }
    }

    private static func type(_ code: Int) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(code)
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)?.post(tap: .cghidEventTap)
    }
}

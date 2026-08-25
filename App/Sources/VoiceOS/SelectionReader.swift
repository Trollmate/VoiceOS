import AppKit
import Carbon.HIToolbox

/// Grabs the text selected in whatever app is frontmost.
///
/// macOS offers no way to read another app's selection directly, so this does
/// what every "read selection" tool does: synthesizes Cmd+C, takes what lands
/// on the pasteboard, then puts the old pasteboard back. The mirror image of
/// TextInserter, which synthesizes Cmd+V.
enum SelectionReader {

    /// Calls back on the main queue with the selected text, or nil if nothing
    /// new arrived on the pasteboard.
    static func copySelection(completion: @escaping (String?) -> Void) {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount

        let saved: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }

        postCmdC()

        // The copy lands asynchronously in the other app, so wait a beat, then
        // poll briefly rather than guessing one delay that suits every app.
        waitForChange(from: before, attempts: 12) { changed in
            let text = changed ? pasteboard.string(forType: .string) : nil

            // Put the user's clipboard back the way it was — reading a
            // selection should not cost them what they had copied.
            if changed {
                pasteboard.clearContents()
                if !saved.isEmpty { pasteboard.writeObjects(saved) }
            }

            completion(text)
        }
    }

    private static func waitForChange(from before: Int, attempts: Int,
                                      completion: @escaping (Bool) -> Void) {
        guard attempts > 0 else {
            completion(false)
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            if NSPasteboard.general.changeCount != before {
                completion(true)
            } else {
                waitForChange(from: before, attempts: attempts - 1, completion: completion)
            }
        }
    }

    private static func postCmdC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cKey = CGKeyCode(kVK_ANSI_C)

        let down = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false)
        up?.flags = .maskCommand

        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

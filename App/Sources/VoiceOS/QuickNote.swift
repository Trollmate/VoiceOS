import Foundation

/// Creates a new Apple Note with the dictated text and brings Notes forward.
/// The text is passed as a script argument so quotes/newlines can't break the
/// AppleScript. Notes uses the first line as the note title.
enum QuickNote {
    static func create(_ text: String) {
        let html = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")

        let script = """
        on run argv
            tell application "Notes"
                make new note with properties {body:(item 1 of argv)}
                activate
            end tell
        end run
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, html]
        do {
            try process.run()
        } catch {
            NSLog("VoiceOS quick-note error: \(error.localizedDescription)")
        }
    }
}

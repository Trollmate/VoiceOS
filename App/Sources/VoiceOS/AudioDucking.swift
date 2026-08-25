import Foundation

/// Quiets music while the dashboard is speaking.
///
/// The daemon does the same for lines it plays itself. Both go through
/// AppleScript to the players, because macOS offers no way to lower another
/// app's volume — and lowering the system volume would quiet the speech too.
enum AudioDucking {
    private static let players = ["Spotify", "Music"]
    private static var restoreState: [String: Int] = [:]
    private static var pausedApps: [String] = []
    private static let queue = DispatchQueue(label: "voiceos.ducking")

    static func duck(level: Int, pause: Bool) {
        queue.async {
            for app in players {
                guard isRunning(app), isPlaying(app) else { continue }

                if pause {
                    _ = run("tell application \"\(app)\" to pause")
                    pausedApps.append(app)
                    continue
                }

                guard let current = Int(run("tell application \"\(app)\" to sound volume") ?? ""),
                      current > level
                else { continue }

                restoreState[app] = current
                _ = run("tell application \"\(app)\" to set sound volume to \(level)")
            }
        }
    }

    static func restore() {
        queue.async {
            for (app, volume) in restoreState {
                _ = run("tell application \"\(app)\" to set sound volume to \(volume)")
            }
            for app in pausedApps {
                _ = run("tell application \"\(app)\" to play")
            }
            restoreState = [:]
            pausedApps = []
        }
    }

    // MARK: - AppleScript

    private static func isRunning(_ app: String) -> Bool {
        run("tell application \"System Events\" to (name of processes) contains \"\(app)\"") == "true"
    }

    private static func isPlaying(_ app: String) -> Bool {
        run("tell application \"\(app)\" to player state as string") == "playing"
    }

    @discardableResult
    private static func run(_ script: String) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do { try task.run() } catch { return nil }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

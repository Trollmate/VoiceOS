import Foundation

/// Talks to the VoiceClaude tool that lives beside VoiceOS.
///
/// VoiceClaude stays a Python program: it owns the Kokoro model and the
/// resident daemon. VoiceOS only drives it, over the unix socket the daemon
/// already listens on and the plain files it already writes. Nothing here
/// reimplements synthesis, so the two halves cannot drift apart.
enum VoiceClaude {

    // MARK: - Locations

    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// The VoiceClaude checkout. Overridable so a moved repo does not need a rebuild.
    static var root: URL {
        if let custom = UserDefaults.standard.string(forKey: "voiceClaudeRoot"), !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return home.appendingPathComponent("Documents/Claude/VoiceClaude")
    }

    static var socketPath: String { home.appendingPathComponent(".voice-claude.sock").path }
    static var historyPath: String { home.appendingPathComponent(".voice-claude-history.jsonl").path }
    /// Mute is the presence of a file, so it survives restarts of both apps.
    static var mutePath: String { home.appendingPathComponent(".voice-claude-off").path }

    static var voiceScript: URL { root.appendingPathComponent("voice") }
    static var python: URL { root.appendingPathComponent(".venv/bin/python") }

    /// False when VoiceClaude is not installed where we expect it.
    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: voiceScript.path)
    }

    // MARK: - Socket

    /// Sends one JSON message to the daemon. Returns false when no daemon is up.
    @discardableResult
    static func send(_ message: [String: Any]) -> Bool {
        request(message, timeoutSeconds: 2) != nil
    }

    /// Sends a message and reads the whole reply. Synthesis can take a while on
    /// a long paste, so the timeout is the caller's to choose.
    static func request(_ message: [String: Any], timeoutSeconds: Int) -> Data? {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard socketPath.utf8.count < capacity else { return nil }

        // Copying the path and connecting are separate steps: Swift forbids
        // borrowing addr again while sun_path is still being written.
        withUnsafeMutablePointer(to: &addr.sun_path) { pathPtr in
            pathPtr.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
                _ = strncpy(dst, socketPath, capacity - 1)
            }
        }

        let connected = withUnsafePointer(to: &addr) { addrPtr in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard connected else { return nil }

        let sent = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.send(fd, base, raw.count, 0)
        }
        guard sent == data.count else { return nil }

        // The daemon answers "ok" for commands and a JSON object for synth, so
        // read until it closes rather than assuming a length.
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let read = recv(fd, &buffer, buffer.count, 0)
            if read > 0 {
                reply.append(contentsOf: buffer[0..<read])
                continue
            }
            break
        }
        return reply.isEmpty ? nil : reply
    }

    /// Renders text to a WAV file without playing it, so the dashboard can own
    /// playback and offer pause, resume and seeking.
    /// Returns nil when no daemon is up or synthesis failed.
    static func synthesize(_ text: String, voice: String? = nil, speed: Double? = nil) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var message: [String: Any] = ["command": "synth", "text": trimmed]
        if let voice { message["voice"] = voice }
        if let speed { message["speed"] = speed }

        // Long pastes are minutes of audio to render; the wait is the point.
        guard let data = request(message, timeoutSeconds: 600),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = object["path"] as? String
        else { return nil }

        return URL(fileURLWithPath: path)
    }

    /// Whether the resident daemon is up and answering.
    static func ping() -> Bool { send(["command": "ping"]) }

    /// Drops the line being spoken and moves to the next queued one.
    @discardableResult
    static func skip() -> Bool { send(["command": "skip"]) }

    /// How many lines are speaking or waiting. Zero when nothing is up.
    static func pendingCount() -> Int {
        guard let data = request(["command": "pending"], timeoutSeconds: 2),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let count = object["pending"] as? Int
        else { return 0 }
        return count
    }

    /// Cuts off whatever is being spoken right now, and empties the queue.
    @discardableResult
    static func stopSpeaking() -> Bool { send(["command": "stop"]) }

    /// Speaks text through the daemon. Falls back to a one-shot run when no
    /// daemon is up, which is slower but never silently does nothing.
    @discardableResult
    static func speak(_ text: String, voice: String? = nil, speed: Double? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var message: [String: Any] = ["text": trimmed]
        if let voice { message["voice"] = voice }
        if let speed { message["speed"] = speed }

        if send(message) { return true }
        return runVoiceScript(["say", trimmed]) != nil
    }

    // MARK: - Daemon lifecycle

    @discardableResult
    static func startDaemon() -> Bool { runVoiceScript(["start"]) != nil }

    @discardableResult
    static func stopDaemon() -> Bool { runVoiceScript(["stop"]) != nil }

    /// Runs the `voice` shell script and returns its output, or nil if it could
    /// not be launched at all.
    @discardableResult
    static func runVoiceScript(_ arguments: [String]) -> String? {
        guard isInstalled else { return nil }

        let task = Process()
        task.executableURL = voiceScript
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do { try task.run() } catch { return nil }

        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Mute

    static var isMuted: Bool {
        get { FileManager.default.fileExists(atPath: mutePath) }
        set {
            if newValue {
                FileManager.default.createFile(atPath: mutePath, contents: Data())
            } else {
                try? FileManager.default.removeItem(atPath: mutePath)
            }
        }
    }
}

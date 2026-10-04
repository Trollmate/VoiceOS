import SwiftUI

// MARK: - Status

/// Polls VoiceClaude's state. Everything it reads is a file or a socket the
/// tool already maintains, so there is no state to keep in sync — only to show.
final class VoiceClaudeStatus: ObservableObject {
    static let shared = VoiceClaudeStatus()

    @Published var installed = false
    @Published var daemonRunning = false
    @Published var muted = false
    @Published var spokenLines = 0
    @Published var pending = 0

    private var timer: Timer?
    private var watchers = 0

    /// Panes call this while visible. Polling stops when the last one leaves so
    /// a closed dashboard costs nothing.
    func beginWatching() {
        watchers += 1
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func endWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let installed = VoiceClaude.isInstalled
        let muted = VoiceClaude.isMuted

        // The socket touch is cheap but not instant, so it stays off the main thread.
        DispatchQueue.global(qos: .utility).async {
            let running = installed && VoiceClaude.ping()
            let lines = VoiceClaudeHistoryStore.shared.countLines()
            let waiting = running ? VoiceClaude.pendingCount() : 0
            DispatchQueue.main.async {
                self.pending = waiting
                self.installed = installed
                self.muted = muted
                self.daemonRunning = running
                self.spokenLines = lines
            }
        }
    }

    func setMuted(_ value: Bool) {
        VoiceClaude.isMuted = value
        muted = value
    }
}

// MARK: - Pane

struct VoiceClaudeView: View {
    @ObservedObject private var status = VoiceClaudeStatus.shared
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("VoiceClaude")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                if status.installed {
                    installedBody
                } else {
                    EmptyHint(icon: "questionmark.folder",
                              title: "VoiceClaude not found",
                              subtitle: "Expected the tool at \(VoiceClaude.root.path).")
                        .padding(.top, 30)
                }

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { status.beginWatching() }
        .onDisappear { status.endWatching() }
    }

    private var installedBody: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                StatCard(icon: status.daemonRunning ? "bolt.fill" : "bolt.slash",
                         tint: status.daemonRunning ? .green : .secondary,
                         value: status.daemonRunning ? "Ready" : "Cold",
                         label: "Speech Engine")
                StatCard(icon: status.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                         tint: status.muted ? .orange : .blue,
                         value: status.muted ? "Muted" : "On",
                         label: "Spoken Replies")
                StatCard(icon: status.pending > 0 ? "list.bullet.rectangle.fill" : "text.bubble.fill",
                         tint: .purple,
                         value: status.pending > 0 ? "\(status.pending)" : "\(status.spokenLines)",
                         label: status.pending > 0 ? "Waiting to Speak" : "Lines Spoken")
            }

            VStack(alignment: .leading, spacing: 0) {
                Text("Controls")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)

                VStack(spacing: 0) {
                    ControlRow(
                        icon: "speaker.slash",
                        title: "Mute spoken replies",
                        subtitle: "Claude Code keeps working; it just stops talking."
                    ) {
                        Toggle("", isOn: Binding(
                            get: { status.muted },
                            set: { status.setMuted($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }

                    Divider().padding(.leading, 14)

                    ControlRow(
                        icon: "bolt",
                        title: "Resident model",
                        subtitle: status.daemonRunning
                            ? "Loaded, so speech starts immediately."
                            : "Not loaded. The first line will be slow to start."
                    ) {
                        Button(status.daemonRunning ? "Stop" : "Start") {
                            toggleDaemon()
                        }
                        .disabled(busy)
                    }

                    Divider().padding(.leading, 14)

                    ControlRow(
                        icon: "forward.end",
                        title: "Skip this line",
                        subtitle: status.pending > 1
                            ? "\(status.pending - 1) more waiting behind it."
                            : "Moves on to the next queued line, if there is one."
                    ) {
                        Button("Skip") { VoiceClaude.skip() }
                            .disabled(!status.daemonRunning)
                    }

                    Divider().padding(.leading, 14)

                    ControlRow(
                        icon: "stop.circle",
                        title: "Stop speaking",
                        subtitle: "Cuts off the current line and empties the queue."
                    ) {
                        Button("Stop") { VoiceClaude.stopSpeaking() }
                            .disabled(!status.daemonRunning)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            }
        }
    }

    private func toggleDaemon() {
        busy = true
        let shouldStop = status.daemonRunning
        DispatchQueue.global(qos: .userInitiated).async {
            if shouldStop { VoiceClaude.stopDaemon() } else { VoiceClaude.startDaemon() }
            // Loading the model takes a moment; refresh once it has had time.
            Thread.sleep(forTimeInterval: shouldStop ? 0.4 : 2.5)
            DispatchQueue.main.async {
                busy = false
                status.refresh()
            }
        }
    }
}

/// One labelled row with a control on the right. Shared by every VoiceClaude pane.
struct ControlRow<Accessory: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()
            accessory()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

import SwiftUI
import AppKit

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject private var store = HistoryStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Overview")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                HStack(spacing: 16) {
                    StatCard(icon: "waveform", tint: .blue,
                             value: store.totalDictations.formatted(), label: "Dictations")
                    StatCard(icon: "text.word.spacing", tint: .purple,
                             value: store.totalWords.formatted(), label: "Words")
                    StatCard(icon: "clock.badge.checkmark", tint: .green,
                             value: formatDuration(store.timeSavedSeconds), label: "Time Saved")
                }

                if !store.appUsage.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Most Used Apps")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 10)

                        VStack(spacing: 0) {
                            ForEach(Array(store.appUsage.prefix(6).enumerated()), id: \.element.app) { index, item in
                                AppUsageRow(app: item.app, count: item.count, max: store.appUsage.first?.count ?? 1)
                                if index < min(store.appUsage.count, 6) - 1 { Divider().padding(.leading, 14) }
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                    }
                } else {
                    EmptyHint(icon: "waveform.slash",
                              title: "No dictations yet",
                              subtitle: "Hold \(Settings.hotkey.label) anywhere and start speaking.")
                        .padding(.top, 30)
                }

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct StatCard: View {
    let icon: String
    let tint: Color
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(colors: [tint, tint.opacity(0.7)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.05)))
    }
}

struct AppUsageRow: View {
    let app: String
    let count: Int
    let max: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(app)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer()
            GeometryReader { geo in
                Capsule()
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.accentColor)
                            .frame(width: geo.size.width * CGFloat(count) / CGFloat(Swift.max(max, 1)))
                    }
            }
            .frame(width: 110, height: 6)
            // Grouped, and never wrapped: a four-figure count broke over two
            // lines inside the old fixed 28-point column.
            Text(count, format: .number)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - History

struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared
    @State private var query = ""

    private var filtered: [DictationEntry] {
        guard !query.isEmpty else { return store.entries }
        return store.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History")
                    .font(.system(size: 26, weight: .bold))
                Spacer()
                if !store.entries.isEmpty {
                    Button(role: .destructive) { store.clear() } label: {
                        Label("Clear All", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 30)
            .padding(.bottom, 16)

            if store.entries.isEmpty {
                Spacer()
                EmptyHint(icon: "clock.badge.questionmark",
                          title: "No history yet",
                          subtitle: "Your dictations will show up here.")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filtered) { entry in
                            HistoryRow(entry: entry) { store.delete(entry) }
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.bottom, 30)
                }
                .searchable(text: $query, placement: .toolbar, prompt: "Search dictations")
            }
        }
    }
}

struct HistoryRow: View {
    let entry: DictationEntry
    let onDelete: () -> Void
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.text)
                .font(.system(size: 13.5))
                .foregroundStyle(.primary)
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Badge(icon: "app.badge", text: entry.appName)
                Badge(icon: "text.word.spacing", text: "\(entry.wordCount) words")
                Spacer()
                if hovering {
                    Button { copy() } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(copied ? .green : .secondary)
                    Button { onDelete() } label: {
                        Image(systemName: "trash").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(hovering ? 0.1 : 0.04)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

struct Badge: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9))
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject private var prefs = Prefs.shared
    @State private var hotkey = Settings.hotkey
    @State private var language = Settings.language
    @State private var micUID = Prefs.shared.selectedMicUID
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var microphones: [AudioInputDevice] = []

    private let languages: [(String, String)] = AppDelegate.languages

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Settings")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                SettingsGroup(title: "Dictation") {
                    SettingsRow(label: "Push-to-talk key",
                                caption: "Hold this key anywhere to dictate. Release to insert.") {
                        Picker("", selection: $hotkey) {
                            ForEach(HotkeyChoice.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        .onChange(of: hotkey) { Settings.hotkey = $0 }
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Language",
                                caption: "English and German only. Auto-detect works well; pick one to force it.") {
                        Picker("", selection: $language) {
                            ForEach(languages, id: \.1) { Text($0.0).tag($0.1) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        .onChange(of: language) { Settings.language = $0 }
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Open the mic when Claude asks",
                                caption: "When a spoken reply ends in a question, the microphone opens on its own. Say “stop” to put your words on screen, then “send”. If nothing is said within ten seconds it closes again.") {
                        Toggle("", isOn: $prefs.autoOpenOnQuestion)
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Return ends a hands-free dictation",
                                caption: "Once you have said something, the first Return stops the microphone and types your words instead of reaching the app. The next Return sends them. A short tap of the push-to-talk key does the same. Conversation mode is left alone.") {
                        Toggle("", isOn: $prefs.returnEndsDictation)
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Answer Claude in Claude",
                                caption: "When the microphone opened because Claude asked something, your answer is typed into the Claude app even if another window is in front. It is left as a draft for you to send.") {
                        Toggle("", isOn: $prefs.answerInClaude)
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Short dictations stay plain",
                                caption: "One or two words get no capital and no full stop, so they drop into a sentence as-is. Longer dictations are untouched, and \"?\" or \"!\" always survive.") {
                        Toggle("", isOn: $prefs.plainShortFragments)
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Microphone",
                                caption: "Input device used for dictation.") {
                        Picker("", selection: $micUID) {
                            Text("System Default").tag("")
                            ForEach(microphones) { Text($0.name).tag($0.uid) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        .onChange(of: micUID) { prefs.selectedMicUID = $0 }
                    }
                }

                SettingsGroup(title: "Calls") {
                    SettingsRow(label: "Keep call audio",
                                caption: "Off: recordings are deleted once the transcript exists, and only text is kept. On: both WAV tracks stay in Application Support → VoiceOS → Recordings.") {
                        Toggle("", isOn: $prefs.keepCallAudio)
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Recordings folder",
                                caption: "Where kept call audio lives, one folder per call.") {
                        Button("Show in Finder") {
                            NSWorkspace.shared.open(CallStore.recordingsRoot)
                        }
                    }
                }

                SettingsGroup(title: "General") {
                    SettingsRow(label: "Open at login",
                                caption: "Start VoiceOS automatically when you log in.") {
                        Toggle("", isOn: $launchAtLogin)
                            .labelsHidden().toggleStyle(.switch)
                            .onChange(of: launchAtLogin) { LoginItem.set($0) }
                    }
                }

                SettingsGroup(title: "Permissions") {
                    SettingsRow(label: "Accessibility",
                                caption: "Required for the global key and to insert text.") {
                        Button("Open Settings…") { openAccessibility() }
                    }
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Screen Recording",
                                caption: "Required to capture the other side of a call. Relaunch VoiceOS after granting it.") {
                        Button("Open Settings…") { openScreenRecording() }
                    }
                }

                HStack {
                    Spacer()
                    Text("VoiceOS · on-device transcription with whisper.cpp")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.top, 8)
            }
            .padding(30)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            microphones = AudioDevices.inputDevices()
            launchAtLogin = LoginItem.isEnabled
            // If the saved mic vanished, fall back to system default in the UI.
            if !micUID.isEmpty, !microphones.contains(where: { $0.uid == micUID }) {
                micUID = ""
            }
        }
    }

    private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openScreenRecording() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.05)))
        }
    }
}

struct SettingsRow<Trailing: View>: View {
    let label: String
    let caption: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13, weight: .medium))
                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Shared

struct EmptyHint: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

func formatDuration(_ seconds: TimeInterval) -> String {
    if seconds < 60 { return "\(Int(seconds))s" }
    if seconds < 3600 { return "\(Int(seconds / 60))m" }
    let h = Int(seconds / 3600)
    let m = Int((seconds.truncatingRemainder(dividingBy: 3600)) / 60)
    return m > 0 ? "\(h)h \(m)m" : "\(h)h"
}

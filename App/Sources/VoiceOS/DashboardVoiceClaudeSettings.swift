import SwiftUI
import AppKit

/// Settings for the speaking half of VoiceOS: which voice reads which language,
/// how fast, and which keys trigger it.
struct VoiceClaudeSettingsView: View {
    @ObservedObject fileprivate var settings = VoiceClaudeSettingsStore.shared
    @ObservedObject fileprivate var shortcuts = VoiceClaudeShortcuts.shared
    @ObservedObject private var status = VoiceClaudeStatus.shared
    @State fileprivate var importedCount: Int?
    @AppStorage("micWarmSeconds") private var micWarmSeconds = 0.0

    /// Says plainly what the cost is, since it is a privacy trade, not a tweak.
    private var warmCaption: String {
        micWarmSeconds == 0
            ? "Off: the mic is released the moment you stop. Each dictation waits about a tenth of a second for the audio engine."
            : "The audio engine stays running after a dictation, so the next one starts instantly. macOS will show the mic as in use during that time, though nothing is recorded."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Speaking Settings")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                if settings.englishVoices.isEmpty && settings.germanVoices.isEmpty {
                    EmptyHint(icon: "bolt.slash",
                              title: "Voices not loaded",
                              subtitle: "Start the speech engine in the Status pane, then come back.")
                        .padding(.vertical, 20)
                }

                voiceSection(
                    title: "English voice",
                    caption: "Kokoro. Used for everything Claude Code says.",
                    options: settings.englishVoices,
                    selection: $settings.englishVoice,
                    speed: $settings.englishSpeed,
                    language: "en"
                )

                voiceSection(
                    title: "German voice",
                    caption: "Piper. Used whenever the text is German — Kokoro has no German voice.",
                    options: settings.germanVoices,
                    selection: $settings.germanVoice,
                    speed: $settings.germanSpeed,
                    language: "de"
                )

                shortcutSection
                skipRulesSection
                pronunciationSection
                duckingSection

                SettingsGroup(title: "Microphone") {
                    SettingsRow(label: "Keep the mic warm",
                                caption: warmCaption) {
                        Picker("", selection: $micWarmSeconds) {
                            Text("Off").tag(0.0)
                            Text("10s").tag(10.0)
                            Text("1 min").tag(60.0)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 180)
                    }
                }

                SettingsGroup(title: "Spoken replies") {
                    SettingsRow(label: "Queue replies",
                                caption: "Off, a new reply cuts off the one being spoken. On, it waits its turn.") {
                        Toggle("", isOn: $settings.queueReplies)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .onChange(of: settings.queueReplies) { _ in settings.save() }
                    }

                    Divider().padding(.leading, 16)

                    SettingsRow(label: "Mute",
                                caption: "Claude Code keeps working; it just stops talking.") {
                        Toggle("", isOn: Binding(get: { status.muted },
                                                 set: { status.setMuted($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }

                Text("Voices live in \(VoiceClaude.root.path)/models. Drop another Piper .onnx in models/piper to add a German voice.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            status.beginWatching()
            settings.refreshVoices()
        }
        .onDisappear {
            status.endWatching()
            settings.save()
        }
    }

    // MARK: - Voices

    @ViewBuilder
    private func voiceSection(title: String, caption: String, options: [VoiceOption],
                              selection: Binding<String>, speed: Binding<Double>,
                              language: String) -> some View {
        SettingsGroup(title: title) {
            SettingsRow(label: "Voice", caption: caption) {
                HStack(spacing: 8) {
                    Picker("", selection: selection) {
                        if options.isEmpty {
                            Text(selection.wrappedValue).tag(selection.wrappedValue)
                        }
                        ForEach(grouped(options), id: \.0) { group, voices in
                            if group.isEmpty {
                                ForEach(voices) { Text($0.label).tag($0.id) }
                            } else {
                                SwiftUI.Section(group) {
                                    ForEach(voices) { Text($0.label).tag($0.id) }
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                    .onChange(of: selection.wrappedValue) { _ in settings.save() }

                    Button {
                        settings.audition(voice: selection.wrappedValue, language: language)
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Hear this voice")
                }
            }

            SettingsRow(label: "Speed",
                        caption: "\(String(format: "%.2f", speed.wrappedValue))× — 1.0 is the voice's natural pace.") {
                Slider(value: speed, in: 0.6...2.0, step: 0.05) { editing in
                    if !editing { settings.save() }
                }
                .frame(width: 250)
            }
        }
    }

    /// Groups by language, keeping the selected voice's group first so the list
    /// does not open on Mandarin when the user speaks English.
    private func grouped(_ options: [VoiceOption]) -> [(String, [VoiceOption])] {
        let groups = Dictionary(grouping: options, by: \.group)
        return groups.keys.sorted { left, right in
            if left == "American English" { return true }
            if right == "American English" { return false }
            return left < right
        }.map { ($0, groups[$0] ?? []) }
    }

    // MARK: - Shortcuts

    private var shortcutSection: some View {
        SettingsGroup(title: "Keyboard shortcuts") {
            ForEach(ShortcutAction.allCases) { action in
                SettingsRow(label: action.title, caption: action.caption) {
                    ShortcutRecorder(action: action)
                }
            }

            SettingsRow(label: "Reset shortcuts",
                        caption: "Puts every shortcut back to its original combination.") {
                Button("Reset") { shortcuts.resetToDefaults() }
            }

            if let problem = shortcuts.lastProblem {
                SettingsRow(label: "Last attempt", caption: problem) { EmptyView() }
            }
        }
    }
}

// MARK: - Skip rules, pronunciations, ducking

extension VoiceClaudeSettingsView {

    var skipRulesSection: some View {
        SettingsGroup(title: "Skip rules") {
            SettingsRow(label: "What not to read",
                        caption: "Matches are dropped before speaking. A code block read aloud is noise.") {
                EmptyView()
            }

            ForEach($settings.skipRules) { $rule in
                Divider().padding(.leading, 16)
                HStack(spacing: 10) {
                    Toggle("", isOn: $rule.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .onChange(of: rule.enabled) { _ in settings.save() }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.label).font(.system(size: 13, weight: .medium))
                        Text(rule.pattern)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        settings.skipRules.removeAll { $0.id == rule.id }
                        settings.save()
                    } label: {
                        Image(systemName: "trash").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
            }

            Divider().padding(.leading, 16)
            SettingsRow(label: "Add a rule",
                        caption: "Any regular expression. A broken one is ignored, not fatal.") {
                Button("Add") {
                    settings.skipRules.append(
                        SkipRule(label: "New rule", pattern: "", enabled: false))
                    settings.save()
                }
            }
        }
    }

    var pronunciationSection: some View {
        SettingsGroup(title: "Pronunciation") {
            SettingsRow(label: "Say it differently",
                        caption: "Whole-word replacements applied before speaking. Mostly for names.") {
                Button("Import from Vocabulary") {
                    let added = settings.importFromVocabulary()
                    importedCount = added
                }
            }

            if let importedCount {
                SettingsRow(label: "Imported",
                            caption: importedCount == 0
                                ? "Nothing new in the dictation dictionary."
                                : "\(importedCount) added from the dictation dictionary.") {
                    EmptyView()
                }
            }

            ForEach($settings.pronunciations) { $entry in
                Divider().padding(.leading, 16)
                HStack(spacing: 8) {
                    TextField("Word", text: $entry.from)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("Spoken as", text: $entry.to)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)

                    Spacer()

                    Button {
                        settings.pronunciations.removeAll { $0.id == entry.id }
                        settings.save()
                    } label: {
                        Image(systemName: "trash").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .onSubmit { settings.save() }
            }

            Divider().padding(.leading, 16)
            SettingsRow(label: "Add a word", caption: "Case-insensitive, whole words only.") {
                Button("Add") {
                    settings.pronunciations.append(Pronunciation(from: "", to: "", regex: false))
                }
            }
        }
    }

    var duckingSection: some View {
        SettingsGroup(title: "Music while speaking") {
            SettingsRow(label: "Quiet the music",
                        caption: "Lowers Spotify and Music while a line is spoken, then puts them back.") {
                Toggle("", isOn: $settings.duckEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .onChange(of: settings.duckEnabled) { _ in settings.save() }
            }

            if settings.duckEnabled {
                Divider().padding(.leading, 16)
                SettingsRow(label: "Pause instead of lowering",
                            caption: "Stops playback entirely rather than turning it down.") {
                    Toggle("", isOn: $settings.duckPause)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .onChange(of: settings.duckPause) { _ in settings.save() }
                }

                if !settings.duckPause {
                    Divider().padding(.leading, 16)
                    SettingsRow(label: "Lower to",
                                caption: "\(settings.duckLevel)% of full volume.") {
                        Slider(value: Binding(
                            get: { Double(settings.duckLevel) },
                            set: { settings.duckLevel = Int($0) }
                        ), in: 0...80, step: 5) { editing in
                            if !editing { settings.save() }
                        }
                        .frame(width: 200)
                    }
                }
            }
        }
    }
}

// MARK: - Recorder

/// Click, press a combination, done. Escape cancels, Delete clears the binding.
struct ShortcutRecorder: View {
    let action: ShortcutAction

    @ObservedObject private var shortcuts = VoiceClaudeShortcuts.shared
    @State private var recording = false
    @State private var monitor: Any?
    @State private var conflict: String?

    var body: some View {
        HStack(spacing: 8) {
            if let conflict {
                Text(conflict)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }

            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Press keys…" : (shortcuts.bindings[action]?.label ?? "Not set"))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 96)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)

            Button {
                shortcuts.set(nil, for: action)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(shortcuts.bindings[action] == nil)
            .help("Clear this shortcut")
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        conflict = nil

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape alone backs out rather than being recorded.
            if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                stop()
                return nil
            }

            guard let shortcut = Shortcut(event: event) else {
                conflict = "Needs a modifier"
                return nil
            }

            if let taken = shortcuts.conflict(for: shortcut, excluding: action) {
                conflict = "Used by \(taken.title.lowercased())"
                return nil
            }

            shortcuts.set(shortcut, for: action)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

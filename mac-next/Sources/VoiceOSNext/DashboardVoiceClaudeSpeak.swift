import SwiftUI
import AppKit

/// Paste text, hear it read, with a transport that can pause and seek.
/// Which engine speaks the text. Auto is the sensible default: the German
/// model only exists because Kokoro has no German voice at all.
enum SpeechLanguage: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case english = "English"
    case german = "Deutsch"

    var id: String { rawValue }

    /// nil lets the daemon decide from the text itself.
    var code: String? {
        switch self {
        case .auto: return nil
        case .english: return "en"
        case .german: return "de"
        }
    }

    static func label(forCode code: String?) -> String {
        switch code {
        case "de": return "Deutsch · Piper"
        case "en": return "English · Kokoro"
        default: return ""
        }
    }
}

struct VoiceClaudeSpeakView: View {
    @ObservedObject private var player = VoiceClaudePlayer.shared
    @State private var text = ""
    @AppStorage("voiceClaudeSpeakLanguage") private var languageChoice = SpeechLanguage.auto.rawValue
    @AppStorage("voiceClaudeSpeakClean") private var cleanText = true
    @FocusState private var editorFocused: Bool

    private var language: SpeechLanguage {
        SpeechLanguage(rawValue: languageChoice) ?? .auto
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Speak Text")
                    .font(.system(size: 26, weight: .bold))
                Spacer()

                Picker("", selection: $languageChoice) {
                    ForEach(SpeechLanguage.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                Button { pasteFromClipboard() } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .keyboardShortcut("v", modifiers: .command)
                .help("Paste the clipboard into the box")

                Button { text = "" } label: {
                    Label("Clear", systemImage: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(text.isEmpty)
            }

            editor

            if case .failed(let message) = player.state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Toggle("Apply skip rules", isOn: $cleanText)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Text("Off reads code, paths and links exactly as written.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            TransportBar(text: text, language: language, clean: cleanText)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Focused on arrival so the ordinary editing keys work without a click.
        .onAppear { editorFocused = true }
    }

    /// Adds the clipboard rather than replacing what is already there, so the
    /// shortcut cannot wipe out something half-written.
    private func pasteFromClipboard() {
        guard let clip = NSPasteboard.general.string(forType: .string),
              !clip.isEmpty else { return }

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = clip
        } else {
            text += (text.hasSuffix("\n") ? "" : "\n\n") + clip
        }
        editorFocused = true
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .focused($editorFocused)
                .font(.system(size: 13.5))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 150, maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))

            if text.isEmpty {
                Text("Paste or type anything you want read aloud.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 18)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Transport

struct TransportBar: View {
    let text: String
    let language: SpeechLanguage
    let clean: Bool
    @ObservedObject private var player = VoiceClaudePlayer.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Button { start() } label: {
                    Label(player.hasAudio ? "Read Again" : "Read Aloud", systemImage: "play.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || player.state == .rendering)

                if player.state == .rendering {
                    ProgressView().controlSize(.small)
                    Text("Rendering…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else if let spoken = player.spokenLanguage, player.hasAudio {
                    Text(SpeechLanguage.label(forCode: spoken))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if player.hasAudio {
                    Button { player.skip(by: -10) } label: {
                        Image(systemName: "gobackward.10")
                    }
                    .buttonStyle(.borderless)

                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.space, modifiers: [])

                    Button { player.skip(by: 10) } label: {
                        Image(systemName: "goforward.10")
                    }
                    .buttonStyle(.borderless)

                    Button { player.stop() } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
            }

            if player.hasAudio {
                Scrubber()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    Text(Self.clock(player.position))
                    Spacer()
                    Text(Self.clock(player.duration))
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func start() {
        player.speak(text, language: language.code, clean: clean)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Waveform doubling as the seek bar: click or drag anywhere to jump there.
///
/// Drawn in a Canvas rather than laid out as a stack of bars. A stack rounds
/// each bar's width, and the rounding accumulated until the bars covered only
/// part of the track while the progress mask still used the full width — so the
/// playhead reached the end while the audio was halfway through.
struct Scrubber: View {
    @ObservedObject private var player = VoiceClaudePlayer.shared

    var body: some View {
        GeometryReader { geo in
            let fraction = player.duration > 0 ? player.position / player.duration : 0
            let played = Color.accentColor
            let unplayed = Color.secondary.opacity(0.3)

            Canvas { context, size in
                let bars = player.waveform
                guard !bars.isEmpty else { return }

                let slot = size.width / CGFloat(bars.count)
                let barWidth = max(1, slot * 0.62)
                let playhead = size.width * fraction

                for (index, peak) in bars.enumerated() {
                    let height = max(2, CGFloat(peak) * size.height)
                    let x = CGFloat(index) * slot + (slot - barWidth) / 2
                    let rect = CGRect(x: x, y: (size.height - height) / 2,
                                      width: barWidth, height: height)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                        with: .color(rect.midX <= playhead ? played : unplayed)
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    let ratio = min(max(0, value.location.x / geo.size.width), 1)
                    player.seek(to: ratio * player.duration)
                }
            )
        }
        .frame(minHeight: 90)
    }
}

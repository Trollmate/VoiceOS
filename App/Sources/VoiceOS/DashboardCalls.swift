import SwiftUI
import AppKit

/// Record a 1:1 call, transcribe both sides, label who said what.
struct CallsView: View {
    @ObservedObject private var recorder = CallRecorder.shared
    @ObservedObject private var store = CallStore.shared
    @State private var expanded: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Calls")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                Text("Records your mic and the Mac's output as two tracks, so every line is labelled by who actually said it.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)

                recorderCard

                if case .failed(let message) = recorder.phase {
                    errorRow(message)
                }

                if !store.calls.isEmpty {
                    Text("Past calls")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.top, 6)

                    VStack(spacing: 8) {
                        ForEach(store.calls) { call in
                            CallRow(call: call,
                                    isExpanded: expanded == call.id,
                                    toggleExpanded: { expanded = expanded == call.id ? nil : call.id })
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Recorder

    private var recorderCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                Button {
                    Task {
                        if recorder.isRecording { await recorder.stop() } else { await recorder.start() }
                    }
                } label: {
                    Label(buttonTitle, systemImage: recorder.isRecording ? "stop.fill" : "phone.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(minWidth: 150)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(recorder.isRecording ? .red : .accentColor)
                .disabled(isTranscribing)

                if recorder.isRecording {
                    Text(CallTranscript.timestamp(recorder.elapsed))
                        .font(.system(size: 22, weight: .semibold, design: .monospaced))
                        .contentTransition(.numericText())

                    Button("Discard") { Task { await recorder.cancel() } }
                        .controlSize(.small)
                }

                if isTranscribing {
                    ProgressView().controlSize(.small)
                    Text(transcribingLabel)
                        .font(.system(size: 12.5, weight: .medium))
                }

                Spacer()
            }

            if recorder.isRecording {
                VStack(spacing: 9) {
                    levelRow("You", level: recorder.micLevel, tint: .accentColor)
                    levelRow("Them", level: recorder.systemLevel, tint: .green)
                }
                if let warning = recorder.warning {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text(warning)
                            .font(.system(size: 11))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                } else {
                    Text("Both meters should move. If \"Them\" stays flat, the call audio isn't reaching the Mac's output.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var buttonTitle: String {
        if recorder.isRecording { return "Stop & Transcribe" }
        return isTranscribing ? "Working…" : "Start Recording Call"
    }

    private var isTranscribing: Bool {
        if case .transcribing = recorder.phase { return true }
        return false
    }

    private var transcribingLabel: String {
        if case .transcribing(let message) = recorder.phase { return message }
        return ""
    }

    /// Log-scaled so normal speech fills a useful part of the bar.
    private func levelRow(_ label: String, level: Float, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: geo.size.width * CGFloat(normalized(level)))
                }
            }
            .frame(height: 6)
            .animation(.linear(duration: 0.08), value: level)
        }
    }

    private func normalized(_ rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10f(rms)                 // ~-60 dB silence, ~-10 dB loud
        return min(1, max(0, (db + 60) / 50))
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.1)))
    }
}

/// One past call. Title is editable in place — a call is only useful later if
/// you can name it after what it was actually about.
private struct CallRow: View {
    let call: CallEntry
    let isExpanded: Bool
    let toggleExpanded: () -> Void

    @ObservedObject private var store = CallStore.shared
    @State private var isEditing = false
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                if isEditing {
                    TextField("Call name", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, weight: .semibold))
                        .focused($focused)
                        .onSubmit(commit)
                        .onChange(of: focused) { if !$0 { commit() } }
                } else {
                    Text(call.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if hovering {
                        Button(action: beginEditing) {
                            Image(systemName: "pencil").font(.system(size: 10))
                        }
                        .buttonStyle(.borderless)
                        .help("Rename this call")
                    }
                    Spacer(minLength: 4)
                }

                Text("\(CallTranscript.timestamp(call.duration)) · \(call.wordCount) words")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                if call.audioURL != nil {
                    Image(systemName: "waveform")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .help("Audio kept for this call")
                }

                Button(action: toggleExpanded) {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless)

                Menu {
                    Button("Rename…") { beginEditing() }
                    Button("Copy Transcript") { copy(call.text) }
                    Button("Save as .txt…") { export() }
                    if let audio = call.audioURL {
                        Button("Reveal Audio in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(
                                [audio.appendingPathComponent("mic.wav"),
                                 audio.appendingPathComponent("system.wav")]
                            )
                        }
                    }
                    Divider()
                    Button("Delete", role: .destructive) { store.delete(call) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(12)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(count: 2) { beginEditing() }

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(call.lines) { line in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(line.speaker.rawValue)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(line.speaker == .you ? Color.accentColor : .green)
                                Text(CallTranscript.timestamp(line.start))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(line.text)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))
    }

    private func beginEditing() {
        draft = call.title
        isEditing = true
        DispatchQueue.main.async { focused = true }
    }

    /// Commit once, on Enter or on losing focus — not on every keystroke.
    private func commit() {
        guard isEditing else { return }
        isEditing = false
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != call.title else { return }
        store.rename(call, to: trimmed)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = call.title.replacingOccurrences(of: "/", with: "-") + ".txt"
        if panel.runModal() == .OK, let url = panel.url {
            try? call.text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

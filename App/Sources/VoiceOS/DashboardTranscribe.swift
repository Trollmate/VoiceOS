import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Drag-and-drop a recording; whisper transcribes it; grab the text as a file.
struct TranscribeView: View {
    @State private var isTargeted = false
    @State private var status: Status = .idle
    @State private var fileName: String = ""
    @State private var transcript: String = ""
    @State private var copied = false

    private enum Status: Equatable {
        case idle, working(String), done, failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Transcribe File")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                Text("Drop an audio or video file — whisper transcribes it fully on-device.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)

                dropZone

                if case .working(let name) = status {
                    workingRow(name)
                }
                if case .failed(let message) = status {
                    errorRow(message)
                }
                if status == .done {
                    resultSection
                }

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Drop zone

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(isTargeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.5, dash: [7, 5])
                )

            VStack(spacing: 10) {
                Image(systemName: isWorking ? "waveform" : "arrow.down.doc")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                Text(isTargeted ? "Release to transcribe" : "Drag a file here")
                    .font(.system(size: 14, weight: .semibold))
                Text("mp3 · m4a · wav · aac · mov · mp4")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Button("Choose File…") { chooseFile() }
                    .controlSize(.small)
                    .padding(.top, 2)
            }
            .padding(28)
        }
        .frame(height: 190)
        .animation(.easeOut(duration: 0.15), value: isTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var isWorking: Bool {
        if case .working = status { return true }
        return false
    }

    private var wordCount: Int {
        transcript.split { $0 == " " || $0 == "\n" }.count
    }

    private func workingRow(_ name: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Transcribing \(name)…")
                .font(.system(size: 12.5, weight: .medium))
            Spacer()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func errorRow(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 12.5))
            Spacer()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.1)))
    }

    // MARK: - Result

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(fileName, systemImage: "doc.text")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(wordCount) words")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Text(transcript)
                .font(.system(size: 13.5))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))

            HStack(spacing: 10) {
                Button { copy() } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Button { saveAsTextFile() } label: {
                    Label("Save as .txt…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
        }
    }

    // MARK: - Actions

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            DispatchQueue.main.async { transcribe(url) }
        }
        return true
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .mp3, .wav, .aiff]
        if panel.runModal() == .OK, let url = panel.url {
            transcribe(url)
        }
    }

    private func transcribe(_ url: URL) {
        let name = url.lastPathComponent
        fileName = name
        transcript = ""
        status = .working(name)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let samples = try AudioFileDecoder.decodeToSamples(url: url)
                guard samples.count > 1600 else {
                    throw NSError(domain: "VoiceOS", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "File too short or silent."])
                }
                let wavURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("voiceos-drop-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: wavURL) }
                try WAVWriter.write(samples: samples, to: wavURL)

                let text = try WhisperTranscriber().transcribe(wavURL: wavURL)
                DispatchQueue.main.async {
                    transcript = text.isEmpty ? "(no speech detected)" : text
                    status = .done
                }
            } catch {
                DispatchQueue.main.async { status = .failed(error.localizedDescription) }
            }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }

    private func saveAsTextFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = (fileName as NSString).deletingPathExtension + ".txt"
        if panel.runModal() == .OK, let url = panel.url {
            try? transcript.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

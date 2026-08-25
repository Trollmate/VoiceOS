import SwiftUI
import AppKit

/// Everything VoiceClaude has spoken, newest first, with replay.
struct VoiceClaudeHistoryView: View {
    @ObservedObject private var store = VoiceClaudeHistoryStore.shared
    @State private var query = ""

    private var filtered: [VoiceClaudeLine] {
        guard !query.isEmpty else { return store.lines }
        return store.lines.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Spoken Replies")
                    .font(.system(size: 26, weight: .bold))
                Spacer()
                if !store.lines.isEmpty {
                    Button { VoiceClaude.stopSpeaking() } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)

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

            if store.lines.isEmpty {
                Spacer()
                EmptyHint(icon: "bubble.left.and.text.bubble.right",
                          title: "Nothing spoken yet",
                          subtitle: "Lines Claude Code reads aloud collect here.")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filtered) { line in
                            SpokenLineRow(line: line)
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.bottom, 30)
                }
                .searchable(text: $query, placement: .toolbar, prompt: "Search spoken replies")
            }
        }
        .onAppear { store.reload() }
    }
}

// MARK: - Row

struct SpokenLineRow: View {
    let line: VoiceClaudeLine

    @ObservedObject private var store = VoiceClaudeHistoryStore.shared
    @State private var hovering = false
    @State private var copied = false
    @State private var expanded = false
    @State private var textHeight: CGFloat = 40
    @State private var spokeFromClick = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClickableText(
                text: line.text,
                collapsed: !expanded,
                font: .systemFont(ofSize: 13.5),
                height: $textHeight,
                onCharacterClick: { offset in speak(from: offset) }
            )
            .frame(height: textHeight)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Badge(icon: "clock", text: line.date.formatted(date: .abbreviated, time: .shortened))
                Badge(icon: "text.word.spacing", text: "\(wordCount) words")

                if spokeFromClick {
                    Badge(icon: "text.cursor", text: "Reading from here")
                }

                if isLong {
                    Button { withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() } } label: {
                        Badge(icon: expanded ? "chevron.up" : "chevron.down",
                              text: expanded ? "Less" : "More")
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button { store.replay(line) } label: {
                    Image(systemName: "play.fill").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tint)
                .help("Speak the whole reply again")

                if hovering {
                    Button { copy() } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(copied ? .green : .secondary)

                    Button { store.delete(line) } label: {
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

    private var wordCount: Int {
        line.text.split { $0 == " " || $0 == "\n" }.count
    }

    /// Roughly "longer than the collapsed four lines", so short replies do not
    /// get a More button that does nothing.
    private var isLong: Bool { wordCount > 45 }

    /// Speaks from the sentence the click landed in, through to the end.
    private func speak(from offset: Int) {
        let tail = SentenceIndex.tail(of: line.text, from: offset)
        guard !tail.isEmpty else { return }

        spokeFromClick = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { spokeFromClick = false }
        DispatchQueue.global(qos: .userInitiated).async { VoiceClaude.speak(tail) }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}

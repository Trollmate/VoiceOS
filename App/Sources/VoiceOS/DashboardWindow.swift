import AppKit
import SwiftUI

/// Owns the dashboard window. The app is an accessory (no dock icon), so we
/// activate explicitly to bring the window forward.
final class DashboardWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show() {
        if window == nil { makeWindow() }
        // Become a regular app while a window is open so it fronts reliably and
        // gets a dock icon; revert to accessory when the window closes.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.center()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private func makeWindow() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "VoiceOS"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 720, height: 480)
        win.contentView = NSHostingView(rootView: DashboardView())
        win.delegate = self
        window = win
    }
}

// MARK: - Root

private enum Section: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case history = "History"
    case calls = "Calls"
    case transcribe = "Transcribe File"
    case vocabulary = "Vocabulary"
    case voiceClaude = "Status"
    case spoken = "Spoken Replies"
    case speak = "Speak Text"
    case speakingSettings = "Voice & Keys"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: return "chart.bar.fill"
        case .history: return "clock.fill"
        case .calls: return "phone.fill"
        case .transcribe: return "waveform.and.mic"
        case .vocabulary: return "textformat"
        case .voiceClaude: return "bubble.left.and.text.bubble.right.fill"
        case .spoken: return "quote.bubble.fill"
        case .speak: return "text.bubble.fill"
        case .speakingSettings: return "slider.horizontal.3"
        case .settings: return "gearshape.fill"
        }
    }

    /// Speech in and speech out are separate halves of the same loop, so the
    /// sidebar groups them rather than running one flat list.
    var group: Group {
        switch self {
        case .overview, .history, .calls, .transcribe, .vocabulary: return .listening
        case .voiceClaude, .spoken, .speak, .speakingSettings: return .speaking
        case .settings: return .app
        }
    }

    enum Group: String, CaseIterable, Identifiable {
        case listening = "Listening"
        case speaking = "Speaking"
        case app = ""

        var id: String { rawValue }
        var members: [Section] { Section.allCases.filter { $0.group == self } }
    }
}

struct DashboardView: View {
    @State private var selection: Section = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(Section.Group.allCases) { group in
                    SwiftUI.Section(group.rawValue) {
                        ForEach(group.members) { section in
                            Label {
                                // Without a fixed size the split view proposes a
                                // near-zero width to the label and every entry
                                // collapses to its first letter.
                                Text(section.rawValue)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            } icon: {
                                Image(systemName: section.icon)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .tag(section)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 220, max: 280)
            .safeAreaInset(edge: .top) {
                HStack(spacing: 9) {
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.tint)
                    Text("VoiceOS")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 2)
            }
        } detail: {
            Group {
                switch selection {
                case .overview: OverviewView()
                case .history: HistoryView()
                case .calls: CallsView()
                case .transcribe: TranscribeView()
                case .vocabulary: VocabularyView()
                case .voiceClaude: VoiceClaudeView()
                case .spoken: VoiceClaudeHistoryView()
                case .speak: VoiceClaudeSpeakView()
                case .speakingSettings: VoiceClaudeSettingsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}

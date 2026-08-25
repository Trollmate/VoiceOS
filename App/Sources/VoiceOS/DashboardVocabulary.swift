import SwiftUI

/// Edits the instant text-processing rules: filler removal, smart formatting,
/// the personal dictionary, and snippets. All applied with zero added latency.
struct VocabularyView: View {
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Vocabulary")
                    .font(.system(size: 26, weight: .bold))
                    .padding(.top, 4)

                SettingsGroup(title: "Instant Cleanup") {
                    ToggleRow(label: "Remove filler words",
                              caption: "Strips “um”, “uh”, “you know” as you speak.",
                              isOn: $prefs.removeFillers)
                    Divider().padding(.leading, 16)
                    ToggleRow(label: "Smart formatting",
                              caption: "The master switch for the spoken commands listed below.",
                              isOn: $prefs.smartFormatting)
                    Divider().padding(.leading, 16)
                    ToggleRow(label: "Short dictations stay plain",
                              caption: "One or two words get no capital and no full stop, so they drop into a sentence as-is.",
                              isOn: $prefs.plainShortFragments)
                }

                commandsSection

                SettingsGroup(title: "Output Formatting") {
                    ToggleRow(label: "Lowercase output",
                              caption: "Force all inserted text to lowercase.",
                              isOn: $prefs.lowercaseOutput)
                    Divider().padding(.leading, 16)
                    ToggleRow(label: "Remove punctuation",
                              caption: "Strip . , ! ? ; : from the result.",
                              isOn: $prefs.removePunctuation)
                }

                RuleEditor(
                    title: "Dictionary",
                    hint: "Fix words whisper mishears. Heard → inserted.",
                    fromLabel: "Heard", toLabel: "Replace with",
                    fromPlaceholder: "chat gpt", toPlaceholder: "ChatGPT",
                    rules: $prefs.dictionary
                )

                RuleEditor(
                    title: "Snippets",
                    hint: "Say a short cue, insert a whole block of text.",
                    fromLabel: "Say", toLabel: "Insert",
                    fromPlaceholder: "my email", toPlaceholder: "you@example.com",
                    rules: $prefs.snippets
                )

                Spacer(minLength: 0)
            }
            .padding(30)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension VocabularyView {
    /// The spoken commands, each with its own switch. New commands appear here
    /// automatically — they are registered once in `DictationCommands.all`.
    fileprivate var commandsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("DICTATION COMMANDS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(DictationCommands.all.enumerated()), id: \.element.id) { index, command in
                    CommandRow(command: command, isOn: Binding(
                        get: { prefs.isCommandEnabled(command.id) },
                        set: { prefs.setCommand(command.id, enabled: $0) }
                    ))
                    if index < DictationCommands.all.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .opacity(prefs.smartFormatting ? 1 : 0.45)
            .disabled(!prefs.smartFormatting)

            Text(prefs.smartFormatting
                 ? "Spoken anywhere in a sentence, so a command word said as ordinary prose is still converted — switch off the ones you write more often than you say."
                 : "Smart formatting is off, so none of these are active.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
                .padding(.top, 2)
        }
    }
}

private struct CommandRow: View {
    let command: DictationCommand
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(command.phrase)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                Text(command.effect)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("“\(command.example)”")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct ToggleRow: View {
    let label: String
    let caption: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 13, weight: .medium))
                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct RuleEditor: View {
    let title: String
    let hint: String
    let fromLabel: String
    let toLabel: String
    let fromPlaceholder: String
    let toPlaceholder: String
    @Binding var rules: [Replacement]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    rules.append(Replacement())
                } label: {
                    Label("Add", systemImage: "plus").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 4)

            Text(hint).font(.system(size: 11)).foregroundStyle(.tertiary).padding(.horizontal, 4)

            VStack(spacing: 0) {
                if rules.isEmpty {
                    Text("No rules yet — click Add.")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                } else {
                    HStack(spacing: 10) {
                        Text(fromLabel).frame(maxWidth: .infinity, alignment: .leading)
                        Text(toLabel).frame(maxWidth: .infinity, alignment: .leading)
                        Spacer().frame(width: 22)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                    ForEach($rules) { $rule in
                        HStack(spacing: 10) {
                            TextField(fromPlaceholder, text: $rule.from)
                                .textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                            TextField(toPlaceholder, text: $rule.to)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                rules.removeAll { $0.id == rule.id }
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                    }
                    .padding(.bottom, 8)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.05)))
        }
    }
}

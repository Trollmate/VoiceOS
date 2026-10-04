import Foundation

/// One spoken phrase that turns into structure rather than words.
///
/// This is the catalogue the Vocabulary tab renders, and the single place a new
/// dictation command gets registered: add an entry here, honour its `id` in
/// `TextProcessor.applyFormatting`, and it appears in the UI with its own switch.
struct DictationCommand: Identifiable, Hashable {
    let id: String
    let phrase: String
    let effect: String
    let example: String
}

enum DictationCommands {
    static let all: [DictationCommand] = [
        DictationCommand(
            id: "enter",
            phrase: "enter",
            effect: "Starts a new paragraph — two line breaks.",
            example: "first thought enter second thought"
        ),
        DictationCommand(
            id: "newParagraph",
            phrase: "new paragraph",
            effect: "The same as “enter”, said in full.",
            example: "first thought new paragraph second thought"
        ),
        DictationCommand(
            id: "newLine",
            phrase: "new line",
            effect: "Breaks to the next line with no blank line between.",
            example: "line one new line line two"
        ),
        DictationCommand(
            id: "numberedList",
            phrase: "number one … number two …",
            effect: "Two or more of these become a numbered list.",
            example: "number one buy milk number two walk the dog"
        ),
        DictationCommand(
            id: "bullets",
            phrase: "bullet point",
            effect: "Starts a bulleted line.",
            example: "bullet point milk bullet point eggs"
        ),
    ]
}

import SwiftUI
import AppKit

/// Selectable text that reports where it was clicked.
///
/// SwiftUI's `Text` cannot say which character a click landed on, and that is
/// the whole point here: clicking mid-reply should start the speech from that
/// sentence. An NSTextView knows its own layout, so it can answer.
struct ClickableText: NSViewRepresentable {
    let text: String
    let collapsed: Bool
    let font: NSFont
    @Binding var height: CGFloat
    let onCharacterClick: (Int) -> Void

    func makeNSView(context: Context) -> ClickableTextView {
        let view = ClickableTextView(frame: .zero)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.onCharacterClick = onCharacterClick
        return view
    }

    func updateNSView(_ view: ClickableTextView, context: Context) {
        view.onCharacterClick = onCharacterClick

        if view.string != text || view.font != font {
            view.string = text
            view.font = font
            view.textColor = .labelColor
        }

        // Truncation lives in the text container, not in a SwiftUI modifier, so
        // the measured height and the drawn text always agree.
        view.textContainer?.maximumNumberOfLines = collapsed ? 4 : 0
        view.textContainer?.lineBreakMode = collapsed ? .byTruncatingTail : .byWordWrapping

        let width = view.bounds.width
        guard width > 1 else { return }

        view.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        let measured = view.measuredHeight()

        if abs(measured - height) > 0.5 {
            DispatchQueue.main.async { height = measured }
        }
    }
}

/// The text view itself, which turns a click into a character offset.
final class ClickableTextView: NSTextView {
    var onCharacterClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        onCharacterClick?(index)

        // Called afterwards because it runs its own tracking loop for dragging
        // out a selection and does not return until the mouse comes up.
        super.mouseDown(with: event)
    }

    func measuredHeight() -> CGFloat {
        guard let manager = layoutManager, let container = textContainer else { return 0 }
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }
}

// MARK: - Sentences

enum SentenceIndex {
    /// Character offsets where each sentence begins, in UTF-16 units so they
    /// line up with what the text view reports.
    static func startOffsets(in text: String) -> [Int] {
        let string = text as NSString
        var starts = [0]
        var index = 0

        while index < string.length {
            let character = string.character(at: index)
            let endsSentence = character == 46 || character == 33 || character == 63  // . ! ?

            if endsSentence {
                var next = index + 1
                var sawWhitespace = false
                while next < string.length,
                      let scalar = UnicodeScalar(string.character(at: next)),
                      CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    sawWhitespace = true
                    next += 1
                }
                if sawWhitespace && next < string.length {
                    starts.append(next)
                    index = next
                    continue
                }
            }
            index += 1
        }

        return starts
    }

    /// The text from the sentence containing `offset` to the end.
    static func tail(of text: String, from offset: Int) -> String {
        let string = text as NSString
        let clamped = min(max(0, offset), string.length)
        let start = startOffsets(in: text).last { $0 <= clamped } ?? 0
        return string.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

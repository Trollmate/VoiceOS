import Foundation

/// Catches the two ways whisper produces text out of nothing.
///
/// Fed near-silence, whisper does not return an empty string — it invents a
/// short phrase, usually one common in its training data ("Thank you.",
/// "1/2", "Thanks for watching!"). Those land in the editor as if they had
/// been dictated, so they have to be stopped before they get there.
enum SpeechGate {

    /// True when the recording is too quiet to contain speech.
    static func isSilent(_ samples: [Float], threshold: Float = 0.006) -> Bool {
        guard !samples.isEmpty else { return true }

        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        let rms = sqrt(sum / Float(samples.count))
        return rms < threshold
    }

    /// Phrases whisper reaches for when there is nothing to transcribe. Matched
    /// only when they are the ENTIRE result — said inside a real sentence they
    /// are ordinary words and must survive.
    private static let phantoms: Set<String> = [
        "thank you", "thanks", "thank you.", "thanks for watching",
        "thanks for watching!", "you", "bye", "bye.", "okay", "ok",
        "1/2", "1 / 2", "...", ".", "so", "uh", "um", "hmm",
        "please subscribe", "subscribe", "the end", "music",
    ]

    /// True when the transcription is almost certainly invented.
    static func isPhantom(_ text: String) -> Bool {
        let trimmed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]()*"))

        if trimmed.isEmpty { return true }
        if phantoms.contains(trimmed) { return true }

        // Bracketed stage directions: [BLANK_AUDIO], (silence), [Music]
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("(") { return true }

        return false
    }
}

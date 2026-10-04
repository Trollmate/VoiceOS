import Foundation

/// Catches the two ways whisper produces text out of nothing.
///
/// Fed near-silence, whisper does not return an empty string — it invents a
/// short phrase from its training data. Both tests now live in the shared core;
/// this is only the name the rest of the app already calls.
enum SpeechGate {
    static func isSilent(_ samples: [Float], threshold: Float = 0.006) -> Bool {
        Core.isSilent(samples, threshold: threshold)
    }

    static func isPhantom(_ text: String) -> Bool {
        Core.isPhantom(text)
    }
}

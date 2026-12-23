/// Which dictations are worth sending to a model. Very short ones have nothing
/// to tidy, and long ones are slow and mostly rejected by `CleanupGuard`, so
/// both go straight to the rules with no waiting.
struct ModelUsePolicy: Sendable, Equatable {
    var words: ClosedRange<Int>

    static let dictation = ModelUsePolicy(words: 6...60)

    func allows(_ transcript: String) -> Bool {
        words.contains(transcript.split(whereSeparator: \.isWhitespace).count)
    }
}

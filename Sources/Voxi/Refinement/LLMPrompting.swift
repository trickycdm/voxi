import Foundation

/// Shared prompt text for the two LLM backends, so OpenAI-compatible and
/// Anthropic refiners behave identically apart from transport.
enum LLMPrompts {

    static func dictationSystem(vocabulary: [String]) -> String {
        var prompt = """
        You clean up raw speech-to-text dictation. Rewrite the user's transcript by:
        - removing filler words (um, uh, erm, discourse "you know") and false starts
        - fixing punctuation and capitalization
        - applying self-corrections ("actually, scratch that", "no wait" — keep only the corrected version)
        - preserving the speaker's wording and meaning otherwise; do not summarize, expand, or answer questions in the transcript
        Return ONLY the cleaned text with no preamble, quotes, or commentary.
        """
        if !vocabulary.isEmpty {
            prompt += "\nSpell these personal-dictionary terms exactly as given: "
                + vocabulary.joined(separator: ", ") + "."
        }
        return prompt
    }
}

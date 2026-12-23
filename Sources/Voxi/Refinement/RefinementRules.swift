import Foundation

/// A personal-dictionary term: the canonical spelling plus common
/// mishearings/misspellings that should be rewritten to it.
struct DictionaryTerm: Sendable, Equatable {
    var canonical: String
    var variants: [String]

    init(canonical: String, variants: [String] = []) {
        self.canonical = canonical
        self.variants = variants
    }

    init(_ entry: DictionaryEntry) {
        self.canonical = entry.term
        self.variants = entry.variants
    }
}

/// Pure transcript-cleanup logic behind `RuleBasedRefiner`, separated so every
/// rule is unit-testable without touching the Refiner protocol or async code.
enum RefinementRules {

    // MARK: - Pipeline

    static func clean(_ transcript: String, dictionary: [DictionaryTerm] = []) -> String {
        var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = applyCorrections(text)
        text = removeFillers(text)
        text = collapseStutters(text) // after fillers: "the um the"
        text = enforceDictionary(text, terms: dictionary)
        text = cleanupPunctuation(text)
        text = capitalize(text)
        text = ensureTerminalPunctuation(text)
        return text
    }

    // MARK: - Self-corrections

    /// The only spoken phrase the rules let delete text. An optional leading
    /// "actually" is swallowed so "Actually, scratch that" is one marker.
    /// "no wait" and "wait no" stay in the text: without understanding the
    /// sentence there is no telling how much they replace.
    private static let markerPattern = #"(?:\bactually\b[,;]?\s+)?\bscratch that\b"#

    /// The longest passage a correction may delete. Unpunctuated dictation is
    /// one long "sentence", and losing it is far worse than leaving a phrase in.
    static let maxCorrectionWords = 25

    /// Semantics: a correction marker cancels the content of its own sentence
    /// that precedes it; the text after the marker (optionally introduced by
    /// "say") is the replacement. When the marker is a sentence of its own
    /// ("Actually, scratch that."), the *previous* sentence is what gets
    /// cancelled. Processing left-to-right makes "multiple corrections keep
    /// the last one" fall out naturally. A correction that would delete more
    /// than `maxCorrectionWords` deletes nothing and keeps the marker.
    static func applyCorrections(_ text: String) -> String {
        var s = text
        var safety = 0
        var searchOffset = 0 // markers before this were left in place
        while safety < 64,
              let marker = s.range(
                of: markerPattern, options: [.regularExpression, .caseInsensitive],
                range: s.index(s.startIndex, offsetBy: searchOffset)..<s.endIndex) {
            safety += 1
            let sentenceStart = startOfSentence(containing: marker.lowerBound, in: s)
            let preMarker = s[sentenceStart..<marker.lowerBound]
            let markerHasOwnContent = preMarker.contains { $0.isLetter || $0.isNumber }

            // The continuation starts after the marker, skipping separators
            // and an optional introducer ("scratch that, say X" keeps only X).
            var cursor = skip(charactersIn: ",;: \t\n", from: marker.upperBound, in: s)
            if let say = s.range(
                of: #"^say\b,?\s*"#,
                options: [.regularExpression, .caseInsensitive],
                range: cursor..<s.endIndex
            ) {
                cursor = say.upperBound
            }

            let removal: Range<String.Index>
            if cursor == s.endIndex || isSentenceTerminator(s[cursor]) {
                // No continuation inside the marker's sentence: drop the whole
                // marker sentence, plus the previous sentence when the marker
                // sentence had nothing of its own to cancel.
                let removalEnd = skip(charactersIn: ".!?… \t\n", from: cursor, in: s)
                let removalStart: String.Index
                if markerHasOwnContent {
                    removalStart = sentenceStart
                } else {
                    let previous = previousContentIndex(before: sentenceStart, in: s)
                    removalStart = startOfSentence(containing: previous, in: s)
                }
                removal = removalStart..<removalEnd
            } else {
                removal = sentenceStart..<cursor
            }

            let cancelled = wordCount(s[removal.lowerBound..<marker.lowerBound])
                + wordCount(s[marker.upperBound..<max(marker.upperBound, removal.upperBound)])
            if cancelled > maxCorrectionWords {
                searchOffset = s.distance(from: s.startIndex, to: marker.upperBound)
            } else {
                searchOffset = s.distance(from: s.startIndex, to: removal.lowerBound)
                s.removeSubrange(removal)
            }
        }
        return s
    }

    private static func wordCount(_ text: Substring) -> Int {
        text.split(whereSeparator: \.isWhitespace)
            .count { $0.contains { $0.isLetter || $0.isNumber } }
    }

    // MARK: - Filler words

    static func removeFillers(_ text: String) -> String {
        var s = text
        // "um"/"uh"/"erm" are never real words; a word boundary (excluding
        // hyphenated compounds like "uh-huh") is enough. One neighboring comma
        // is absorbed so "Send, um, it" collapses cleanly.
        let strong = #"(?:,\s*)?(?<![\w-])(?:um|uh|erm)(?![\w-]),?"#
        s = s.replacingOccurrences(of: strong, with: "", options: [.regularExpression, .caseInsensitive])
        // "you know" is a real phrase — only drop it when it is set off by
        // pauses (punctuation or utterance edges) on BOTH sides.
        let weak = #"([,;:!?.]|^)\s*you know(?=\s*(?:[,;:!?.]|$))"#
        s = s.replacingOccurrences(of: weak, with: "$1", options: [.regularExpression, .caseInsensitive])
        return s
    }

    // MARK: - Stutters

    /// Words that are only doubled by accident, even across a comma. Left out
    /// because they double legitimately: "that that", "had had", "very very",
    /// "no no", "log in in", "is is", "so so" and "click it, it breaks".
    private static let stutterPattern =
        #"(?<![\w'’-])(the|an|i|and|or|but|we|my|our|if)(?:,?\s+\1(?![\w'’-]))+"#
    /// Accidental only without a comma: "plan A, a simple one" and "what is it
    /// for, for example" need both words.
    private static let unpausedStutterPattern =
        #"(?<![\w'’-])(a|to|of|with|for|from|they|he|she)(?:\s+\1(?![\w'’-]))+"#

    /// "the the plan" → "the plan", keeping the first one's casing. Sentence
    /// punctuation between the two keeps both.
    static func collapseStutters(_ text: String) -> String {
        [stutterPattern, unpausedStutterPattern].reduce(text) {
            $0.replacingOccurrences(of: $1, with: "$1", options: [.regularExpression, .caseInsensitive])
        }
    }

    // MARK: - Personal dictionary

    /// Replaces variants and wrong-cased occurrences of each term with its
    /// canonical spelling, word-boundary-safe and case-insensitive.
    static func enforceDictionary(_ text: String, terms: [DictionaryTerm]) -> String {
        var s = text
        for term in terms {
            let canonical = term.canonical.trimmingCharacters(in: .whitespaces)
            guard !canonical.isEmpty else { continue }
            let spellings = ([canonical] + term.variants)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .sorted { $0.count > $1.count } // longest first so multi-word variants win
            let template = templateEscaped(canonical)
            for spelling in spellings {
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: spelling) + "\\b"
                s = s.replacingOccurrences(
                    of: pattern,
                    with: template,
                    options: [.regularExpression, .caseInsensitive]
                )
            }
        }
        return s
    }

    // MARK: - Punctuation cleanup

    static func cleanupPunctuation(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+([,.!?;:])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #",(\s*,)+"#, with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: #",\s*([.!?])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^[,;:\s]+"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Capitalization

    static func capitalize(_ text: String) -> String {
        var chars = Array(text)
        var expectCapital = true
        for i in chars.indices {
            let ch = chars[i]
            if expectCapital, ch.isLetter {
                let upper = String(ch).uppercased()
                if upper.count == 1, let u = upper.first { chars[i] = u }
                expectCapital = false
            } else if expectCapital, ch.isNumber {
                // "2 files remain." — the sentence starts with a digit;
                // don't capitalize the following word.
                expectCapital = false
            } else if isSentenceTerminator(ch) {
                // Only a terminator followed by whitespace (or end) ends a
                // sentence — "Next.js" must not capitalize "js".
                if i + 1 >= chars.count || chars[i + 1].isWhitespace {
                    expectCapital = true
                }
            }
        }
        // Standalone "i" and its contractions ("i'm", "i'll", ...).
        return String(chars).replacingOccurrences(
            of: #"(?<![\w])i(?=$|[\s'’,.!?;:])"#,
            with: "I",
            options: .regularExpression
        )
    }

    // MARK: - Terminal punctuation

    /// Multi-word dictations get a terminal period; single words ("hello",
    /// a password fragment, a search term) are left alone.
    static func ensureTerminalPunctuation(_ text: String) -> String {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let last = s.last else { return s }
        let words = s.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 2 else { return s }
        if ".!?…\"'’”)".contains(last) { return s }
        if ",;:".contains(last) { return String(s.dropLast()) + "." }
        return s + "."
    }

    // MARK: - Helpers

    private static func isSentenceTerminator(_ ch: Character) -> Bool {
        ch == "." || ch == "!" || ch == "?" || ch == "…"
    }

    private static func skip(charactersIn set: String, from index: String.Index, in s: String) -> String.Index {
        let chars = Set(set)
        var i = index
        while i < s.endIndex, chars.contains(s[i]) { i = s.index(after: i) }
        return i
    }

    /// Start of the sentence containing `index`: just past the previous
    /// sentence terminator, with intervening whitespace skipped.
    private static func startOfSentence(containing index: String.Index, in s: String) -> String.Index {
        var i = index
        while i > s.startIndex {
            let prev = s.index(before: i)
            // A terminator counts as a boundary only when followed by
            // whitespace ("Next.js" is not a sentence break).
            if isSentenceTerminator(s[prev]), i < s.endIndex, s[i].isWhitespace { break }
            i = prev
        }
        while i < index, s[i].isWhitespace { i = s.index(after: i) }
        return i
    }

    /// Index of the last content character strictly before `index`,
    /// skipping whitespace and sentence terminators.
    private static func previousContentIndex(before index: String.Index, in s: String) -> String.Index {
        var i = index
        while i > s.startIndex {
            let prev = s.index(before: i)
            if s[prev].isWhitespace || isSentenceTerminator(s[prev]) {
                i = prev
            } else {
                return prev
            }
        }
        return s.startIndex
    }

    /// Escapes a replacement string for use as an ICU regex template.
    private static func templateEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "$", with: "\\$")
    }
}

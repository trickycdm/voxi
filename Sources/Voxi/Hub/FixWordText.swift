import Foundation

/// The pure text decisions behind "Fix a Word": splitting a dictation into
/// clickable words, cleaning a selection into a spelling, and choosing what
/// Voxi should learn to listen for. No UI, no I/O.
enum FixWordText {
    struct Word: Identifiable, Equatable, Sendable {
        /// Position in the dictation; neighbours differ by one.
        let id: Int
        let text: String
        let range: Range<String.Index>
        /// True when a line break separates this word from the one before.
        let startsLine: Bool
    }

    /// Splits on whitespace, and after an em dash so "Voxy—the" is two words.
    static func words(in text: String) -> [Word] {
        var words: [Word] = []
        var start: String.Index?
        var lineBreak = false

        func close(at end: String.Index) {
            guard let from = start else { return }
            words.append(Word(
                id: words.count, text: String(text[from..<end]), range: from..<end,
                startsLine: lineBreak && !words.isEmpty))
            start = nil
            lineBreak = false
        }

        for index in text.indices {
            let character = text[index]
            if character.isWhitespace {
                close(at: index)
                if character.isNewline { lineBreak = true }
                continue
            }
            if start == nil { start = index }
            if character == "—" { close(at: text.index(after: index)) }
        }
        close(at: text.endIndex)
        return words
    }

    /// Exactly what the text shows from the first selected word to the last.
    static func span(of selection: ClosedRange<Int>, words: [Word], in text: String) -> String {
        guard selection.lowerBound >= 0, selection.upperBound < words.count else { return "" }
        let range = words[selection.lowerBound].range.lowerBound..<words[selection.upperBound].range.upperBound
        return String(text[range])
    }

    // MARK: - Cleaning

    /// Words ending "'s" where it is a contraction, not a possessive.
    private static let contractions: Set<String> = [
        "it's", "let's", "that's", "what's", "he's", "she's", "there's", "here's", "who's",
        "where's", "how's",
    ]

    /// The selection without surrounding punctuation or a possessive "'s".
    /// Hyphens and apostrophes inside it are kept.
    static func spelling(from span: String) -> String {
        let trimmed = trimmingNonWordCharacters(span)
        let lower = trimmed.lowercased().replacingOccurrences(of: "’", with: "'")
        let lastWord = lower.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        guard lastWord.hasSuffix("'s"), !contractions.contains(lastWord) else { return trimmed }
        return trimmingNonWordCharacters(String(trimmed.dropLast(2)))
    }

    /// The form stored in the dictionary: single spaces and no commas (the
    /// Dictionary editor separates misspellings with commas).
    static func stored(_ spelling: String) -> String {
        spelling.replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func trimmingNonWordCharacters(_ text: String) -> String {
        func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        guard let first = text.firstIndex(where: isWord), let last = text.lastIndex(where: isWord)
        else { return "" }
        return String(text[first...last])
    }

    // MARK: - What Voxi heard

    /// The dictionary is applied to the raw transcript, but the sheet shows
    /// the final text. Prefer the visible spelling when the raw transcript has
    /// it; otherwise an obvious counterpart: the same letters spaced or
    /// punctuated differently, or a known misspelling that the dictionary had
    /// already rewritten to what is visible.
    static func heard(visible: String, raw: String, dictionary: [DictionaryTerm]) -> String {
        let visible = stored(visible)
        guard !visible.isEmpty, !occurs(visible, in: raw) else { return visible }

        let target = letters(visible)
        let rawWords = words(in: raw)
        for length in 1...DictionaryTeaching.maxHeardWords where length <= rawWords.count {
            for start in 0...(rawWords.count - length) {
                let candidate = stored(spelling(
                    from: span(of: start...(start + length - 1), words: rawWords, in: raw)))
                if letters(candidate) == target { return candidate }
            }
        }

        let rewritten = dictionary.first { $0.canonical.lowercased() == visible.lowercased() }
        let variant = rewritten?.variants
            .sorted { $0.count > $1.count }
            .first { occurs($0, in: raw) }
        return variant ?? visible
    }

    private static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Whether `enforceDictionary` would find this spelling in the text. Asks
    /// it to replace the spelling with a marker, so the matching rules live in
    /// one place.
    static func occurs(_ spelling: String, in text: String) -> Bool {
        let marker = DictionaryTerm(canonical: "\u{FFFC}", variants: [spelling])
        return RefinementRules.enforceDictionary(text, terms: [marker]) != text
    }

    // MARK: - Preview

    /// One line of the corrected text, starting shortly before the first change.
    static func preview(of fixed: String, original: String, lead: Int = 30) -> String {
        let unchanged = zip(original, fixed).prefix { $0 == $1 }.count
        var start = max(0, unchanged - lead)
        let characters = Array(fixed)
        // Begin on a word boundary.
        while start > 0, start < characters.count, !characters[start - 1].isWhitespace { start -= 1 }
        let tail = String(characters.dropFirst(start).prefix(200))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return start > 0 ? "…" + tail : tail
    }
}

/// Which words are selected: always a run of neighbours, no longer than the
/// dictionary accepts. `anchor` stays put while `head` moves.
struct WordSelection: Equatable, Sendable {
    private(set) var anchor: Int?
    private(set) var head: Int?

    var range: ClosedRange<Int>? {
        guard let anchor, let head else { return nil }
        return min(anchor, head)...max(anchor, head)
    }

    func contains(_ index: Int) -> Bool { range?.contains(index) ?? false }

    /// A click on a neighbour extends the run. Inside a run it narrows to the
    /// clicked word; on the only selected word it clears. Anywhere else starts
    /// again.
    mutating func click(_ index: Int) {
        guard let range else { return select(index) }
        if range.contains(index) {
            if range.count == 1 { clear() } else { select(index) }
        } else if index == range.lowerBound - 1, range.count < DictionaryTeaching.maxHeardWords {
            (anchor, head) = (range.upperBound, index)
        } else if index == range.upperBound + 1, range.count < DictionaryTeaching.maxHeardWords {
            (anchor, head) = (range.lowerBound, index)
        } else {
            select(index)
        }
    }

    /// Arrow keys: `delta` is -1 or 1; `extending` is Shift.
    mutating func move(by delta: Int, extending: Bool, wordCount: Int) {
        guard wordCount > 0 else { return }
        guard let anchor, let head else { return select(delta > 0 ? 0 : wordCount - 1) }
        let next = min(max(head + delta, 0), wordCount - 1)
        if !extending {
            select(next)
        } else if abs(next - anchor) < DictionaryTeaching.maxHeardWords {
            self.head = next
        }
    }

    mutating func clear() { (anchor, head) = (nil, nil) }

    private mutating func select(_ index: Int) { (anchor, head) = (index, index) }
}

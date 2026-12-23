import Foundation

/// Pure check that an LLM's output is a faithful cleanup of the transcript and
/// not an answer, a summary, a translation or a truncation. `RefinerChain`
/// runs it on every LLM backend and uses the rules on rejection. It errs
/// towards rejecting: the rules keep every word, so a false rejection costs
/// polish while a false acceptance loses what the user said.
///
/// Both texts are reduced to comparable tokens (case, punctuation, fillers,
/// stutters, contractions and number formatting removed) and aligned in order.
/// Meaning changes that keep the words (a swapped synonym, moved punctuation)
/// are beyond what this can see.
enum CleanupGuard {
    enum Rejection: String, Sendable, Equatable {
        case empty
        case chatbotReply
        case tooLong
        case droppedContent
        case droppedNegation
        case addedContent
        case changedNumber
        /// "scratch that" or "no wait" was removed but the text it cancels
        /// was not, which reads as if both were meant.
        case unappliedCorrection
    }

    /// Returns nil when `output` is acceptable.
    static func rejection(input: String, output: String) -> Rejection? {
        guard output.contains(where: { $0.isLetter || $0.isNumber }) else { return .empty }
        if isChatbotReply(input: input, output: output) { return .chatbotReply }
        if output.count > input.count * 3 / 2 + 40 { return .tooLong }

        let source = analyse(input)
        let result = analyse(output)

        // A spoken correction removes text, so only then may numbers go.
        let numbersKept = source.hasCorrection
            ? isSubsequence(result.digits, of: source.digits)
            : result.digits == source.digits
        if !numbersKept { return .changedNumber }

        let matched = align(
            source.words.map(\.text), result.words.map(\.text),
            preferred: source.words.map { !$0.mayDrop })
        let required = source.words.indices.filter { !source.words[$0].mayDrop }
        let missing = required.filter { !matched.input.contains($0) }

        let cancellable = source.words.indices.filter { source.words[$0].mayDrop }
        if result.correctionCount < source.correctionCount, !cancellable.isEmpty,
           result.digits == source.digits, cancellable.allSatisfy(matched.input.contains) {
            return .unappliedCorrection
        }

        if missing.contains(where: { isNegation(source.words[$0].text) }) { return .droppedNegation }
        let added = result.words.indices.filter { !matched.output.contains($0) }
        if added.contains(where: { isNegation(result.words[$0].text) }) { return .addedContent }

        // A sentence of nothing but new words is an answer or a remark.
        let addedWords = Set(added)
        let sentences = Dictionary(grouping: result.words.indices) { result.words[$0].segment / 1_000 }
        if sentences.values.contains(where: addedWords.isSuperset) { return .addedContent }

        // No content word may be lost: swapping one word for another, or
        // softening a sentence by one, is not a cleanup. Long dictations may
        // lose the odd connective.
        if missing.contains(where: { !connectives.contains(source.words[$0].text) }) {
            return .droppedContent
        }
        let allowedMissing = required.count < 8 ? 0 : max(1, required.count * 5 / 100)
        if missing.count > allowedMissing { return .droppedContent }

        if added.count > max(1, required.count / 10) { return .addedContent }
        return nil
    }

    // MARK: - Chatbot phrasing

    /// An indicator only counts when the user did not say it themselves.
    private static func isChatbotReply(input: String, output: String) -> Bool {
        let said = straightened(input)
        let wrote = straightened(output)
        return LocalLLMEvalCorpus.chatbotIndicators.contains {
            wrote.components(separatedBy: $0).count > said.components(separatedBy: $0).count
        }
    }

    // MARK: - Tokens

    private struct Word {
        var text: String
        /// Sentence, further split at correction markers.
        var segment: Int
        /// Removable by a spoken correction.
        var mayDrop = false
    }

    private struct Analysis {
        var words: [Word]
        /// Every number in the text, in order, as one digit string, so that
        /// "four twenty five" equals "4:25".
        var digits: String
        var hasCorrection: Bool
        /// Markers that are unambiguously corrections; "I mean" is often filler.
        var correctionCount: Int
    }

    /// How far back each correction marker may delete, in words.
    private static let correctionMarkers: [(words: [String], reach: Int)] = [
        (["scratch", "that"], 30),
        (["no", "wait"], 12),
        (["wait", "no"], 12),
        (["actually", "no"], 12),
        (["i", "mean"], 3), // rarely a correction, so little may go
    ]

    private static let connectives: Set<String> = ["and", "that", "just", "then"]

    private static let fillers: Set<String> = [
        "um", "umm", "uh", "erm", "er", "ah", "oh", "hmm", "mm",
        "so", "okay", "well", "yeah", "basically", "literally", "actually",
        "a", "an", "the",
        // Spoken punctuation, which a good cleanup turns into symbols.
        "dash", "hyphen", "dot", "slash", "underscore", "point", "colon", "semicolon", "comma", "period",
    ]

    private static let fillerPhrases: [[String]] = [
        ["you", "know"], ["sort", "of"], ["kind", "of"],
        ["full", "stop"], ["question", "mark"], ["exclamation", "mark"],
        ["new", "line"], ["new", "paragraph"],
    ]

    /// Words before which "like" or "you know" carry meaning.
    private static let meaningfulBeforeLike: Set<String> = [
        "i", "you", "we", "they", "not", "would", "do", "did", "really", "also",
        "looks", "look", "feels", "sounds", "something", "just",
    ]
    private static let meaningfulBeforeYouKnow: Set<String> = ["do", "did", "if", "when", "not", "as", "let"]

    private static func analyse(_ text: String) -> Analysis {
        var raw: [Word] = []
        for (index, sentence) in sentences(of: straightened(text)).enumerated() {
            raw += tokens(of: sentence).map { Word(text: $0, segment: index * 1_000) }
        }
        raw = collapsingRepeats(raw)

        var words: [Word] = []
        var hasCorrection = false
        var corrections = 0
        var strongCorrections = 0
        var i = 0
        while i < raw.count {
            if let marker = correctionMarkers.first(where: { matches($0.words, raw, at: i) }) {
                hasCorrection = true
                for j in words.indices.suffix(marker.reach) { words[j].mayDrop = true }
                corrections += 1
                if marker.words != ["i", "mean"] { strongCorrections += 1 }
                i += marker.words.count
                if i < raw.count, raw[i].text == "say" { i += 1 }
                continue
            }
            let previous = i > 0 ? raw[i - 1].text : ""
            if let phrase = fillerPhrases.first(where: { matches($0, raw, at: i) }),
               !(phrase == ["you", "know"] && meaningfulBeforeYouKnow.contains(previous)) {
                i += phrase.count
                continue
            }
            let word = raw[i].text
            i += 1
            if fillers.contains(word) { continue }
            if word == "like", !meaningfulBeforeLike.contains(previous) { continue }
            var kept = raw[i - 1]
            kept.segment += corrections
            words.append(kept)
        }

        let (digits, rest) = extractingNumbers(words)
        // Removing fillers can bring a restart together ("the um the").
        return Analysis(
            words: collapsingRepeats(rest), digits: digits,
            hasCorrection: hasCorrection, correctionCount: strongCorrections)
    }

    private static func straightened(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// Splits on terminators followed by whitespace, so "next.js" holds together.
    private static func sentences(of text: String) -> [String] {
        replacing(text, [(#"\b([ap])\.m\.?"#, "$1m"), (#"[.!?…]+(\s|$)"#, "\n")])
            .split(separator: "\n").map(String.init)
    }

    private static func tokens(of sentence: String) -> [String] {
        let expanded = replacing(sentence, [
            (#"\bcan't\b|\bcannot\b|\bcant\b"#, "can not"),
            (#"\bwon't\b"#, "will not"),
            (#"\bdont\b"#, "do not"),
            (#"n't\b"#, " not"),
            (#"'m\b"#, " am"),
            (#"'re\b"#, " are"),
            (#"'ve\b"#, " have"),
            (#"'ll\b"#, " will"),
            (#"'d\b"#, " would"),
            (#"\b(it|that|there|what|he|she|where|here)'s\b"#, "$1 is"),
            (#"\blet's\b"#, "let us"),
            (#"'"#, ""),
            (#"\bgonna\b"#, "going to"),
            (#"\bwanna\b"#, "want to"),
            (#"\bgotta\b"#, "got to"),
            (#"\bok\b"#, "okay"),
            (#"(\d)(st|nd|rd|th)\b"#, "$1"),
            // Split "3pm" and "v0" so the number compares on its own.
            (#"(\d)(\p{L})"#, "$1 $2"),
            (#"(\p{L})(\d)"#, "$1 $2"),
        ])
        return expanded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func replacing(_ text: String, _ rules: [(String, String)]) -> String {
        rules.reduce(text) {
            $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression)
        }
    }

    private static func matches(_ phrase: [String], _ words: [Word], at index: Int) -> Bool {
        index + phrase.count <= words.count
            && phrase.indices.allSatisfy { words[index + $0].text == phrase[$0] }
    }

    /// "I think I think we" → "I think we". Numbers are left alone:
    /// "twenty twenty six" is a year, not a stutter.
    private static func collapsingRepeats(_ words: [Word]) -> [Word] {
        var out: [Word] = []
        for word in words {
            out.append(word)
            for length in 1...4 where out.count >= length * 2 {
                let tail = out.suffix(length).map(\.text)
                if tail == out.dropLast(length).suffix(length).map(\.text),
                   !tail.contains(where: isNumber) {
                    out.removeLast(length)
                    break
                }
            }
        }
        return out
    }

    private static func isNegation(_ word: String) -> Bool {
        ["not", "no", "never", "none", "nothing", "nobody", "nowhere", "neither", "nor", "without"]
            .contains(word)
    }

    // MARK: - Numbers

    private static let smallNumbers: [String: Int] = {
        let cardinals = [
            "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
            "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
            "eighteen", "nineteen",
        ]
        let ordinals = [
            "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
        ]
        var map = Dictionary(uniqueKeysWithValues: cardinals.enumerated().map { ($1, $0) })
        for (index, word) in ordinals.enumerated() { map[word] = index + 1 }
        return map
    }()

    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static let scales: [String: Int] = ["hundred": 100, "thousand": 1_000, "million": 1_000_000]

    private static func isNumber(_ word: String) -> Bool {
        word.allSatisfy(\.isNumber) || smallNumbers[word] != nil
            || tens[word] != nil || scales[word] != nil
    }

    /// Rewrites numbers (digits or spoken) as digit tokens, so they align like
    /// any other word, and collects all their digits in order.
    private static func extractingNumbers(_ words: [Word]) -> (digits: String, rest: [Word]) {
        var digits = ""
        var rest: [Word] = []
        var total = 0
        var group: Int?

        var segment = 0
        var mayDrop = false

        func emit(_ number: String) {
            digits += number
            rest.append(Word(text: number, segment: segment, mayDrop: mayDrop))
        }
        func flush() {
            if group != nil || total > 0 { emit(String(total + (group ?? 0))) }
            total = 0
            group = nil
        }

        for (index, word) in words.enumerated() {
            // Numbers never run across a sentence or a correction.
            if word.segment != segment { flush() }
            let isPartOfNumber = isNumber(word.text)
            if isPartOfNumber, group == nil, total == 0 {
                segment = word.segment
                mayDrop = word.mayDrop
            }
            let text = word.text
            if let scale = scales[text] {
                if scale == 100 {
                    // "one hundred, two hundred": what follows the first
                    // hundred starts a new number. Multiplying on instead
                    // would overflow on a longer list.
                    if let current = group, current >= 100 {
                        let next = current % 100
                        group = current - next
                        flush()
                        group = next
                    }
                    group = max(group ?? 1, 1) * scale
                } else {
                    total += max(group ?? 1, 1) * scale
                    group = 0
                }
            } else if let value = smallNumbers[text] ?? tens[text] {
                // "twenty five" and "hundred five" add up; "four twenty" is two numbers.
                if let current = group {
                    let joinsTens = current % 100 >= 20 && current % 10 == 0 && value < 10
                    let joinsScale = current % 100 == 0 && (current > 0 || total > 0)
                    if joinsTens || joinsScale {
                        group = current + value
                        continue
                    }
                    flush()
                }
                group = value
            } else if text.allSatisfy(\.isNumber) {
                flush()
                segment = word.segment
                mayDrop = word.mayDrop
                emit(text)
            } else if text == "and", total + (group ?? 0) >= 100, index + 1 < words.count,
                      isNumber(words[index + 1].text) {
                continue // "two hundred and fifty"
            } else {
                flush()
                segment = word.segment
                rest.append(word)
            }
        }
        flush()
        return (digits, rest)
    }

    // MARK: - Alignment

    /// Longest in-order match between the two token lists. Up to three tokens
    /// on one side may match one joined token on the other ("web socket" =
    /// "websocket"). Returns the indices that took part. Between equally long
    /// matches it takes the one covering more `preferred` input tokens, so a
    /// word repeated after a correction matches the replacement.
    private static func align(
        _ a: [String], _ b: [String], preferred: [Bool]
    ) -> (input: Set<Int>, output: Set<Int>) {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return ([], []) }
        let steps = [(1, 1), (2, 1), (3, 1), (1, 2), (1, 3)]
        var score = [Int](repeating: 0, count: (n + 1) * (m + 1))
        var move = [(Int, Int)](repeating: (0, 0), count: (n + 1) * (m + 1))
        func cell(_ i: Int, _ j: Int) -> Int { i * (m + 1) + j }

        func joinedEqual(_ i: Int, _ x: Int, _ j: Int, _ y: Int) -> Bool {
            if x == 1, y == 1 { return a[i] == b[j] }
            return x == 1 ? a[i] == b[j..<j + y].joined() : a[i..<i + x].joined() == b[j]
        }

        // Filled from the end, so score[i][j] covers the suffixes.
        for i in stride(from: n, through: 0, by: -1) {
            for j in stride(from: m, through: 0, by: -1) {
                var best = 0
                var chosen = (0, 0)
                if i < n { best = score[cell(i + 1, j)]; chosen = (1, 0) }
                if j < m, score[cell(i, j + 1)] >= best { best = score[cell(i, j + 1)]; chosen = (0, 1) }
                for (x, y) in steps where i + x <= n && j + y <= m && joinedEqual(i, x, j, y) {
                    // Length first; preferred tokens only break ties.
                    let bonus = (i..<i + x).count(where: { preferred[$0] })
                    let candidate = score[cell(i + x, j + y)] + (x + y) * 10_000 + bonus
                    if candidate >= best { best = candidate; chosen = (x, y) }
                }
                score[cell(i, j)] = best
                move[cell(i, j)] = chosen
            }
        }

        var input = Set<Int>(), output = Set<Int>()
        var i = 0, j = 0
        while i < n || j < m {
            let (x, y) = move[cell(i, j)]
            if x > 0, y > 0 {
                input.formUnion(i..<i + x)
                output.formUnion(j..<j + y)
            }
            i += x
            j += y
        }
        return (input, output)
    }

    private static func isSubsequence(_ a: String, of b: String) -> Bool {
        var rest = Substring(b)
        for character in a {
            guard let found = rest.firstIndex(of: character) else { return false }
            rest = rest[rest.index(after: found)...]
        }
        return true
    }
}

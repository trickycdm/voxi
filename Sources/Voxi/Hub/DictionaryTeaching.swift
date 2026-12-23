import Foundation

/// Works out what teaching "heard → should be" changes in the dictionary.
/// Pure; `FixWordService` applies the result.
enum DictionaryTeaching {
    static let maxHeardWords = 4

    enum Rejection: Equatable, Sendable {
        case nothingHeard
        case nothingToCorrectTo
        case identical
        case tooLong
        /// The heard text is a word inside the correction, so applying the
        /// dictionary would repeat words ("Code" → "Claude Code").
        case repeats
    }

    /// Another entry already claims a spelling involved in this correction.
    enum Claim: Equatable, Sendable {
        /// The heard text is that entry's own word.
        case heardIsTerm(String)
        case heardIsVariant(of: String)
        case correctionIsVariant(of: String)
    }

    struct Change: Equatable, Sendable {
        /// The spelling history is corrected to.
        var term: String
        var save: [DictionaryEntry] = []
        var delete: [UUID] = []
    }

    enum Plan: Equatable, Sendable {
        case rejected(Rejection)
        /// Needs the user to agree to move the spellings.
        case conflict([Claim])
        /// An empty `save` means the dictionary already knows this.
        case apply(Change)
    }

    static func plan(
        heard rawHeard: String,
        corrected rawCorrected: String,
        entries: [DictionaryEntry],
        allowMove: Bool = false
    ) -> Plan {
        let heard = FixWordText.stored(rawHeard)
        let corrected = rawCorrected.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        func hasContent(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

        guard hasContent(heard) else { return .rejected(.nothingHeard) }
        guard hasContent(corrected) else { return .rejected(.nothingToCorrectTo) }
        guard heard != corrected else { return .rejected(.identical) }
        guard heard.split(separator: " ").count <= maxHeardWords else { return .rejected(.tooLong) }
        let caseOnly = same(heard, corrected)
        guard caseOnly || !FixWordText.occurs(heard, in: corrected) else { return .rejected(.repeats) }

        let target = entries.first { same($0.term, corrected) }
        var claims: [Claim] = []
        var others: [DictionaryEntry] = []
        var deleted: [UUID] = []
        var inherited: [String] = []

        for entry in entries where entry.id != target?.id {
            if same(entry.term, heard) {
                // The old word becomes a misspelling of the new one, and takes
                // its own misspellings with it.
                claims.append(.heardIsTerm(entry.term))
                deleted.append(entry.id)
                inherited += entry.variants
                continue
            }
            var trimmed = entry
            if entry.variants.contains(where: { same($0, heard) }) {
                claims.append(.heardIsVariant(of: entry.term))
                trimmed.variants.removeAll { same($0, heard) }
            }
            if !caseOnly, entry.variants.contains(where: { same($0, corrected) }) {
                claims.append(.correctionIsVariant(of: entry.term))
                trimmed.variants.removeAll { same($0, corrected) }
            }
            if trimmed != entry { others.append(trimmed) }
        }

        guard claims.isEmpty || allowMove else { return .conflict(claims) }

        var entry = target ?? DictionaryEntry(term: corrected)
        if caseOnly { entry.term = corrected }
        for variant in (caseOnly ? [] : [heard]) + inherited
        where !same(variant, entry.term) && !entry.variants.contains(where: { same($0, variant) }) {
            entry.variants.append(variant)
        }

        var change = Change(term: entry.term, save: others, delete: deleted)
        if entry != target { change.save.append(entry) }
        return .apply(change)
    }

    /// The dictation with the fix applied, by the same rules later dictations get.
    static func fixing(_ text: String, term: String, heard: [String]) -> String {
        RefinementRules.enforceDictionary(text, terms: [DictionaryTerm(canonical: term, variants: heard)])
    }

    /// A note for when the heard text is everyday English, which Voxi would
    /// then change wherever it is said. Nil for names and non-words.
    @MainActor
    static func ordinaryPhraseWarning(
        heard: String,
        corrected: String,
        isOrdinaryWord: @MainActor (String) -> Bool
    ) -> String? {
        let words = heard.split { $0.isWhitespace || $0 == "-" }.map { $0.lowercased() }
        let allOrdinary = !words.isEmpty && words.allSatisfy { word in
            word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" } && isOrdinaryWord(word)
        }
        guard allOrdinary else { return nil }
        let kind = words.count == 1 ? "word" : "phrase"
        return "“\(heard)” is an ordinary \(kind). Voxi will always change it to “\(corrected)”."
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }
}

/// The thin async shell around `DictionaryTeaching`: reads the dictionary,
/// applies the plan, then corrects the history entry it came from.
struct FixWordService: Sendable {
    let history: HistoryStore
    let dictionary: DictionaryStore

    /// - Parameters:
    ///   - heard: what the dictionary should listen for.
    ///   - visible: how the dictation shows it, which may differ from `heard`.
    /// - Returns: the plan; only `.apply` has changed anything.
    func teach(
        entryID: UUID, heard: String, visible: String, corrected: String, allowMove: Bool
    ) async throws -> DictionaryTeaching.Plan {
        let plan = DictionaryTeaching.plan(
            heard: heard, corrected: corrected, entries: try await dictionary.all(), allowMove: allowMove)
        guard case .apply(let change) = plan else { return plan }
        try await dictionary.apply(save: change.save, delete: change.delete)
        try await history.update(id: entryID) { entry in
            entry.finalText = DictionaryTeaching.fixing(
                entry.finalText, term: change.term, heard: [heard, visible])
        }
        return plan
    }
}

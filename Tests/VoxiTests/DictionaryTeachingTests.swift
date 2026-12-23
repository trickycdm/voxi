import Foundation
import GRDB
import Testing
@testable import Voxi

@Suite struct DictionaryTeachingTests {
    private func plan(
        _ heard: String, _ corrected: String, _ entries: [DictionaryEntry] = [], move: Bool = false
    ) -> DictionaryTeaching.Plan {
        DictionaryTeaching.plan(heard: heard, corrected: corrected, entries: entries, allowMove: move)
    }

    private func change(_ plan: DictionaryTeaching.Plan) throws -> DictionaryTeaching.Change {
        guard case .apply(let change) = plan else {
            Issue.record("expected a change, got \(plan)")
            throw CancellationError()
        }
        return change
    }

    @Test func createsANewEntry() throws {
        let result = try change(plan("looped in", "Luupdin"))
        #expect(result.save.map(\.term) == ["Luupdin"])
        #expect(result.save.first?.variants == ["looped in"])
        #expect(result.delete.isEmpty)
    }

    @Test func addsAVariantToAnExistingTermIgnoringCase() throws {
        let entry = DictionaryEntry(term: "Luupdin", variants: ["loop din"])
        let result = try change(plan("looped in", "luupdin", [entry]))
        #expect(result.term == "Luupdin")
        #expect(result.save.first?.id == entry.id)
        #expect(result.save.first?.variants == ["loop din", "looped in"])
    }

    @Test func aKnownVariantChangesNothing() throws {
        let entry = DictionaryEntry(term: "Voxi", variants: ["Voxy"])
        let result = try change(plan("voxy", "Voxi", [entry]))
        #expect(result.save.isEmpty && result.delete.isEmpty)
    }

    @Test func caseOnlySavesJustTheTerm() throws {
        #expect(try change(plan("grdb", "GRDB")).save.first?.variants == [])
        let entry = DictionaryEntry(term: "Grdb", variants: ["gee db"])
        let result = try change(plan("Grdb", "GRDB", [entry]))
        #expect(result.save.first?.term == "GRDB")
        #expect(result.save.first?.variants == ["gee db"])
    }

    @Test func rejectsBadInput() {
        #expect(plan("", "Voxi") == .rejected(.nothingHeard))
        #expect(plan("🎉", "Voxi") == .rejected(.nothingHeard))
        #expect(plan("Voxy", "  ") == .rejected(.nothingToCorrectTo))
        #expect(plan("Voxy", " Voxy ") == .rejected(.identical))
        #expect(plan("one two three four five", "x") == .rejected(.tooLong))
        #expect(plan("Claude", "Claude Code") == .rejected(.repeats))
    }

    @Test func fourWordsAreAllowed() throws {
        #expect(try change(plan("one two three four", "Uno")).save.count == 1)
    }

    @Test func heardBeingAnotherTermNeedsAMove() throws {
        let old = DictionaryEntry(term: "Loopin", variants: ["looped in"])
        #expect(plan("Loopin", "Luupdin", [old]) == .conflict([.heardIsTerm("Loopin")]))
        let result = try change(plan("Loopin", "Luupdin", [old], move: true))
        #expect(result.delete == [old.id])
        #expect(result.save.first?.variants == ["Loopin", "looped in"])
    }

    @Test func heardBeingAnotherVariantNeedsAMove() throws {
        let other = DictionaryEntry(term: "Foxy", variants: ["Voxy", "foxie"])
        #expect(plan("voxy", "Voxi", [other]) == .conflict([.heardIsVariant(of: "Foxy")]))
        let result = try change(plan("voxy", "Voxi", [other], move: true))
        #expect(result.save.map(\.term) == ["Foxy", "Voxi"])
        #expect(result.save.map(\.variants) == [["foxie"], ["voxy"]])
    }

    @Test func correctionListedAsAVariantElsewhereNeedsAMove() throws {
        let other = DictionaryEntry(term: "Foxy", variants: ["Voxi"])
        #expect(plan("Voxy", "Voxi", [other]) == .conflict([.correctionIsVariant(of: "Foxy")]))
        #expect(try change(plan("Voxy", "Voxi", [other], move: true)).save.first?.variants == [])
    }

    @Test func fixingUsesTheDictionaryRules() {
        #expect(
            DictionaryTeaching.fixing("Voxy, voxy's and Voxyish.", term: "Voxi", heard: ["Voxy"])
                == "Voxi, Voxi's and Voxyish.")
    }

    // MARK: Warning

    private let ordinary: Set<String> = ["looped", "in", "well", "known"]

    @MainActor
    private func warning(_ heard: String) -> String? {
        DictionaryTeaching.ordinaryPhraseWarning(
            heard: heard, corrected: "Luupdin", isOrdinaryWord: ordinary.contains)
    }

    @MainActor
    @Test func warnsOnlyWhenEveryWordIsOrdinary() {
        #expect(warning("Looped in")
            == "“Looped in” is an ordinary phrase. Voxi will always change it to “Luupdin”.")
        #expect(warning("looped")?.contains("ordinary word") == true)
        #expect(warning("well-known")?.contains("ordinary phrase") == true)
        #expect(warning("Voxy") == nil)
        #expect(warning("looped Voxy") == nil)
        #expect(warning("in 2") == nil)
        #expect(warning("") == nil)
    }

    @MainActor
    @Test func systemSpellCheckerKnowsOrdinaryWordsFromNames() {
        #expect(FixWordModel.isEnglishWord("looped"))
        #expect(FixWordModel.isEnglishWord("colour"))
        #expect(!FixWordModel.isEnglishWord("voxy"))
        #expect(!FixWordModel.isEnglishWord("luupdin"))
    }
}

@MainActor
@Suite struct FixWordServiceTests {
    private let database: AppDatabase
    private let history: HistoryStore
    private let dictionary: DictionaryStore

    init() throws {
        database = try AppDatabase(inMemory: true)
        history = HistoryStore(database: database)
        dictionary = DictionaryStore(database: database)
    }

    private var service: FixWordService { FixWordService(history: history, dictionary: dictionary) }

    private func makeEntry(raw: String, final: String) async throws -> HistoryEntry {
        let entry = HistoryEntry(
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            rawTranscript: raw, finalText: final, engineID: "e", modelID: "m")
        try await history.save(entry)
        return entry
    }

    @Test func savesTheWordCorrectsHistoryAndKeepsSearchInStep() async throws {
        let entry = try await makeEntry(raw: "i looped in them", final: "I looped in them.")
        _ = try await service.teach(
            entryID: entry.id, heard: "looped in", visible: "looped in",
            corrected: "Luupdin", allowMove: false)

        #expect(try await dictionary.all().map(\.variants) == [["looped in"]])
        let stored = try #require(try await history.recent(limit: 1).first)
        #expect(stored.finalText == "I Luupdin them.")
        #expect(stored.rawTranscript == "i looped in them")
        #expect(try await history.search(query: "Luupdin").map(\.id) == [entry.id])
        // The raw transcript still matches; the old final text no longer does.
        try await database.dbQueue.read { db in
            let matches = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM history_ft WHERE history_ft MATCH 'finalText:looped'")
            #expect(matches == 0)
        }
    }

    @Test func correctsBothTheHeardAndTheVisibleSpelling() async throws {
        let entry = try await makeEntry(raw: "looped in", final: "Looped-in, looped in.")
        _ = try await service.teach(
            entryID: entry.id, heard: "looped in", visible: "Looped-in",
            corrected: "Luupdin", allowMove: false)
        #expect(try await history.recent(limit: 1).first?.finalText == "Luupdin, Luupdin.")
    }

    @Test func aConflictChangesNothingUntilAgreed() async throws {
        let entry = try await makeEntry(raw: "voxy", final: "Voxy")
        try await dictionary.upsert(DictionaryEntry(term: "Foxy", variants: ["Voxy"]))
        let refused = try await service.teach(
            entryID: entry.id, heard: "Voxy", visible: "Voxy", corrected: "Voxi", allowMove: false)
        #expect(refused == .conflict([.heardIsVariant(of: "Foxy")]))
        #expect(try await dictionary.all().count == 1)
        #expect(try await history.recent(limit: 1).first?.finalText == "Voxy")

        _ = try await service.teach(
            entryID: entry.id, heard: "Voxy", visible: "Voxy", corrected: "Voxi", allowMove: true)
        #expect(try await dictionary.all().map(\.variants) == [[], ["Voxy"]])
        #expect(try await history.recent(limit: 1).first?.finalText == "Voxi")
    }

    @Test func changingOnlyTheCaseOfANonASCIITermUpdatesTheSameRow() async throws {
        let entry = try await makeEntry(raw: "éclair", final: "éclair")
        try await dictionary.upsert(DictionaryEntry(term: "éclair"))
        _ = try await service.teach(
            entryID: entry.id, heard: "éclair", visible: "éclair", corrected: "Éclair", allowMove: false)
        #expect(try await dictionary.all().map(\.term) == ["Éclair"])
    }

    @Test func aDeletedEntryIsNotBroughtBack() async throws {
        let entry = try await makeEntry(raw: "voxy", final: "Voxy")
        try await history.delete(id: entry.id)
        _ = try await service.teach(
            entryID: entry.id, heard: "Voxy", visible: "Voxy", corrected: "Voxi", allowMove: false)
        #expect(try await history.recent(limit: 1).isEmpty)
    }

    @Test func modelLearnsTheRawSpellingAndSaves() async throws {
        let entry = try await makeEntry(raw: "open Voxy now", final: "Open Voxy now.")
        let model = FixWordModel(entry: entry, service: service, isOrdinaryWord: { _ in false })
        await model.load()
        #expect(!model.canSave)
        model.click(1)
        model.correction = "Voxi"
        #expect(model.heard == "Voxy")
        #expect(model.preview == "Open Voxi now.")
        #expect(model.warning == nil)
        #expect(await model.save())
        #expect(try await dictionary.all().map(\.term) == ["Voxi"])
    }

    @Test func modelLearnsTheScreenTextWhenTheRawWasAlreadyRight() async throws {
        let entry = try await makeEntry(raw: "I looped in", final: "I looped-in")
        let model = FixWordModel(entry: entry, service: service, isOrdinaryWord: { _ in false })
        model.click(1)
        model.correction = "looped in"
        #expect(model.heard == "looped-in")
    }
}

@MainActor
@Suite struct PasteLastDictationTests {
    @MainActor
    private final class Harness {
        var entry: HistoryEntry?
        var inserted: [String] = []
        var notices: [String] = []
        var error: (any Error)?

        var paste: PasteLastDictation {
            PasteLastDictation(
                latest: { self.entry },
                insert: { text in
                    if let error = self.error { throw error }
                    self.inserted.append(text)
                },
                notify: { self.notices.append($0) })
        }
    }

    private func entry(_ text: String) -> HistoryEntry {
        HistoryEntry(rawTranscript: text, finalText: text, engineID: "e", modelID: "m")
    }

    @Test func insertsTheTrimmedText() async {
        let harness = Harness()
        harness.entry = entry(" hello there.\n")
        await harness.paste.run()
        #expect(harness.inserted == ["hello there."])
        #expect(harness.notices.isEmpty)
    }

    @Test func doesNothingWithoutText() async {
        let harness = Harness()
        await harness.paste.run()
        harness.entry = entry("  ")
        await harness.paste.run()
        #expect(harness.inserted.isEmpty && harness.notices.isEmpty)
    }

    @Test func refusalShowsANotice() async {
        let harness = Harness()
        harness.entry = entry("secret")
        harness.error = InsertionError.secureField
        await harness.paste.run()
        #expect(harness.notices == [InsertionError.secureField.localizedDescription])
    }
}

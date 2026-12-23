import Foundation
import GRDB
import Testing
@testable import Voxi

// Whole-second dates round-trip exactly through GRDB's datetime storage,
// letting tests use full struct equality.
private func fixedDate(_ offset: TimeInterval = 0) -> Date {
    Date(timeIntervalSince1970: 1_750_000_000 + offset)
}

private func makeHistoryEntry(
    raw: String = "the quick brown fox",
    final: String = "The quick brown fox.",
    createdAt: Date = fixedDate()
) -> HistoryEntry {
    HistoryEntry(
        createdAt: createdAt,
        rawTranscript: raw,
        finalText: final,
        engineID: "fluid.parakeet",
        modelID: "parakeet-tdt-0.6b-v3",
        refinerID: "rules",
        targetAppBundleID: "com.apple.TextEdit",
        durationSeconds: 2.5
    )
}

/// A row in the v3 `learnedCorrection` table, which no longer has a record type.
private func insertLearnedPair(_ db: Database) throws {
    try db.execute(
        sql: "INSERT INTO learnedCorrection (uuid, wrong, \"right\", learnedAt) VALUES (?, ?, ?, ?)",
        arguments: ["33333333-3333-3333-3333-333333333333", "Jordn", "Jordan", fixedDate()]
    )
}

@Suite struct MigrationTests {
    @Test func freshDatabaseHasExpectedTables() async throws {
        let db = try AppDatabase(inMemory: true)
        let tables = try await db.dbQueue.read { db in
            try (
                history: db.tableExists("history"),
                fts: db.tableExists("history_ft"),
                dictionary: db.tableExists("dictionaryEntry"),
                cards: db.tableExists("actionCard"),
                learned: db.tableExists("learnedCorrection")
            )
        }
        #expect(tables.history)
        #expect(tables.fts)
        #expect(tables.dictionary)
        #expect(!tables.cards)
        #expect(!tables.learned)
    }

    @Test func v5DropsLearnedCorrectionsPreservingEverythingElse() async throws {
        // Build a database exactly as a v4 install left it, with a word that
        // was learned: a log row plus the dictionary entry and variant.
        let queue = try DatabaseQueue()
        let migrator = AppDatabase.migrator
        try migrator.migrate(queue, upTo: "v4")
        let entry = makeHistoryEntry()
        let learnedWord = DictionaryEntry(term: "Jordan", variants: ["Jordn"], createdAt: fixedDate())
        let manualWord = DictionaryEntry(term: "Voxi", createdAt: fixedDate())
        try await queue.write { db in
            try entry.insert(db)
            try learnedWord.insert(db)
            try manualWord.insert(db)
            try insertLearnedPair(db)
        }

        try migrator.migrate(queue)

        let state = try await queue.read { db in
            try (
                learned: db.tableExists("learnedCorrection"),
                history: HistoryEntry.fetchAll(db),
                words: DictionaryEntry.order(DictionaryEntry.Columns.term).fetchAll(db),
                searchHits: Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM history_ft WHERE history_ft MATCH 'quick'")
            )
        }
        #expect(!state.learned)
        #expect(state.history == [entry])
        #expect(state.words == [learnedWord, manualWord])
        #expect(state.searchHits == 1)

        // The sync triggers survive, so new history is still searchable.
        let later = makeHistoryEntry(raw: "zebra crossing", final: "Zebra crossing.")
        try await queue.write { db in try later.insert(db) }
        let laterHits = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM history_ft WHERE history_ft MATCH 'zebra'")
        }
        #expect(laterHits == 1)

        // An upgraded database and a fresh one end up with the same schema.
        let fresh = try AppDatabase(inMemory: true)
        #expect(try await schema(of: queue) == schema(of: fresh.dbQueue))
    }

    @Test func v3WithCardsUpgradesStraightToLatest() async throws {
        let queue = try DatabaseQueue()
        let migrator = AppDatabase.migrator
        try migrator.migrate(queue, upTo: "v3")
        let entry = makeHistoryEntry()
        let word = DictionaryEntry(term: "Jordan", variants: ["Jordn"], createdAt: fixedDate())
        try await queue.write { db in
            try entry.insert(db)
            try word.insert(db)
            try insertLearnedPair(db)
            try db.execute(
                sql: """
                INSERT INTO actionCard
                  (uuid, createdAt, title, summary, prompt, rawTranscript, refinedByLLM,
                   status, dispatcherID, paramsJSON, log, sessionID)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: ["11111111-1111-1111-1111-111111111111", fixedDate(), "Old card", "s", "p", "r",
                            true, "succeeded", "claude-code", "{}", "old log", "abc"]
            )
        }

        try migrator.migrate(queue)

        let state = try await queue.read { db in
            try (
                cards: db.tableExists("actionCard"),
                learned: db.tableExists("learnedCorrection"),
                history: HistoryEntry.fetchAll(db),
                words: DictionaryEntry.fetchAll(db),
                searchHits: Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM history_ft WHERE history_ft MATCH 'quick'")
            )
        }
        #expect(!state.cards)
        #expect(!state.learned)
        #expect(state.history == [entry])
        #expect(state.words == [word])
        #expect(state.searchHits == 1)

        let fresh = try AppDatabase(inMemory: true)
        #expect(try await schema(of: queue) == schema(of: fresh.dbQueue))
    }

    private func schema(of queue: DatabaseQueue) async throws -> [String] {
        try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name")
        }
    }
}

@Suite struct FTSQuerySanitizerTests {
    @Test func tokensAreQuoted() {
        #expect(FTSQuery.sanitizedMatchPattern("foo OR bar") == "\"foo\" \"OR\" \"bar\"")
    }
    @Test func embeddedQuotesAreEscaped() {
        #expect(FTSQuery.sanitizedMatchPattern(#"say "hi""#) == "\"say\" \"\"\"hi\"\"\"")
    }
    @Test func emptyAndPunctuationOnlyAreNil() {
        #expect(FTSQuery.sanitizedMatchPattern("") == nil)
        #expect(FTSQuery.sanitizedMatchPattern("   ") == nil)
        #expect(FTSQuery.sanitizedMatchPattern("!!! ***") == nil)
    }
}

@Suite struct HistoryStoreTests {
    @Test func saveAndFetchRoundTrip() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let entry = makeHistoryEntry()
        try await store.save(entry)
        let fetched = try await store.recent(limit: 10)
        #expect(fetched == [entry]) // includes UUID round-trip via Equatable
    }

    @Test func uuidStoredAsLowercasedString() async throws {
        let db = try AppDatabase(inMemory: true)
        let store = HistoryStore(database: db)
        let entry = makeHistoryEntry()
        try await store.save(entry)
        let stored = try await db.dbQueue.read { dbc in
            try String.fetchOne(dbc, sql: "SELECT uuid FROM history")
        }
        #expect(stored == entry.id.uuidString.lowercased())
    }

    @Test func recentOrdersNewestFirstAndPages() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let a = makeHistoryEntry(raw: "oldest", createdAt: fixedDate(0))
        let b = makeHistoryEntry(raw: "middle", createdAt: fixedDate(10))
        let c = makeHistoryEntry(raw: "newest", createdAt: fixedDate(20))
        for entry in [a, b, c] { try await store.save(entry) }

        let firstPage = try await store.recent(limit: 2)
        #expect(firstPage == [c, b])
        let secondPage = try await store.recent(limit: 2, offset: 2)
        #expect(secondPage == [a])
    }

    @Test func searchMatchesRawTranscript() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let entry = makeHistoryEntry(raw: "remember the zanzibar deadline", final: "Something else.")
        try await store.save(entry)
        let hits = try await store.search(query: "zanzibar")
        #expect(hits == [entry])
    }

    @Test func searchMatchesFinalText() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let entry = makeHistoryEntry(raw: "something else", final: "The polished quixotic output.")
        try await store.save(entry)
        let hits = try await store.search(query: "quixotic")
        #expect(hits == [entry])
    }

    @Test func searchNoMatchReturnsEmpty() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        try await store.save(makeHistoryEntry())
        let hits = try await store.search(query: "zebra")
        #expect(hits.isEmpty)
    }

    @Test func searchEmptyQueryReturnsEmpty() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        try await store.save(makeHistoryEntry())
        #expect(try await store.search(query: "").isEmpty)
        #expect(try await store.search(query: "  \n ").isEmpty)
        #expect(try await store.search(query: "!!!").isEmpty)
    }

    @Test func searchTreatsOperatorsLiterally() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let withOr = makeHistoryEntry(raw: "alpha or beta", createdAt: fixedDate(0))
        let withoutOr = makeHistoryEntry(raw: "alpha beta", createdAt: fixedDate(10))
        try await store.save(withOr)
        try await store.save(withoutOr)

        // Raw FTS5 would parse OR as an operator and match both rows.
        // Sanitized, "OR" is a literal token that only the first row contains.
        let hits = try await store.search(query: "alpha OR beta")
        #expect(hits == [withOr])

        // Implicit AND across tokens still works.
        let both = try await store.search(query: "alpha beta")
        #expect(both == [withoutOr, withOr]) // newest first
    }

    @Test func updateKeepsFTSInSync() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        var entry = makeHistoryEntry(final: "original wording")
        try await store.save(entry)
        entry.finalText = "replacement phrasing"
        try await store.save(entry)

        #expect(try await store.search(query: "original").isEmpty)
        #expect(try await store.search(query: "replacement") == [entry])
    }

    @Test func deleteRemovesRowAndSearchHit() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let entry = makeHistoryEntry(raw: "ephemeral note")
        try await store.save(entry)
        try await store.delete(id: entry.id)

        #expect(try await store.recent(limit: 10).isEmpty)
        #expect(try await store.search(query: "ephemeral").isEmpty)
    }

    @Test func deleteAllEmptiesHistory() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        try await store.save(makeHistoryEntry(createdAt: fixedDate(0)))
        try await store.save(makeHistoryEntry(createdAt: fixedDate(1)))
        try await store.deleteAll()
        #expect(try await store.recent(limit: 10).isEmpty)
        #expect(try await store.search(query: "quick").isEmpty)
    }

    @Test func observationEmitsCurrentValue() async throws {
        let store = HistoryStore(database: try AppDatabase(inMemory: true))
        let entry = makeHistoryEntry()
        try await store.save(entry)
        var iterator = store.observeRecent(limit: 10).makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == [entry])
    }
}

@Suite struct DictionaryStoreTests {
    @Test func upsertInsertsAndRoundTrips() async throws {
        let store = DictionaryStore(database: try AppDatabase(inMemory: true))
        let entry = DictionaryEntry(term: "WhisperKit", variants: ["whisper kit", "wisper kit"], createdAt: fixedDate())
        try await store.upsert(entry)
        let all = try await store.all()
        #expect(all == [entry]) // variants JSON + UUID round-trip
    }

    @Test func upsertIsCaseInsensitiveOnTerm() async throws {
        let store = DictionaryStore(database: try AppDatabase(inMemory: true))
        let original = DictionaryEntry(term: "SwiftUI", variants: [], createdAt: fixedDate())
        try await store.upsert(original)

        let replacement = DictionaryEntry(term: "swiftui", variants: ["swift ui"], createdAt: fixedDate(100))
        let stored = try await store.upsert(replacement)

        let all = try await store.all()
        #expect(all.count == 1)
        // Existing row updated in place: identity preserved, casing/variants adopted.
        #expect(stored.id == original.id)
        #expect(all[0].id == original.id)
        #expect(all[0].term == "swiftui")
        #expect(all[0].variants == ["swift ui"])
        #expect(all[0].createdAt == original.createdAt)
    }

    @Test func allReturnsEntriesSortedByTerm() async throws {
        let store = DictionaryStore(database: try AppDatabase(inMemory: true))
        try await store.upsert(DictionaryEntry(term: "zsh"))
        try await store.upsert(DictionaryEntry(term: "Anthropic"))
        try await store.upsert(DictionaryEntry(term: "grdb"))
        let terms = try await store.all().map(\.term)
        #expect(terms == ["Anthropic", "grdb", "zsh"])
    }

    @Test func deleteRemovesEntry() async throws {
        let store = DictionaryStore(database: try AppDatabase(inMemory: true))
        let entry = DictionaryEntry(term: "Voxi")
        try await store.upsert(entry)
        try await store.delete(id: entry.id)
        #expect(try await store.all().isEmpty)
    }
}

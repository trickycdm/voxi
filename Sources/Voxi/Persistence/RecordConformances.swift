import Foundation
import GRDB

// GRDB conformances for the frozen record structs. Hand-written (rather than
// Codable-derived) so the storage format is explicit: UUIDs persist as
// lowercased strings, `variants` as JSON text.

extension HistoryEntry: FetchableRecord, PersistableRecord {
    static let databaseTableName = "history"

    enum Columns {
        static let uuid = Column("uuid")
        static let createdAt = Column("createdAt")
    }

    init(row: Row) throws {
        self.init(
            id: row["uuid"],
            createdAt: row["createdAt"],
            rawTranscript: row["rawTranscript"],
            finalText: row["finalText"],
            engineID: row["engineID"],
            modelID: row["modelID"],
            refinerID: row["refinerID"],
            targetAppBundleID: row["targetAppBundleID"],
            durationSeconds: row["durationSeconds"]
        )
    }

    func encode(to container: inout PersistenceContainer) throws {
        container["uuid"] = id.uuidString.lowercased()
        container["createdAt"] = createdAt
        container["rawTranscript"] = rawTranscript
        container["finalText"] = finalText
        container["engineID"] = engineID
        container["modelID"] = modelID
        container["refinerID"] = refinerID
        container["targetAppBundleID"] = targetAppBundleID
        container["durationSeconds"] = durationSeconds
    }
}

extension LearnedCorrection: FetchableRecord, PersistableRecord {
    static let databaseTableName = "learnedCorrection"

    enum Columns {
        static let wrong = Column("wrong")
        static let right = Column("right")
        static let learnedAt = Column("learnedAt")
    }

    init(row: Row) throws {
        self.init(
            id: row["uuid"],
            wrong: row["wrong"],
            right: row["right"],
            learnedAt: row["learnedAt"]
        )
    }

    func encode(to container: inout PersistenceContainer) throws {
        container["uuid"] = id.uuidString.lowercased()
        container["wrong"] = wrong
        container["right"] = right
        container["learnedAt"] = learnedAt
    }
}

extension DictionaryEntry: FetchableRecord, PersistableRecord {
    static let databaseTableName = "dictionaryEntry"

    enum Columns {
        static let term = Column("term")
    }

    init(row: Row) throws {
        let variantsJSON: String = row["variants"]
        let variants: [String]
        do {
            variants = try JSONDecoder().decode([String].self, from: Data(variantsJSON.utf8))
        } catch {
            throw PersistenceError.corruptRow("dictionaryEntry.variants is not a JSON string array: \(variantsJSON)")
        }
        self.init(
            id: row["uuid"],
            term: row["term"],
            variants: variants,
            createdAt: row["createdAt"]
        )
    }

    func encode(to container: inout PersistenceContainer) throws {
        container["uuid"] = id.uuidString.lowercased()
        container["term"] = term
        container["variants"] = String(decoding: try JSONEncoder().encode(variants), as: UTF8.self)
        container["createdAt"] = createdAt
    }
}

import Foundation

/// Gets one finished dictation to the user: history first, then insertion, so
/// a refused or failed insert never loses the words. Storage and insertion are
/// injected closures to keep the ordering testable.
@MainActor
struct DictationDelivery {
    /// Insertion failed; records whether the words are recoverable from History.
    struct Failure: Error, LocalizedError {
        let underlying: any Error
        let savedToHistory: Bool

        /// The pill notice: one line.
        var errorDescription: String? {
            // That message already says where the words are (the clipboard).
            if case InsertionError.noPasteTarget = underlying {
                return underlying.localizedDescription
            }
            return savedToHistory
                ? "Couldn't insert — your words are in History"
                : underlying.localizedDescription
        }
    }

    /// True when the focused field is a password field. Insertion will be
    /// refused, and what was said must not end up in History as plain text.
    var targetIsSecureField: @MainActor () -> Bool
    /// Must upsert by id: it can run twice for the same entry.
    var save: @MainActor (HistoryEntry) async throws -> Void
    /// Returns the text as actually inserted.
    var insert: @MainActor (String) async throws -> String

    /// `entry.finalText` is the refined text to insert.
    func deliver(_ entry: HistoryEntry) async throws {
        let saved = targetIsSecureField() ? false : await trySave(entry)
        let inserted: String
        do {
            inserted = try await insert(entry.finalText)
        } catch {
            throw Failure(underlying: error, savedToHistory: saved)
        }
        // Smart formatting may have changed casing/spacing, or the first save
        // may not have happened. A failure here is only logged: the text has
        // already landed.
        guard !saved || inserted != entry.finalText else { return }
        var updated = entry
        updated.finalText = inserted
        _ = await trySave(updated)
    }

    private func trySave(_ entry: HistoryEntry) async -> Bool {
        do {
            try await save(entry)
            return true
        } catch {
            // Domain and code only: a database error's text can quote row values.
            let failure = error as NSError
            voxiLog.error("History save failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            return false
        }
    }
}

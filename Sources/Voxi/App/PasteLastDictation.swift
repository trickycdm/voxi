import Foundation

/// "Paste Last Dictation": inserts the newest history entry at the cursor,
/// without recording a new one. Storage, insertion and the notice are injected
/// closures so the decisions are testable.
@MainActor
struct PasteLastDictation {
    var latest: @MainActor () async throws -> HistoryEntry?
    var insert: @MainActor (String) async throws -> Void
    var notify: @MainActor (String) -> Void

    func run() async {
        do {
            // Stored text may start with the space smart formatting added.
            guard let text = try await latest()?.finalText
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { return }
            try await insert(text)
        } catch {
            voxiLog.error("Paste last dictation failed: \(error.localizedDescription, privacy: .private)")
            notify(error.localizedDescription)
        }
    }
}

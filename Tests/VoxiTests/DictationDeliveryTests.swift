import Foundation
import Testing
@testable import Voxi

@MainActor
@Suite struct DictationDeliveryTests {
    private struct SaveError: Error {}

    /// Records calls in order and fails on demand.
    @MainActor
    private final class Harness {
        var events: [String] = []
        var saved: [HistoryEntry] = []
        var saveFails = false
        var insertError: (any Error)?
        var secureField = false
        /// nil = inserted exactly as given.
        var insertedText: String?

        var delivery: DictationDelivery {
            DictationDelivery(
                targetIsSecureField: { self.secureField },
                save: { entry in
                    self.events.append("save")
                    if self.saveFails { throw SaveError() }
                    self.saved.append(entry)
                },
                insert: { text in
                    self.events.append("insert")
                    if let error = self.insertError { throw error }
                    return self.insertedText ?? text
                }
            )
        }
    }

    private let entry = HistoryEntry(
        rawTranscript: "hello there", finalText: "Hello there.", engineID: "e", modelID: "m")

    @Test func savesBeforeInsertingAndOnlyOnceWhenTextIsUnchanged() async throws {
        let harness = Harness()
        try await harness.delivery.deliver(entry)
        #expect(harness.events == ["save", "insert"])
        #expect(harness.saved == [entry])
    }

    @Test func savesAgainUnderSameIDWhenInsertedTextDiffers() async throws {
        let harness = Harness()
        harness.insertedText = " hello there."
        try await harness.delivery.deliver(entry)
        #expect(harness.events == ["save", "insert", "save"])
        #expect(harness.saved.map(\.id) == [entry.id, entry.id])
        #expect(harness.saved.map(\.finalText) == ["Hello there.", " hello there."])
    }

    @Test func passwordFieldDictationIsNeverSaved() async {
        let harness = Harness()
        harness.secureField = true
        harness.insertError = InsertionError.secureField
        let failure = await #expect(throws: DictationDelivery.Failure.self) {
            try await harness.delivery.deliver(entry)
        }
        #expect(harness.events == ["insert"])
        #expect(harness.saved.isEmpty)
        #expect(failure?.localizedDescription == InsertionError.secureField.localizedDescription)
    }

    @Test func savesAfterwardsWhenFocusLeftThePasswordFieldBeforeInserting() async throws {
        let harness = Harness()
        harness.secureField = true
        try await harness.delivery.deliver(entry)
        #expect(harness.events == ["insert", "save"])
        #expect(harness.saved == [entry])
    }

    @Test func insertFailureLeavesEntrySavedAndSaysSo() async {
        let harness = Harness()
        harness.insertError = InsertionError.noFocusedElement
        let failure = await #expect(throws: DictationDelivery.Failure.self) {
            try await harness.delivery.deliver(entry)
        }
        #expect(harness.events == ["save", "insert"])
        #expect(harness.saved == [entry])
        #expect(failure?.savedToHistory == true)
        #expect(failure?.localizedDescription.contains("History") == true)
    }

    @Test func noPasteTargetKeepsItsClipboardMessage() async {
        let harness = Harness()
        harness.insertError = InsertionError.noPasteTarget
        let failure = await #expect(throws: DictationDelivery.Failure.self) {
            try await harness.delivery.deliver(entry)
        }
        #expect(failure?.localizedDescription == InsertionError.noPasteTarget.localizedDescription)
    }

    @Test func failedSaveStillInsertsThenRetriesTheSave() async throws {
        let harness = Harness()
        harness.saveFails = true
        try await harness.delivery.deliver(entry)
        #expect(harness.events == ["save", "insert", "save"])
    }

    @Test func neverClaimsHistoryWhenTheSaveFailed() async {
        let harness = Harness()
        harness.saveFails = true
        harness.insertError = InsertionError.secureField
        let failure = await #expect(throws: DictationDelivery.Failure.self) {
            try await harness.delivery.deliver(entry)
        }
        #expect(failure?.savedToHistory == false)
        #expect(failure?.localizedDescription == InsertionError.secureField.localizedDescription)
    }
}

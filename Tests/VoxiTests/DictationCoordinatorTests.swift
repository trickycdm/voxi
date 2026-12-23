import Foundation
import Testing
@testable import Voxi

/// Runs the processing half only: no microphone, model or insertion.
@MainActor
@Suite struct DictationCoordinatorTests {
    private func makeCoordinator() throws -> DictationCoordinator {
        let database = try AppDatabase(inMemory: true)
        return DictationCoordinator(
            capture: AudioCapture(),
            registry: ASREngineRegistry(engines: [ParakeetEngine()]),
            inserter: TextInserter(settings: InsertionSettings()),
            historyStore: HistoryStore(database: database),
            dictionaryStore: DictionaryStore(database: database))
    }

    private func pillStates(processing session: (DictationCoordinator) -> Int) async throws -> [PillState] {
        let coordinator = try makeCoordinator()
        var states: [PillState] = []
        coordinator.onStateChange = { states.append($0) }
        // Silence stops before transcription, with a notice.
        await coordinator.process(
            audio: CapturedAudio(samples: [Float](repeating: 0, count: 16_000)),
            targetApp: nil, trace: PipelineTrace(released: .now), session: session(coordinator))
        return states
    }

    @Test func newestDictationUpdatesThePill() async throws {
        #expect(try await pillStates { $0.session }.count == 1)
    }

    @Test func olderDictationLeavesThePillAlone() async throws {
        #expect(try await pillStates { $0.session - 1 }.isEmpty)
    }
}

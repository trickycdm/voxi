import FluidAudio
import Foundation
import Testing
@testable import Voxi

/// Records what the engine asked its model sessions to do.
private actor SessionLog {
    private(set) var events: [String] = []
    private var failing: Set<ParakeetModel> = []

    func record(_ event: String) { events.append(event) }
    func fail(_ model: ParakeetModel) { failing.insert(model) }

    func load(_ model: ParakeetModel) throws -> any ParakeetSession {
        if failing.contains(model) { throw ASREngineError.transcriptionFailed("corrupt") }
        events.append("load \(model)")
        return FakeSession(model: model)
    }
}

private struct FakeSession: ParakeetSession {
    let model: ParakeetModel

    func transcribe(samples: [Float], language: String?) async throws -> String {
        "\(model)"
    }
}

@Suite struct TranscriptionParakeetTests {
    private let log = SessionLog()
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("voxi-parakeet-\(UUID().uuidString)")

    private func makeEngine(downloaded: Set<ParakeetModel> = [.v3, .ultra]) -> ParakeetEngine {
        ParakeetEngine(
            modelsBase: base,
            isOnDisk: { model, _ in downloaded.contains(model) },
            loadSession: { [log] model, _ in try await log.load(model) })
    }

    private func transcribe(_ engine: ParakeetEngine) async throws -> String {
        try await engine.transcribe(samples: [0], hints: TranscriptionHints())
    }

    @Test func modelIDsAreTheFluidAudioFolderNames() {
        for model in ParakeetModel.allCases {
            #expect(model.rawValue == AsrModels.defaultCacheDirectory(for: model.version).lastPathComponent)
        }
    }

    @Test func catalogRecommendsOnlyV3() async throws {
        let models = try await makeEngine(downloaded: [.v3]).availableModels()
        #expect(models.map(\.id) == ["parakeet-tdt-0.6b-v3", "parakeet-ultra"])
        #expect(models.map(\.isRecommended) == [true, false])
        #expect(models.map(\.isDownloaded) == [true, false])
    }

    @Test func loadingAnotherModelSwitchesToIt() async throws {
        let engine = makeEngine()
        try await engine.load(modelID: ParakeetModel.v3.rawValue)
        #expect(try await transcribe(engine) == "v3")
        try await engine.load(modelID: ParakeetModel.ultra.rawValue)
        #expect(try await transcribe(engine) == "ultra")
        #expect(await log.events == ["load v3", "load ultra"])
    }

    @Test func reloadingTheSameModelDoesNothing() async throws {
        let engine = makeEngine()
        async let first: Void = engine.load(modelID: ParakeetModel.v3.rawValue)
        async let second: Void = engine.load(modelID: ParakeetModel.v3.rawValue)
        _ = try await (first, second)
        #expect(await log.events == ["load v3"])
    }

    @Test func failedSwitchKeepsThePreviousModel() async throws {
        let engine = makeEngine()
        try await engine.load(modelID: ParakeetModel.v3.rawValue)
        await log.fail(.ultra)
        await #expect(throws: ASREngineError.self) {
            try await engine.load(modelID: ParakeetModel.ultra.rawValue)
        }
        #expect(await engine.loadedModel == .v3)
        #expect(try await transcribe(engine) == "v3")
    }

    @Test func missingAndUnknownModelsAreNotDownloaded() async {
        let engine = makeEngine(downloaded: [.v3])
        for id in [ParakeetModel.ultra.rawValue, "../escape"] {
            await #expect(throws: ASREngineError.self) {
                try await engine.load(modelID: id)
            }
        }
        #expect(await !engine.isLoaded)
    }

    @Test func deletingRemovesOnlyThatModelAndUnloadsOnlyIfLoaded() async throws {
        for model in ParakeetModel.allCases {
            try FileManager.default.createDirectory(
                at: model.directory(under: base), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = makeEngine()
        try await engine.load(modelID: ParakeetModel.v3.rawValue)

        try await engine.deleteModel(ParakeetModel.ultra.rawValue)
        #expect(await engine.loadedModel == .v3)
        #expect(!FileManager.default.fileExists(atPath: ParakeetModel.ultra.directory(under: base).path))
        #expect(FileManager.default.fileExists(atPath: ParakeetModel.v3.directory(under: base).path))

        try await engine.deleteModel(ParakeetModel.v3.rawValue)
        #expect(await !engine.isLoaded)
        #expect(!FileManager.default.fileExists(atPath: ParakeetModel.v3.directory(under: base).path))
    }

    @Test func transcribingWithoutAModelThrows() async {
        let engine = makeEngine()
        await #expect(throws: ASREngineError.self) {
            try await transcribe(engine)
        }
    }
}

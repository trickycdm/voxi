import Foundation
import FluidAudio

/// FluidAudio Parakeet TDT (CoreML/ANE). Voxi's default engine: better
/// English WER than Whisper large-v3 at ~190x realtime.
///
/// Holds at most one `ParakeetModel` in memory. Load, unload and delete run
/// strictly one at a time in call order.
actor ParakeetEngine: ASREngine {
    typealias SessionLoader = @Sendable (ParakeetModel, URL) async throws -> any ParakeetSession

    nonisolated let id = "parakeet"
    nonisolated let displayName = "Parakeet (FluidAudio)"

    private nonisolated let modelsBase: URL
    private let loadSession: SessionLoader
    private let isOnDisk: @Sendable (ParakeetModel, URL) -> Bool

    private var loaded: (model: ParakeetModel, session: any ParakeetSession)?
    /// Completes when the most recently queued operation has finished.
    private var queueTail: Task<Void, Never>?

    init(
        modelsBase: URL = VoxiPaths.modelsDir(engineID: "parakeet"),
        isOnDisk: @escaping @Sendable (ParakeetModel, URL) -> Bool = { $0.isDownloaded(under: $1) },
        loadSession: @escaping SessionLoader = {
            try await FluidParakeetSession(model: $0, directory: $0.directory(under: $1))
        }
    ) {
        self.modelsBase = modelsBase
        self.isOnDisk = isOnDisk
        self.loadSession = loadSession
    }

    var loadedModel: ParakeetModel? { loaded?.model }

    var isLoaded: Bool { loaded != nil }

    func availableModels() async throws -> [ASRModelInfo] {
        ParakeetModel.allCases.map { model in
            ASRModelInfo(
                id: model.rawValue,
                displayName: model.displayName,
                sizeMB: model.sizeMB,
                isDownloaded: isOnDisk(model, modelsBase),
                isRecommended: model.isRecommended)
        }
    }

    func downloadModel(_ modelID: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let model = ParakeetModel(rawValue: modelID) else {
            throw ASREngineError.downloadFailed("Unknown Parakeet model \(modelID)")
        }
        do {
            _ = try await AsrModels.download(
                to: model.directory(under: modelsBase), version: model.version
            ) { update in
                progress(update.fractionCompleted)
            }
        } catch {
            throw ASREngineError.downloadFailed(String(describing: error))
        }
    }

    func deleteModel(_ modelID: String) async throws {
        guard let model = ParakeetModel(rawValue: modelID) else { return }
        try await enqueue { try await self.performDelete(model) }
    }

    /// Switching models keeps the old one until the new one has loaded, so a
    /// failed load leaves the engine as it was.
    func load(modelID: String) async throws {
        guard let model = ParakeetModel(rawValue: modelID) else {
            throw ASREngineError.modelNotDownloaded(modelID)
        }
        try await enqueue { try await self.performLoad(model) }
    }

    func unload() async {
        try? await enqueue { await self.performUnload() }
    }

    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> String {
        guard let session = loaded?.session else { throw ASREngineError.notLoaded }
        do {
            return try await session.transcribe(samples: samples, language: hints.language)
        } catch {
            throw ASREngineError.transcriptionFailed(String(describing: error))
        }
    }

    // MARK: - Queued operations

    private func enqueue<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let previous = queueTail
        let task = Task {
            await previous?.value
            return try await operation()
        }
        queueTail = Task { _ = await task.result }
        return try await task.value
    }

    private func performLoad(_ model: ParakeetModel) async throws {
        guard isOnDisk(model, modelsBase) else {
            throw ASREngineError.modelNotDownloaded(model.rawValue)
        }
        if loaded?.model == model { return }
        do {
            let session = try await loadSession(model, modelsBase)
            loaded = (model, session)
        } catch {
            throw ASREngineError.transcriptionFailed("Parakeet failed to load: \(error)")
        }
    }

    private func performUnload() {
        loaded = nil
    }

    private func performDelete(_ model: ParakeetModel) throws {
        if loaded?.model == model {
            loaded = nil
        }
        let directory = model.directory(under: modelsBase)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

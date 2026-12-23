import FluidAudio
import Foundation

/// One Parakeet model loaded in memory. The seam that lets `ParakeetEngine`'s
/// loading and switching be tested without CoreML.
protocol ParakeetSession: Sendable {
    func transcribe(samples: [Float], language: String?) async throws -> String
}

/// The production session: a FluidAudio `AsrManager`.
struct FluidParakeetSession: ParakeetSession {
    private let manager: AsrManager

    init(model: ParakeetModel, directory: URL) async throws {
        let models = try await AsrModels.load(from: directory, version: model.version)
        manager = AsrManager(config: .default)
        try await manager.loadModels(models)
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        // The language hint maps to FluidAudio's script-aware token filter
        // where supported.
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(
            samples, decoderState: &state, language: language.flatMap { Language(rawValue: $0) })
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

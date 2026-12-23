import Foundation

struct RefinementContext: Sendable {
    /// Personal-dictionary terms whose spellings must be respected.
    var vocabulary: [String] = []
}

enum RefinerError: Error, LocalizedError {
    case backendUnavailable(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .backendUnavailable(let why): "Refiner backend unavailable: \(why)"
        case .badResponse(let why): "Refiner returned an unusable response: \(why)"
        }
    }
}

/// A pluggable transcript post-processor. Backends: rule-based (always
/// available), two on-device models (bundled llama.cpp, Apple's),
/// an OpenAI-compatible server and the Anthropic API.
protocol Refiner: Sendable {
    var id: String { get }
    var displayName: String { get }

    /// Clean a raw transcript (filler words, punctuation, self-corrections).
    func refine(_ transcript: String, context: RefinementContext) async throws -> String

    /// Cheap connectivity check for the Settings "Test connection" button.
    func testConnection() async throws

    /// Best-effort warm-up, called when recording starts. Must be cheap to
    /// call, must not throw, and may do nothing.
    func prewarm(context: RefinementContext) async
}

extension Refiner {
    func prewarm(context: RefinementContext) async {}
}

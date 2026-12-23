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

/// A pluggable transcript post-processor. Three backends ship in v1:
/// rule-based (always available), OpenAI-compatible local endpoint, Anthropic API.
protocol Refiner: Sendable {
    var id: String { get }
    var displayName: String { get }

    /// Clean a raw transcript (filler words, punctuation, self-corrections).
    func refine(_ transcript: String, context: RefinementContext) async throws -> String

    /// Cheap connectivity check for the Settings "Test connection" button.
    func testConnection() async throws
}

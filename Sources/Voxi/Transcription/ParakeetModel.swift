import FluidAudio
import Foundation

/// The Parakeet models `ParakeetEngine` offers, in catalog order. Both share
/// the v3 tokenizer and decoder; only the weights differ.
///
/// The raw value is both the model ID and the on-disk directory name, which
/// MUST equal the FluidAudio repo folder name: download, load and existence
/// checks all resolve the folder by appending that name to the parent of the
/// directory they're given.
enum ParakeetModel: String, CaseIterable, Sendable {
    case v3 = "parakeet-tdt-0.6b-v3"
    case ultra = "parakeet-ultra"

    var version: AsrModelVersion {
        switch self {
        case .v3: .v3
        case .ultra: .ultra
        }
    }

    var displayName: String {
        switch self {
        case .v3: "Parakeet TDT 0.6B v3"
        case .ultra: "Parakeet Ultra"
        }
    }

    /// CoreML bundles + vocabulary, approximate.
    var sizeMB: Int {
        switch self {
        case .v3: 480
        case .ultra: 630
        }
    }

    var isRecommended: Bool { self == .v3 }

    func directory(under modelsBase: URL) -> URL {
        modelsBase.appendingPathComponent(rawValue, isDirectory: true)
    }

    func isDownloaded(under modelsBase: URL) -> Bool {
        AsrModels.modelsExist(at: directory(under: modelsBase), version: version)
    }
}

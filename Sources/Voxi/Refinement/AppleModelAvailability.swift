import Foundation
import FoundationModels

/// Whether Apple's on-device model can be used on this Mac, and if not, why.
/// Pure apart from `current`, so a Settings screen can explain the reason.
enum AppleModelAvailability: Equatable, Sendable {
    case available
    case macOSTooOld
    case notEnabled
    case notReady
    case deviceNotEligible

    var explanation: String {
        switch self {
        case .available: "Apple's on-device model is ready."
        case .macOSTooOld: "Apple's on-device model needs macOS 26 or later."
        case .notEnabled: "Turn on Apple Intelligence in System Settings."
        case .notReady: "Apple's model is not ready yet. macOS may still be downloading it."
        case .deviceNotEligible: "This Mac does not support Apple Intelligence."
        }
    }

    static var current: AppleModelAvailability {
        guard #available(macOS 26.0, *) else { return .macOSTooOld }
        return AppleModelAvailability(SystemLanguageModel.default.availability)
    }

    @available(macOS 26.0, *)
    init(_ system: SystemLanguageModel.Availability) {
        switch system {
        case .available:
            self = .available
        case .unavailable(.appleIntelligenceNotEnabled):
            self = .notEnabled
        case .unavailable(.deviceNotEligible):
            self = .deviceNotEligible
        case .unavailable:
            self = .notReady // includes reasons added by later systems
        }
    }
}

import Foundation

/// Timing and fallback tallies for `--refine-eval`. The first call is kept
/// apart: it pays for loading the model, which the app does ahead of time.
struct RefineEvalStats: Sendable {
    private(set) var cold: TimeInterval?
    private(set) var warm: [TimeInterval] = []
    private(set) var accepted = 0
    private(set) var rejected = 0
    private(set) var fellBack = 0

    mutating func record(_ elapsed: TimeInterval, outcome: RefinementOutcome) {
        if cold == nil { cold = elapsed } else { warm.append(elapsed) }
        switch outcome.fallback {
        case .none: if outcome.usedLLM { accepted += 1 }
        case .rejected: rejected += 1
        case .failed: fellBack += 1
        }
    }

    /// Nearest-rank percentile; 0 for no samples.
    static func percentile(_ p: Double, of samples: [TimeInterval]) -> TimeInterval {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    var summary: String {
        String(
            format: "cold %.2fs | warm median %.2fs, p90 %.2fs, slowest %.2fs | accepted %d, rejected %d, fell back %d",
            cold ?? 0, Self.percentile(50, of: warm), Self.percentile(90, of: warm),
            warm.max() ?? 0, accepted, rejected, fellBack)
    }
}

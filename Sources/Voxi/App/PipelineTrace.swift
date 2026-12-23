import Foundation

/// Per-dictation stage timings, rendered as one log line. Holds numbers only,
/// so the line is safe to log publicly: transcript content can't get in.
/// Instants are passed in, which keeps the arithmetic testable.
struct PipelineTrace: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// Declaration order is the order in the rendered line.
    enum Stage: String, CaseIterable, Sendable {
        case micStart = "mic"
        case transcribe
        case refine
        case insert
        /// Key release to the insert returning.
        case total
    }

    /// Key release: where `total` is measured from.
    let released: Instant
    var audioSeconds: Double?
    /// Loudest-window and whole-clip RMS (0...1). The silence check uses the
    /// first; logging both shows which quiet clips the average would reject.
    var loudness: (loudest: Float, clip: Float)?
    private(set) var durations: [Stage: Duration] = [:]

    init(released: Instant, micStart: Duration? = nil) {
        self.released = released
        durations[.micStart] = micStart
    }

    mutating func record(_ stage: Stage, from start: Instant, to end: Instant = .now) {
        durations[stage] = start.duration(to: end)
    }

    /// dBFS, floored so digital silence stays printable.
    private static func decibels(_ rms: Float) -> Int { Int((20 * log10(max(rms, 1e-6))).rounded()) }

    /// A stage that never ran shows as "-".
    var line: String {
        let audio = audioSeconds.map { String(format: "%.1fs", $0) } ?? "-"
        let stages = Stage.allCases.map { stage in
            let value = durations[stage].map { "\(Int(($0 / .milliseconds(1)).rounded()))ms" } ?? "-"
            return "\(stage.rawValue) \(value)"
        }
        let level = loudness.map { "\(Self.decibels($0.loudest))dB (clip \(Self.decibels($0.clip))dB)" } ?? "-"
        return "Dictation timing: " + (["audio \(audio)", "level \(level)"] + stages).joined(separator: ", ")
    }
}

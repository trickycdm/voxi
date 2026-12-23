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
    private(set) var durations: [Stage: Duration] = [:]

    init(released: Instant, micStart: Duration? = nil) {
        self.released = released
        durations[.micStart] = micStart
    }

    mutating func record(_ stage: Stage, from start: Instant, to end: Instant = .now) {
        durations[stage] = start.duration(to: end)
    }

    /// A stage that never ran shows as "-".
    var line: String {
        let audio = audioSeconds.map { String(format: "%.1fs", $0) } ?? "-"
        let stages = Stage.allCases.map { stage in
            let value = durations[stage].map { "\(Int(($0 / .milliseconds(1)).rounded()))ms" } ?? "-"
            return "\(stage.rawValue) \(value)"
        }
        return "Dictation timing: " + (["audio \(audio)"] + stages).joined(separator: ", ")
    }
}

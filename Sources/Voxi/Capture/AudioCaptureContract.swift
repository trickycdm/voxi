import Foundation

/// A finished capture: 16 kHz mono Float32 samples plus level stats for the
/// hallucination guard.
struct CapturedAudio: Sendable {
    var samples: [Float]
    var duration: TimeInterval { Double(samples.count) / 16_000 }
    /// Peak absolute sample value over the whole capture.
    var peakLevel: Float
    /// RMS over the whole capture.
    var rmsLevel: Float

    /// RMS of the loudest ~300 ms, so pauses don't dilute quiet speech.
    var loudestWindowRMS: Float { AudioLevelMath.loudestWindowRMS(samples) }

    /// Heuristic: true when the audio is likely silence/noise that Whisper-class
    /// models hallucinate on. Thresholds unit-tested in SignalGuardTests.
    var isLikelySilence: Bool {
        SignalGuard.isLikelySilence(peak: peakLevel, rms: loudestWindowRMS, duration: duration)
    }
}

/// Pure threshold logic, separated for unit testing.
enum SignalGuard {
    enum Verdict: String, Sendable {
        case speech
        case tooShort
        /// Every sample was exactly zero: a dead or muted input, not a quiet one.
        case noSignal
        case tooQuiet
    }

    static let peakThreshold: Float = 0.015
    static let rmsThreshold: Float = 0.004
    /// Anything shorter is too short to contain speech.
    static let minimumDuration: TimeInterval = 0.35

    /// `rms` is the loudest-window RMS, not the whole-clip one.
    static func verdict(peak: Float, rms: Float, duration: TimeInterval) -> Verdict {
        if duration < minimumDuration { return .tooShort }
        if peak == 0 { return .noSignal }
        if peak < peakThreshold || rms < rmsThreshold { return .tooQuiet }
        return .speech
    }

    static func isLikelySilence(peak: Float, rms: Float, duration: TimeInterval) -> Bool {
        verdict(peak: peak, rms: rms, duration: duration) != .speech
    }
}

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: String        // unique device UID
    let name: String
    let isDefault: Bool
}

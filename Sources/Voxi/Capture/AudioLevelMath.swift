import Accelerate
import Foundation

/// Pure level math shared by the capture pipeline, the hallucination guard,
/// and the waveform UI. Separated for unit testing.
enum AudioLevelMath {
    /// Peak absolute sample value. 0 for empty input.
    static func peak(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return vDSP.maximumMagnitude(samples)
    }

    /// Root mean square. 0 for empty input.
    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        return vDSP.rootMeanSquare(samples)
    }

    /// RMS of the loudest 300 ms stretch of 16 kHz audio; whole-input RMS when
    /// shorter than that. The two loudest 20 ms slices of each window are left
    /// out, so a single click can't pass for speech while sustained sound is
    /// barely affected. One pass, holding only one window's slice energies.
    static func loudestWindowRMS(_ samples: [Float]) -> Float {
        let sliceLength = 320     // 20 ms
        let slicesPerWindow = 15  // 300 ms
        let sliceCount = samples.count / sliceLength
        guard sliceCount >= slicesPerWindow else { return rms(samples) }

        var energies = [Float](repeating: 0, count: slicesPerWindow)
        var loudest: Float = 0
        samples.withUnsafeBufferPointer { buffer in
            for slice in 0..<sliceCount {
                let start = slice * sliceLength
                energies[slice % slicesPerWindow] = vDSP.sumOfSquares(
                    UnsafeBufferPointer(rebasing: buffer[start..<start + sliceLength]))
                guard slice >= slicesPerWindow - 1 else { continue }

                var sum: Float = 0
                var first: Float = 0
                var second: Float = 0
                for energy in energies {
                    sum += energy
                    if energy > first {
                        second = first
                        first = energy
                    } else if energy > second {
                        second = energy
                    }
                }
                loudest = max(loudest, sum - first - second)
            }
        }
        return (loudest / Float((slicesPerWindow - 2) * sliceLength)).squareRoot()
    }

    /// dB range mapped onto the 0...1 waveform level. -56 dBFS sits just above
    /// room noise on a decent mic; anything softer is cut to 0, which no display
    /// gain can bring back, so a higher floor hid barely-audible speech.
    /// -6 dBFS (loud speech) maps to 1.
    static let levelFloorDB: Float = -56
    static let levelCeilingDB: Float = -6

    /// Normalize an RMS value to 0...1 for driving the waveform UI.
    /// Logarithmic (dB) mapping so quiet speech is still visible.
    static func normalizedLevel(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        let level = (db - levelFloorDB) / (levelCeilingDB - levelFloorDB)
        return min(1, max(0, level))
    }
}

extension CapturedAudio {
    /// Build a capture from raw 16 kHz mono samples, computing level stats.
    init(samples: [Float]) {
        self.init(
            samples: samples,
            peakLevel: AudioLevelMath.peak(samples),
            rmsLevel: AudioLevelMath.rms(samples)
        )
    }
}

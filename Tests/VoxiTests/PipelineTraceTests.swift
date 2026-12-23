import Testing
@testable import Voxi

@Suite struct PipelineTraceTests {
    @Test func rendersStagesFromInjectedInstants() {
        let released = ContinuousClock.now
        var trace = PipelineTrace(released: released, micStart: .milliseconds(120))
        trace.audioSeconds = 3.24
        trace.loudness = (loudest: 0.01, clip: 0.0035)
        let transcribed = released.advanced(by: .milliseconds(230))
        let refined = transcribed.advanced(by: .milliseconds(12))
        let inserted = refined.advanced(by: .microseconds(45_600))
        trace.record(.transcribe, from: released, to: transcribed)
        trace.record(.refine, from: transcribed, to: refined)
        trace.record(.insert, from: refined, to: inserted)
        trace.record(.total, from: trace.released, to: inserted)

        #expect(trace.durations[.total] == .microseconds(287_600))
        #expect(trace.line ==
            "Dictation timing: audio 3.2s, level -40dB (clip -49dB), mic 120ms, transcribe 230ms, refine 12ms, insert 46ms, total 288ms")
    }

    @Test func missingStagesRenderAsDashes() {
        let trace = PipelineTrace(released: .now)
        #expect(trace.line ==
            "Dictation timing: audio -, level -, mic -, transcribe -, refine -, insert -, total -")
    }
}

import Testing
@testable import Voxi

@Suite struct SignalGuardTests {
    @Test func silenceIsFlagged() {
        #expect(SignalGuard.isLikelySilence(peak: 0.001, rms: 0.0002, duration: 3.0))
    }
    @Test func speechIsNotFlagged() {
        #expect(!SignalGuard.isLikelySilence(peak: 0.4, rms: 0.05, duration: 2.0))
    }
    @Test func tooShortIsFlagged() {
        #expect(SignalGuard.isLikelySilence(peak: 0.5, rms: 0.1, duration: 0.1))
    }
}

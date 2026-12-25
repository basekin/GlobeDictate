import Testing
@testable import GlobeDictateCore

@Test func oneSpokenWindowInALongPauseIsNotSilence() {
    var samples = [Float](repeating: 0.001, count: 16_000 * 10)
    for i in 80_000..<84_000 { samples[i] = i % 2 == 0 ? 0.006 : -0.006 }
    #expect(isSilent(samples))  // the whole-clip check would have dropped it
    #expect(!isSilentThroughout(samples))
    #expect(abs(loudestWindowRMS(samples) - 0.006) < 0.0002)
}

@Test func roomNoiseIsSilentThroughout() {
    let samples = (0..<32_000).map { Float($0 % 2 == 0 ? 0.0035 : -0.0035) }
    #expect(isSilentThroughout(samples))
    #expect(isSilentThroughout([]))
    #expect(loudestWindowRMS([]) == 0)
}

@Test func speechInTheShortLastWindowCounts() {
    let samples = [Float](repeating: 0, count: 4_000) + [Float](repeating: 0.05, count: 1_000)
    #expect(!isSilentThroughout(samples))
}

import Foundation
import Testing
@testable import GlobeDictateCore

private let rate = 16_000.0

private func sine(_ freq: Double, amp: Float, seconds: Double = 2) -> [Float] {
    (0..<Int(rate * seconds)).map { amp * Float(sin(2 * .pi * freq * Double($0) / rate)) }
}

/// 300 Hz tone gated on/off `perSecond` times a second (50% duty), 2 s long.
private func bursts(perSecond: Double, seconds: Double = 2) -> [Float] {
    let tone = sine(300, amp: 0.3, seconds: seconds)
    let period = rate / perSecond
    return tone.enumerated().map { i, s in
        Double(i).truncatingRemainder(dividingBy: period) < period / 2 ? s : 0
    }
}

private func feed(_ e: inout AudioFeatureExtractor, _ samples: [Float], block: Int = 528) -> AudioFeatures {
    var last = AudioFeatures()
    var i = 0
    while i < samples.count {
        last = e.process(Array(samples[i..<min(i + block, samples.count)]))
        i += block
    }
    return last
}

private func bands(_ samples: [Float]) -> [Float] {
    var e = AudioFeatureExtractor()
    let bands = feed(&e, samples).bands
    return (0..<VoiceBands.count).map { bands[$0] }
}

/// The same noise every time, evenly spread over all frequencies.
private func noise(rms: Float, seconds: Double = 1) -> [Float] {
    var random = SplitMix64(state: 1)
    return (0..<Int(rate * seconds)).map { _ in rms * Float(3).squareRoot() * (2 * Float(random.nextUnit()) - 1) }
}

private func inUnitRange(_ f: AudioFeatures) -> Bool {
    f.rate.isFinite && (0...1).contains(f.rate)
        && (0..<8).allSatisfy { f.bands[$0].isFinite && (0...1).contains(f.bands[$0]) }
}

@Test func silenceIsDetected() {
    #expect(isSilent([Float](repeating: 0.001, count: 16000)))
    #expect(!isSilent(sine(440, amp: 0.3)))
    #expect(isSilent([]))
}

// MARK: - Bands

@Test func bandsCoverSpeechEvenly() {
    #expect(abs(VoiceBands.edge(0) - 80) < 0.01 && abs(VoiceBands.edge(VoiceBands.count) - 7_000) < 1)
    let steps = (0..<VoiceBands.count).map { VoiceBands.edge($0 + 1) / VoiceBands.edge($0) }
    #expect(steps.allSatisfy { abs($0 - steps[0]) < 0.001 })
}

@Test(arguments: 0..<VoiceBands.count) func toneLightsItsBand(band: Int) {
    let centre = (VoiceBands.edge(band) * VoiceBands.edge(band + 1)).squareRoot()
    for amplitude in [0.02, 0.1, 0.5] as [Float] {
        let result = bands(sine(Double(centre), amp: amplitude, seconds: 0.5))
        #expect(result[band] > 0.3)
        for other in 0..<VoiceBands.count where other != band {
            #expect(result[other] < 0.35 * result[band], "\(other) at \(centre) Hz")
        }
    }
}

@Test func twoTonesLightTwoRegions() {
    let result = bands(zip(sine(200, amp: 0.1), sine(2_700, amp: 0.02)).map { $0 + $1 })
    #expect(result[1] > 0.4 && result[5] > 0.4)
    #expect(result[0] < 0.2 && result[3] < 0.1 && result[6] < 0.2)
}

@Test func louderIsHigherAndSilenceIsZero() {
    let loudness = [0.003, 0.01, 0.03, 0.1, 0.2].map { bands(sine(400, amp: $0))[2] }
    #expect(zip(loudness, loudness.dropFirst()).allSatisfy { $0 < $1 })
    #expect(bands([Float](repeating: 0, count: 8_000)).allSatisfy { $0 == 0 })
    // Right after speech, too.
    #expect(bands(sine(400, amp: 0.5) + [Float](repeating: 0, count: 2_112)).allSatisfy { $0 == 0 })
}

@Test func quietRoomIsAlmostCalm() {
    #expect(bands(noise(rms: 0.0007)).max()! < 0.15)
}

@Test func bandsDoNotDependOnTheBlockSize() {
    let samples = sine(500, amp: 0.1, seconds: 0.5)
    var a = AudioFeatureExtractor(), b = AudioFeatureExtractor(), c = AudioFeatureExtractor()
    let expected = feed(&a, samples).bands
    #expect(feed(&b, samples, block: 100).bands == expected)
    #expect(feed(&c, samples, block: 8_000).bands == expected)
}

// MARK: - Rate and odd input

@Test func fasterBurstsGiveHigherRate() {
    var a = AudioFeatureExtractor(), b = AudioFeatureExtractor()
    #expect(feed(&b, bursts(perSecond: 6)).rate > feed(&a, bursts(perSecond: 2)).rate)
}

@Test func emptyAndAllZeroInputAreHandled() {
    var e = AudioFeatureExtractor()
    #expect(e.process([]) == AudioFeatures())
    #expect(feed(&e, [Float](repeating: 0, count: 32_000)) == AudioFeatures())
}

@Test func oddInputStaysFiniteAndInRange() {
    var e = AudioFeatureExtractor()
    #expect(inUnitRange(feed(&e, sine(150, amp: 0.4, seconds: 0.5), block: 7)))
    #expect(inUnitRange(feed(&e, sine(150, amp: 0.4, seconds: 3), block: 48_000)))
    #expect(inUnitRange(e.process([Float.nan, 0.1])))
    #expect(inUnitRange(e.process([Float](repeating: .infinity, count: 528))))
    #expect(inUnitRange(e.process([Float](repeating: 1e18, count: 528))))
    // Nothing of it stays behind.
    #expect(feed(&e, [Float](repeating: 0, count: 2_112)).bands == .zero)
}

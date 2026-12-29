import Testing
@testable import GlobeDictateCore

private func speech(_ seconds: Double) -> [Float] {
    (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? 0.1 : -0.1 }
}

private func pause(_ seconds: Double, level: Float = 0) -> [Float] {
    (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? level : -level }
}

private func seconds(_ samples: Int) -> Double { Double(samples) / 16_000 }

/// Room noise or soft speech: the loudness goes up and down by about a third around the level.
private func noise(_ seconds: Double, level: Float) -> [Float] {
    var random = SeededNoise()
    var loudness: Float = 0
    return (0..<Int(seconds * 16_000)).map { index in
        if index % 800 == 0 { loudness = level * .random(in: 0.8...1.15, using: &random) }
        return index % 2 == 0 ? loudness : -loudness
    }
}

private struct SeededNoise: RandomNumberGenerator {
    var state: UInt64 = 7
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 31)
    }
}

/// One word for each 0.3 s that reaches `voice`, like a model that hears nothing in noise.
private func heardWords(in audio: ArraySlice<Float>, voice: Float) -> String {
    (0..<audio.count { abs($0) >= voice } / 4_800).map { "word\($0)" }.joined(separator: " ")
}

/// Feeds a recording in 50 ms steps, answering every request at once.
private func requests(for recording: [Float], cost: Double = 0.1, voice: Float = 0.05) -> [PartialSchedule.Request] {
    requests(for: recording, cost: cost) { heardWords(in: recording[$0.samples], voice: voice) }
}

private func requests(
    for recording: [Float], cost: Double = 0.1, answer: (PartialSchedule.Request) -> String
) -> [PartialSchedule.Request] {
    var schedule = PartialSchedule()
    var made: [PartialSchedule.Request] = []
    for start in stride(from: 0, to: recording.count, by: 777) {
        schedule.hear(Array(recording[start..<min(start + 777, recording.count)]))
        guard let request = schedule.next() else { continue }
        made.append(request)
        schedule.answered(request, text: answer(request), cost: cost)
    }
    return made
}

private extension [PartialSchedule.Request] {
    func count(from start: Double, to end: Double) -> Int {
        count { (start..<end).contains(seconds($0.samples.upperBound)) }
    }
}

@Test func firstRequestWaitsForEnoughSpeechAndTheNextOnlyForNewAudio() {
    let made = requests(for: speech(2))
    #expect(seconds(made[0].samples.count) >= 0.4 && seconds(made[0].samples.count) < 0.5)
    #expect(made.allSatisfy { $0.samples.lowerBound == 0 && $0.isGuess })
    for (a, b) in zip(made, made.dropFirst()) {
        #expect((800...1_600).contains(b.samples.upperBound - a.samples.upperBound))
    }
}

/// A sidecar in trouble is not asked twenty times a second.
@Test func failedAnswerIsFollowedByAPause() {
    var schedule = PartialSchedule()
    var asked: [Int] = []
    for _ in 0..<40 {
        schedule.hear(speech(0.05))
        guard let request = schedule.next() else { continue }
        asked.append(request.samples.upperBound)
        schedule.answered(request, text: "", cost: 0)
    }
    #expect(asked.count > 3)
    for (a, b) in zip(asked, asked.dropFirst()) { #expect(b - a >= 4_800) }
}

@Test func slowAnswersAreFollowedByALongerPause() {
    let made = requests(for: speech(6), cost: 0.6)
    #expect(made.count > 3)
    for (a, b) in zip(made, made.dropFirst()) {
        #expect(b.samples.upperBound - a.samples.upperBound >= 14_400)
    }
}

@Test func guessWithoutNewSpeechIsMarked() {
    let purposes = requests(for: speech(2) + pause(3)).map(\.purpose)
    #expect(purposes.count { $0 == .guess(inPause: true) } == 2)
    #expect(purposes.last == .guess(inPause: true) && purposes.first == .guess(inPause: false))
}

/// The time to correct punctuation further back. The guesses go on, as someone may speak softly.
@Test func pauseWithABreathIsAPause() {
    let made = requests(for: speech(2) + pause(0.8, level: 0.012) + speech(1))
    let paused = made.filter { $0.purpose == .guess(inPause: true) }
    #expect(paused.count > 3)
    #expect(paused.allSatisfy { (2.2...2.9).contains(seconds($0.samples.upperBound)) })
}

/// The mouth closes for a "k" or a "p".
@Test func shortGapInAWordIsNoPause() {
    let made = requests(for: Array(repeating: speech(0.35) + pause(0.15), count: 8).flatMap { $0 })
    #expect(made.count > 20 && made.allSatisfy { $0.purpose == .guess(inPause: false) })
}

@Test func nothingIsAskedDuringSilenceAndItDoesNotPileUp() {
    #expect(requests(for: pause(60, level: 0.002)).isEmpty)
    let made = requests(for: pause(60, level: 0.002) + speech(1))
    #expect(!made.isEmpty && made.allSatisfy { seconds($0.samples.count) < 4 })
}

@Test func longPauseAsksOnlyAFewTimes() {
    let made = requests(for: speech(2) + pause(8))
    #expect(made.count { $0.samples.upperBound > 33_000 } <= 5)
    #expect(made.count { $0.samples.upperBound > 33_000 } >= 2)  // the last word needs two guesses
}

@Test func recordingIsSettledAtAPauseOnceItIsLong() {
    let sentence = speech(4) + pause(0.8)
    let made = requests(for: Array([sentence, sentence, sentence, sentence, sentence].joined()))
    let settling = made.filter { !$0.isGuess }
    #expect(!settling.isEmpty)
    #expect(settling.allSatisfy { $0.purpose == .settle(atPause: true) })
    for request in settling {
        // Cut inside a pause.
        let position = seconds(request.samples.upperBound).truncatingRemainder(dividingBy: 4.8)
        #expect(position > 4.1 && position < 4.75)
    }
    // Only once the user has gone on speaking, so that the guesses know what follows.
    for (request, last) in zip(made.dropFirst(), made) where !request.isGuess {
        #expect(last.samples.upperBound - request.samples.upperBound >= 14_000)
    }
    // Nothing is skipped or done twice.
    var start = 0
    for request in made {
        #expect(request.samples.lowerBound == start)
        if !request.isGuess { start = request.samples.upperBound }
    }
}

@Test func requestsStayShortWithoutAnyPause() {
    let made = requests(for: speech(120))
    #expect(made.allSatisfy { seconds($0.samples.count) <= 25 })
    #expect(made.contains { $0.purpose == .settle(atPause: false) })
}

@Test func failedSettlingIsRepeatedButNotForever() {
    let recording = speech(6) + pause(0.8) + speech(40)
    var schedule = PartialSchedule()
    var longest = 0, settlings = 0
    for start in stride(from: 0, to: recording.count, by: 800) {
        schedule.hear(Array(recording[start..<start + 800]))
        guard let request = schedule.next() else { continue }
        longest = max(longest, request.samples.count)
        if !request.isGuess, schedule.start == 0 { settlings += 1 }
        schedule.answered(request, text: "", cost: 0.1)
    }
    #expect(settlings > 1)
    #expect(schedule.start > 0 && seconds(longest) < 28)
}

@Test func pausesAreFoundInANoisyRoom() {
    let sentence = speech(5) + pause(0.8, level: 0.008)
    let made = requests(for: Array([sentence, sentence, sentence].joined()))
    #expect(made.contains { $0.purpose == .settle(atPause: true) })
}

@Test func onlyAClearLanguageIsGivenOn() {
    var language = SteadyLanguage()
    language.heard("en", isClear: false)
    #expect(language.hint == nil)
    language.heard("tr", isClear: true)
    language.heard("en", isClear: false)
    #expect(language.hint == "tr")
    language.heard("en", isClear: true)
    #expect(language.hint == "en")
}

/// The same audio would have the same answer. The guesses go on, and a later pause is taken.
@Test func failedCutIsNotTriedAgain() {
    let recording = speech(6) + pause(0.8) + speech(5) + pause(0.8) + speech(5)
    let made = requests(for: recording) { $0.isGuess || $0.samples.upperBound > 8 * 16_000 ? "word" : "" }
    let cuts = made.filter { !$0.isGuess }
    #expect(cuts.count == 2 && cuts[0].samples.upperBound < cuts[1].samples.upperBound)
    #expect(cuts.last.map { (11.8...12.6).contains(seconds($0.samples.upperBound)) } == true)
    #expect(made.count(from: 8.2, to: 11) >= 20)
}

/// The model was busy: nothing is known about that cut.
@Test func cutThatWasNotAskedForIsTriedAgain() {
    let recording = speech(6) + pause(0.8) + speech(4)
    let made = requests(for: recording, cost: 0) { $0.isGuess || $0.samples.upperBound > 8 * 16_000 ? "word" : "" }
    #expect(made.count { !$0.isGuess } > 2)
}

// MARK: Noise

/// Steady noise after speech is a pause: some guesses to confirm the last words, then none.
@Test(arguments: [0.0045, 0.006, 0.009, 0.012] as [Float])
func steadyNoiseAfterSpeechIsAskedAboutOnlyAFewTimes(level: Float) {
    for length in [2.0, 6.0, 9.0] {
        let made = requests(for: speech(length) + noise(30, level: level))
        #expect(made.count(from: length + 0.1, to: length + 0.7) >= 3)  // as fast as before
        #expect((3...25).contains(made.count(from: length + 0.1, to: 99)))
        #expect(made.count(from: length + 8, to: 99) <= 2)
    }
}

/// Whisper invents words in noise, now these, now those.
@Test func wordsThatComeAndGoInNoiseDoNotKeepTheGuessesGoing() {
    var count = 0
    let made = requests(for: speech(3) + noise(20, level: 0.006)) { _ in
        count += 1
        return ["one two", "One two.", "one two thank you", "one two you"][count % 4]
    }
    #expect(made.count(from: 7, to: 99) <= 2)
}

/// The first guess with new speech comes as soon as after speech, however long the noise lasted.
@Test(arguments: [0.1, 0.03, 0.014] as [Float], [0.5, 1.5, 3, 20])
func speechAfterNoiseIsAskedAboutAtOnce(level: Float, pause: Double) {
    let made = requests(for: speech(3) + noise(pause, level: 0.006) + noise(2, level: level), voice: level * 0.7)
    let start = 3 + pause
    #expect(made.count(from: start, to: start + 0.11) >= 1)
    #expect(made.count(from: start, to: start + 2) >= 15)
}

/// Speech much softer than before it looks like a pause, but its text goes on.
@Test(arguments: [0, 0.4, 5])
func softSpeechAfterLoudSpeechIsAskedAboutWithoutAGap(pause: Double) {
    let recording = speech(3) + noise(pause, level: 0.002) + noise(8, level: 0.012)
    let made = requests(for: recording, voice: 0.009)
    for second in stride(from: 3 + pause, to: 11 + pause, by: 1) { #expect(made.count(from: second, to: second + 1) >= 7) }
}

@Test func speechInNoiseIsAskedAboutWithoutAGap() {
    let made = requests(for: zip(speech(12), noise(12, level: 0.02)).map { $0 + $1 })
    for second in stride(from: 1.0, to: 12, by: 1) { #expect(made.count(from: second, to: second + 1) >= 7) }
}

/// A tap on the table while nobody speaks must not hide soft speech after it.
@Test func softSpeechIsHeardAfterAKnock() {
    let recording = speech(3) + noise(4, level: 0.006) + speech(0.05) + noise(4, level: 0.006) + noise(1, level: 0.014)
    let made = requests(for: recording, voice: 0.0098)
    #expect(made.count(from: 11.05, to: 11.2) >= 1)
}

/// What is left of the noise is not carried along.
@Test func noiseAfterASettledSegmentDoesNotPileUp() {
    let recording = speech(8) + noise(60, level: 0.006) + speech(1)
    let last = requests(for: recording).last { $0.isGuess }
    #expect(last.map { seconds($0.samples.count) < 4 } == true)
}

/// The same when Whisper hears a word in the noise, so that it is settled as a segment of its own.
@Test func noiseWithAnInventedWordDoesNotPassForSpeech() {
    let recording = speech(8) + noise(100, level: 0.006)
    let made = requests(for: recording) {
        let words = heardWords(in: recording[$0.samples], voice: 0.05)
        return words.isEmpty ? "you" : words
    }
    #expect(made.count(from: 20, to: 99) <= 30)
}

/// The last sound of a word may lie in what counts as silence. It is no measure for what follows.
@Test func softSpeechAfterSilenceIsNotComparedWithTheEndOfTheLastWord() {
    let recording = speech(3) + pause(0.3) + pause(0.05, level: 0.0085) + pause(3.65) + noise(1, level: 0.009)
    let made = requests(for: recording, voice: 0.007)
    #expect(made.count(from: 7, to: 7.15) >= 1)
}

@Test func noiseAtTheEdgeOfSilenceIsAskedAboutOnlyAFewTimes() {
    let made = requests(for: speech(3) + noise(30, level: 0.004))
    #expect(made.count(from: 7, to: 99) <= 6)
}

// MARK: Nobody speaks

/// Like the sidecar with its voice detector: words for what is louder than the noise, else a blank.
private func detected(in audio: ArraySlice<Float>, voice: Float) -> String {
    let words = heardWords(in: audio, voice: voice)
    return words.isEmpty ? PartialSchedule.nobodySpeaks : words
}

@Test(arguments: [0.006, 0.02, 0.05] as [Float])
func noiseBeforeSpeechDoesNotPileUpAndSpeechIsAskedAboutAtOnce(level: Float) {
    let recording = noise(20, level: level) + noise(2, level: level * 1.6)
    let made = requests(for: recording, cost: 0.004) { detected(in: recording[$0.samples], voice: level * 1.25) }
    #expect(made.allSatisfy { seconds($0.samples.upperBound) > 20 || seconds($0.samples.count) < 0.7 })
    #expect(made.allSatisfy { $0.isGuess })
    #expect(made.count(from: 20, to: 20.11) >= 1)
    #expect(made.last.map { seconds($0.samples.lowerBound) > 19 } == true)
}

/// Without a blank as answer, soft speech that is hardly louder than the noise before it is missed.
@Test func softSpeechIsFoundHoweverLongTheNoiseLasted() {
    let recording = speech(8) + noise(30, level: 0.006) + noise(2, level: 0.0075)
    let made = requests(for: recording, cost: 0.004) { request in
        // The speech at the end differs from the noise by its sound.
        request.samples.upperBound > 38 * 16_000 + 4_800 ? "word" : detected(in: recording[request.samples], voice: 0.05)
    }
    #expect(made.count(from: 38.3, to: 40) >= 10)
}

/// A word before the noise is not forgotten with it.
@Test func speechBeforeTheNoiseIsKept() {
    let recording = noise(3, level: 0.006) + speech(1) + noise(1.5, level: 0.006)
    let made = requests(for: recording) { detected(in: recording[$0.samples], voice: 0.05) }
    #expect(made.last.map { (2.0...3.0).contains(seconds($0.samples.lowerBound)) } == true)
}

/// A breath is too short for a pause, but a guess tells for how long it has been quiet.
@Test func guessTellsForHowLongItHasBeenQuiet() {
    let all = requests(for: speech(3) + pause(0.15) + speech(0.05))
    #expect(all.contains { $0.isGuess && $0.quiet >= 1_600 && $0.quiet <= 2_400 && $0.purpose == .guess(inPause: false) })
    #expect(requests(for: speech(3)).allSatisfy { $0.quiet == 0 })
}

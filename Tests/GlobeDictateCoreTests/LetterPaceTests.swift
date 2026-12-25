import Testing
@testable import GlobeDictateCore

/// Types everything that is due, as the typer does. Returns the time and number of letters of each key.
private func type(_ pace: inout LetterPace, count: Int, from start: Double, until end: Double = .infinity) -> [(time: Double, letters: Int)] {
    var keys: [(time: Double, letters: Int)] = []
    var left = count, now = start
    while left > 0, now < end {
        let step = pace.step(left: left, now: now)
        keys.append((now, step.letters))
        left -= step.letters
        now += step.pause
    }
    return keys
}

@Test func lettersComeOneByOneOverTheTimeUntilMoreIsExpected() {
    var pace = LetterPace()
    pace.expect(8, waiting: 0, within: 0.2, now: 10)
    let keys = type(&pace, count: 8, from: 10)
    #expect(keys.map(\.letters) == Array(repeating: 1, count: 8))
    #expect(keys[0].time == 10)
    #expect(keys.last!.time > 10.12 && keys.last!.time <= 10.2)
}

@Test func fewLettersAreNotDraggedOut() {
    var pace = LetterPace()
    pace.expect(2, waiting: 0, within: 0.3, now: 0)
    #expect(type(&pace, count: 2, from: 0)[1].time <= 0.05)
}

@Test func manyLettersShareKeysSoThatChecksStayBounded() {
    var pace = LetterPace()
    pace.expect(100, waiting: 0, within: 0.2, now: 0)
    let keys = type(&pace, count: 100, from: 0)
    #expect(keys.map(\.letters).reduce(0, +) == 100)
    #expect(keys.count <= 16)
    #expect(keys.last!.time <= 0.21)
}

@Test func lagIsBoundedWhateverIsExpected() {
    var pace = LetterPace()
    pace.expect(60, waiting: 0, within: 5, now: 0)
    #expect(type(&pace, count: 60, from: 0).last!.time <= LetterPace.longestLag)
}

/// New text does not give the old letters more time.
@Test func earlierLettersKeepTheirTime() {
    var pace = LetterPace()
    pace.expect(10, waiting: 0, within: 0.2, now: 0)
    let first = type(&pace, count: 10, from: 0, until: 0.1).map(\.letters).reduce(0, +)
    #expect(first < 10)
    pace.expect(10 - first + 5, waiting: 10 - first, within: 0.3, now: 0.1)
    var typed = first
    for key in type(&pace, count: 10 - first + 5, from: 0.1) where key.time < 0.2 { typed += key.letters }
    #expect(typed >= 10)
}

@Test func everythingComesAtOnceWhenItIsLate() {
    var pace = LetterPace()
    pace.expect(10, waiting: 0, within: 0.2, now: 0)
    #expect(pace.step(left: 9, now: 0.5).letters == 9)
}

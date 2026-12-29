import Foundation

/// Decides when to ask for a guess at a recording that is still going on, and at which part of it.
///
/// Guesses cover the audio since the last settled pause, so that their cost stays bounded. The
/// audio is measured once, as it comes in.
public struct PartialSchedule: Sendable {
    public struct Request: Equatable, Sendable {
        public enum Purpose: Equatable, Sendable {
            /// In a pause, the last guess had all of the speech already.
            case guess(inPause: Bool)
            /// The segment ends here; the next one starts at its end.
            case settle(atPause: Bool)
        }

        /// Positions in the whole recording.
        public var samples: Range<Int>
        public var purpose: Purpose
        /// For how many samples it has been quiet at the end of what was heard; a breath is enough.
        public var quiet = 0

        public var isGuess: Bool { if case .guess = purpose { true } else { false } }
    }

    /// The text of an answer when nobody speaks in the audio (whisper_server.py). Finding that out
    /// takes a few milliseconds, as Whisper is not asked.
    public static let nobodySpeaks = " "

    private static let second = 16_000
    /// One guess follows the other while there is speech, or the text could not keep up with it.
    private static let shortestInterval = 0.05
    private static let intervalAfterFailure = 0.3
    /// A slow Mac needs its GPU for other things as well; there, the model is idle for a part of the time.
    private static let slowAnswer = 0.35
    private static let intervalPerSlowAnswer = 1.5
    private static let shortest = second * 2 / 5
    /// From this length on, a segment is settled at its latest pause. Guesses at less than 6 s are
    /// much quicker (whisper_server.py).
    private static let settleLength = 7 * second
    /// At this length it is settled anywhere. Whisper hears 30 s at once.
    private static let longest = 24 * second
    /// Without a usable answer the segment is given up at this length, or the cost would grow.
    private static let hopeless = 28 * second
    private static let earliestCut = 4 * second
    /// What is kept of audio without speech, in case a word is just beginning.
    private static let beginning = second / 2

    /// The audio is measured in blocks of 50 ms.
    private static let block = second / 20
    private static let pauseBlocks = 10
    /// A pause is a good place to settle once the guesses had a second of what follows.
    private static let blocksAfterPause = 20
    /// As in `isSilentThroughout`: 250 ms below this level are silent.
    private static let silentBlocks = 5
    private static let silence: Float = 0.004
    /// Below this part of the loudest block it is quiet, even in a noisy room.
    private static let quietPart: Float = 0.15
    /// The first guess with all of the speech needs a second to agree with; one more to spare.
    private static let guessesInQuiet = 2
    /// Quiet that is not silent, as in a noisy room: without news, the guesses go on for so long,
    /// then with a pause between them, and then no more.
    private static let quickQuiet = second
    private static let quietInterval = second / 2
    private static let longestQuiet = second * 5 / 2
    /// So much louder than what the last guess heard, someone may be speaking again.
    private static let rise: Float = 1.5

    /// Where the current segment starts, on a block boundary.
    public private(set) var start = 0
    /// How much of the recording was measured.
    public private(set) var heard = 0
    /// Mean squares of the blocks since `start`.
    private var powers: [Float] = []
    private var rest: [Float] = []
    private var askedUpTo = 0
    private var quietGuesses = 0
    /// A cut up to here had no usable answer, and would not have one the next time either.
    private var failedCut = 0
    /// Up to where there was speech, a louder moment or a new text.
    private var newsAt = 0
    /// The texts of the current segment since the last speech.
    private var texts: Set<String> = []
    /// Mean square of the loudest block that the last guess was the first to hear.
    private var lastPower: Float = 0
    /// The loudest block of the settled segments, or their noise would pass for speech in the next.
    private var settledPower: Float = 0
    private var interval = Int(shortestInterval * Double(second))

    public init() {}

    /// The next piece of the recording.
    public mutating func hear(_ samples: [Float]) {
        heard += samples.count
        rest += samples
        var position = 0
        while rest.count - position >= Self.block {
            let block = rest[position..<position + Self.block]
            powers.append(block.reduce(0) { $0 + $1 * $1 } / Float(Self.block))
            position += Self.block
        }
        rest.removeFirst(position)
    }

    /// Call only while no request is under way.
    public mutating func next() -> Request? {
        guard heard - max(askedUpTo, start) >= interval, heard - start >= Self.shortest else { return nil }
        guard !isSilent(powers[...]) else {
            drop(powers.count - Self.beginning / Self.block)
            return nil
        }
        if let cut = cut() {
            askedUpTo = heard
            return Request(samples: start..<start + cut.block * Self.block, purpose: .settle(atPause: cut.isPause))
        }
        let asked = max(0, askedUpTo - start) / Self.block
        let unheard = powers[min(asked, max(0, powers.count - Self.silentBlocks))...]
        // Breaths and noise are not silent, but no speech either.
        let isInPause = isSilent(unheard, below: quiet(comparedWith: powers.max() ?? 0))
        if isSilent(unheard) {
            guard quietGuesses < Self.guessesInQuiet else { return nil }
            quietGuesses += 1
        } else {
            let loudest = max(settledPower, powers.max() ?? 0)
            let isSteady = isSilent(unheard, below: quiet(comparedWith: loudest))
                && (unheard.max() ?? 0) <= lastPower * Self.rise * Self.rise
            if isSteady {
                let steady = heard - newsAt
                guard steady < Self.quickQuiet
                    || steady < Self.longestQuiet && heard - askedUpTo >= Self.quietInterval
                else {
                    dropNoise(comparedWith: loudest)
                    return nil
                }
            } else {
                newsAt = heard
                texts = []
            }
            quietGuesses = 0
        }
        // The end of a word may lie in what counts as silent.
        lastPower = min(unheard.max() ?? 0, isSilent(unheard) ? Self.silence * Self.silence : .infinity)
        askedUpTo = heard
        let level = quiet(comparedWith: powers.max() ?? 0)
        let quietBlocks = powers.reversed().prefix { $0 < level * level }.count
        return Request(samples: start..<heard, purpose: .guess(inPause: isInPause), quiet: quietBlocks * Self.block)
    }

    /// `text` is empty if there is no usable answer, and `cost` is the time it took. After a settled
    /// segment the next one begins; without a usable answer it is asked about again.
    public mutating func answered(_ request: Request, text: String, cost: TimeInterval) {
        guard text != Self.nobodySpeaks else {
            // Listening goes on, however steady the noise is: speech in it may be soft.
            newsAt = heard
            texts = []
            interval = Int(Self.shortestInterval * Double(Self.second))
            drop((request.samples.upperBound - start - Self.beginning) / Self.block)
            return
        }
        let isUsable = !text.isEmpty
        let pause = cost > Self.slowAnswer ? cost * Self.intervalPerSlowAnswer
            : isUsable ? Self.shortestInterval : Self.intervalAfterFailure
        interval = Int(pause * Double(Self.second))
        if request.isGuess {
            // Whisper goes back and forth between texts; only one it did not have yet is news.
            if isUsable, texts.insert(text.wordKey).inserted { newsAt = request.samples.upperBound }
            return
        }
        guard isUsable || askedUpTo - start >= Self.hopeless else {
            // Without a cost it was not even asked for, as the model was busy.
            if cost > 0 { failedCut = request.samples.upperBound }
            return
        }
        let blocks = (request.samples.upperBound - start) / Self.block
        let power = powers[..<blocks].max() ?? 0
        if power > settledPower * Self.quietPart * Self.quietPart { settledPower = power }
        texts = []
        drop(blocks)
        askedUpTo = start
        quietGuesses = 0
    }

    private mutating func drop(_ blocks: Int) {
        guard blocks > 0 else { return }
        powers.removeFirst(blocks)
        start += blocks * Self.block
    }

    /// While no guess found words in the segment and all of it is quiet, only its end is kept.
    private mutating func dropNoise(comparedWith loudest: Float) {
        let quiet = quiet(comparedWith: loudest)
        guard texts.isEmpty, powers.allSatisfy({ $0 < quiet * quiet }) else { return }
        drop(powers.count - Self.beginning / Self.block)
    }

    /// Whether no 250 ms of it reach the level.
    private func isSilent(_ powers: ArraySlice<Float>, below level: Float = silence) -> Bool {
        let count = min(Self.silentBlocks, powers.count)
        guard count > 0 else { return true }
        return (powers.startIndex...powers.endIndex - count).allSatisfy { first in
            powers[first..<first + count].reduce(0, +) / Float(count) < level * level
        }
    }

    /// Below this level nobody speaks, compared with the loudest moment.
    private func quiet(comparedWith loudest: Float) -> Float { max(Self.silence, loudest.squareRoot() * Self.quietPart) }

    private func cut() -> (block: Int, isPause: Bool)? {
        let length = powers.count * Self.block
        guard length >= Self.settleLength else { return nil }
        let quiet = quiet(comparedWith: powers.max() ?? 0)
        let earliest = Self.earliestCut / Self.block + Self.pauseBlocks
        let latest = length < Self.longest ? powers.count - Self.blocksAfterPause : powers.count
        for end in stride(from: latest, through: earliest, by: -1)
        where start + end * Self.block > failedCut + Self.pauseBlocks * Self.block
            && powers[end - Self.pauseBlocks..<end].allSatisfy({ $0 < quiet * quiet })
            && (length >= Self.longest || !isSilent(powers[end...])) {
            return (end - Self.pauseBlocks / 2, true)
        }
        guard length >= Self.longest else { return nil }
        // The quietest moment of the second half, but not the word being spoken.
        let candidates = powers.count / 2..<powers.count - Self.pauseBlocks
        return (candidates.min { powers[$0] < powers[$1] } ?? candidates.lowerBound, false)
    }
}

/// The language that was last heard clearly in a recording. What is unclear, such as a hum or a single
/// foreign word, does not change it.
public struct SteadyLanguage: Sendable {
    public private(set) var hint: String?

    public init() {}

    public mutating func heard(_ language: String, isClear: Bool) {
        if isClear { hint = language }
    }
}

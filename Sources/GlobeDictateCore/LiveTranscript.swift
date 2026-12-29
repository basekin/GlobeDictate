import Foundation

/// Decides what may be shown of a recording that is still going on, from repeated guesses at it.
///
/// The text runs along with the speech: a new guess is shown at once, also the word that is still
/// being spoken. Only its last word waits for the next guess, which must agree on its letters, as
/// Whisper likes to complete a sentence that is cut off; after a pause, where it may take a breath
/// for a word, so do all new words. The last word is corrected as soon as a guess has more to say
/// there. Words further back stay calm: they change only once three guesses in a row agree on another.
///
/// The punctuation after the last word waits for the next word, because every guess ends its text
/// with a full stop. Differences in case and punctuation further back wait for a pause in the
/// speech, or for three guesses in a row if they are not far, as correcting them deletes everything
/// after them. No correction deletes more than `LiveTypingPlan.maxDeletions`; a word further back
/// stays as it is, and the text goes on at its end.
///
/// The exception is the final text of the beginning of the recording, if it is known while the user
/// still speaks (`fix`): it replaces the settled segments from their first other word on, however
/// far back that is. Whoever types the text decides when so much may be deleted.
public struct LiveTranscript: Sendable {
    /// What should be in the user's app now.
    public var text: String {
        guard let correction else { return live }
        let rest = settled.split(separator: " ").dropFirst(correction.replaced).map(String.init)
        return Self.joined((correction.words + rest).joined(separator: " "), shown)
    }

    /// The same without the final text of the beginning.
    private var live: String { Self.joined(settled, shown) }

    private static let cheapDeletions = 12
    /// The limit for a case or punctuation mark that keeps coming.
    private static let fairDeletions = 40
    /// So many guesses in a row must agree on another word further back.
    private static let objectionsNeeded = 3

    /// So many words at the end of a segment may be others than the ones shown.
    private static let longestUnclearEnd = 3
    /// So many equal words in a row show where the final text of the beginning ends in the segments.
    private static let wordsAtSeam = 2
    /// The last words of the final text may be others than the ones shown; so many are left for the next time.
    private static let longestOpenEnd = 12
    /// A segment and the final text do not end at the same word.
    private static let seamSlack = 2
    /// A segment that ends so little behind the final text ends with the same word, if it was quiet until there.
    private static let seamLag = 1_600

    /// The text of the finished segments.
    private var settled = ""
    /// What is shown of the current segment, and its words.
    private var shown = ""
    private var words: [String] { shown.split(separator: " ").map(String.init) }
    private var previousGuess: [String] = []
    /// No new word was shown since the last pause.
    private var isAfterPause = true
    /// Another word than the one shown at this place, and how many guesses in a row had it.
    private var objection: (place: Int, word: String, count: Int)?
    /// The same for a word that differs only in case or punctuation.
    private var respelling: (place: Int, word: String, count: Int)?
    /// The first word of the segment as a guess had it that also heard what came before.
    private var opening: String?
    /// Where the settled segments end in the recording, in samples, and how many words were settled by then.
    private var marks: [(position: Int, words: Int)] = []
    /// The final text of the recording up to `end`, until the segments are settled that far.
    private var prepared: (words: [String], end: Int, quietFrom: Int?)?
    /// What stands in place of so many settled words: the final text of them.
    private var correction: (replaced: Int, words: [String])?

    /// Why a guess brought nothing new although it is longer. The words are for the journal.
    public enum Hold: String, Sendable {
        /// Another word far back is accepted, but nothing shows where the text goes on.
        case rejectedNoJoint = "rejected-no-joint"
        /// Another word far back is not accepted yet, and the end of what is shown is another one as well.
        case disputedEndDiffers = "disputed-end-differs"
        case waitsForNextGuess = "waits-for-next-guess"
        case inPause = "in-pause"
        case guessNotGrowing = "guess-not-growing"
    }

    /// Set by the last guess; `behind`: how many letters it is ahead. A word or so is no reason to tell.
    public private(set) var held: (reason: Hold, behind: Int)?
    private static let heldFrom = 15

    public init() {}

    /// A guess at the current segment. An empty one says nothing.
    public mutating func add(_ guess: String, inPause: Bool = false) {
        let guess = opened(TypableText.clean(guess).split(separator: " ").map(String.init))
        guard !guess.isEmpty else { return }
        let previous = previousGuess, count = words.count, shownBefore = shown
        previousGuess = guess
        let isDisputed = isDisputed(guess)
        if !previous.isEmpty, !isDisputed { showAgreed(guess, previous, inPause: inPause) }
        if words.count > count { isAfterPause = false }
        if inPause {
            isAfterPause = true
        } else {
            // While a word further back is disputed, the text still goes on after it.
            showUnfinished(isDisputed ? asShown(guess) : guess, isDisputed ? asShown(previous) : previous)
            if words.count > count { isAfterPause = false }
        }
        let behind = guess.joined(separator: " ").count - shown.count
        held = shown.count > shownBefore.count || behind < Self.heldFrom ? nil : (hold(guess, previous, isDisputed: isDisputed, inPause: inPause), behind)
    }

    private func hold(_ guess: [String], _ previous: [String], isDisputed: Bool, inPause: Bool) -> Hold {
        if guess == previous { return .guessNotGrowing }
        if isDisputed { return .disputedEndDiffers }
        if (objection?.count ?? 0) >= Self.objectionsNeeded { return .rejectedNoJoint }
        return inPause ? .inPause : .waitsForNextGuess
    }

    /// Whether the guess has another word further back than the last one, and it is too early to
    /// believe it.
    private mutating func isDisputed(_ guess: [String]) -> Bool {
        let old = words
        let common = commonPrefixCount(old.map(\.wordKey), guess.map(\.wordKey))
        guard common < old.count - 1, common < guess.count else {
            objection = nil
            return false
        }
        // "Sen de" and "sende" change places from guess to guess. That can wait for the final text.
        if wordsBesideShown(in: guess) != nil { return true }
        let word = guess[common].wordKey
        // The word may still be growing.
        let isSame = objection.map { $0.place == common && ($0.word.hasPrefix(word) || word.hasPrefix($0.word)) } ?? false
        let count = isSame ? (objection?.count ?? 0) + 1 : 1
        objection = (common, word, count)
        return count < Self.objectionsNeeded
    }

    /// How many words of the guess have the same letters as all shown words but the last.
    private func wordsBesideShown(in guess: [String]) -> Int? {
        let letters = words.dropLast().map(\.wordKey).joined()
        var length = 0
        for (index, word) in guess.enumerated() where length < letters.count {
            length += word.wordKey.count
            if length == letters.count { return guess[...index].map(\.wordKey).joined() == letters ? index + 1 : nil }
        }
        return nil
    }

    /// The guess with the shown words in place of its own, if it goes on after the last one of them.
    private func asShown(_ guess: [String]) -> [String] {
        let old = words
        if let count = wordsBesideShown(in: guess) { return old.dropLast() + guess[count...] }
        // The other word may be two words, so that the places of the later ones differ.
        // And the last word may be another one now, so the ones just before it count.
        let oldKeys = old.map(\.wordKey), guessKeys = guess.map(\.wordKey)
        if let place = place(ofWord: old.count - 1, of: oldKeys, in: guessKeys) { return old.dropLast() + guess[place...] }
        if let place = place(ofWord: old.count - 2, of: oldKeys, in: guessKeys) { return old.dropLast() + guess[(place + 1)...] }
        return []
    }

    /// Where the shown word is in the guess: where the most words before it are the same as well, as
    /// common words come more than once. nil if two places are as good, or only the word is the same and
    /// it is not in the same place.
    private func place(ofWord index: Int, of shown: [String], in guess: [String]) -> Int? {
        guard index >= 0 else { return nil }
        var best: (place: Int, length: Int)?, isUnclear = false
        for place in guess.indices where guess[place] == shown[index] {
            var length = 1
            while length <= min(index, place), guess[place - length] == shown[index - length] { length += 1 }
            if length > best?.length ?? 0 {
                best = (place, length)
                isUnclear = false
            } else if length == best?.length {
                isUnclear = true
            }
        }
        guard let best, !isUnclear, best.length > 1 || best.place == index else { return nil }
        return best.place
    }

    private mutating func showAgreed(_ guess: [String], _ previous: [String], inPause: Bool) {
        var agreed = commonPrefixCount(guess.map(\.wordKey), previous.map(\.wordKey))
        if agreed > 0, [guess, previous].contains(where: { $0.count == agreed && Self.isCutOff($0[agreed - 1]) }) {
            agreed -= 1
        }
        let isExact = commonPrefixCount(guess, previous) >= agreed - 1
        let limit = inPause && guess == previous ? LiveTypingPlan.maxDeletions
            : isRespelled(guess) ? Self.fairDeletions : Self.cheapDeletions
        show(Array(guess[..<agreed]), isExact: isExact, limit: limit)
    }

    /// Whether several guesses in a row had the same other case or punctuation before the last word.
    private mutating func isRespelled(_ guess: [String]) -> Bool {
        let place = commonPrefixCount(words, guess)
        guard place < words.count - 1, place < guess.count else {
            respelling = nil
            return false
        }
        let isSame = respelling.map { $0.place == place && $0.word == guess[place] } ?? false
        let count = isSame ? (respelling?.count ?? 0) + 1 : 1
        respelling = (place, guess[place], count)
        return count >= Self.objectionsNeeded
    }

    /// The part of the guess that is not shown yet, up to the word being spoken.
    private mutating func showUnfinished(_ guess: [String], _ previous: [String]) {
        let old = words
        let common = commonPrefixCount(old.map(\.wordKey), guess.map(\.wordKey))
        let isRejected = (objection?.count ?? 0) >= Self.objectionsNeeded
        guard common >= old.count - 1 || isRejected, common < guess.count else { return }

        // A mark for cut off speech means that the letters before it were heard.
        let sure = isAfterPause ? common : guess.count - (Self.isCutOff(guess[guess.count - 1]) ? 0 : 1)
        var new = Array(guess[common..<sure])
        if sure < guess.count, sure < previous.count,
           commonPrefixCount(guess.map(\.wordKey), previous.map(\.wordKey)) >= sure {
            let letters = Self.commonLetters(guess[sure], previous[sure])
            if !letters.isEmpty { new.append(letters) }
        }
        guard let first = new.first else { return }

        var kept = Array(old[..<common])
        if common < old.count {
            // Not back and forth between two versions of a word: only if there is more to it.
            let isLonger = Self.withoutEnding(first).lowercased().hasPrefix(Self.withoutEnding(old[common]).lowercased())
            guard isLonger || isRejected || guess.count > common + 1 else { return }
        } else {
            kept = Self.punctuated(old, as: guess)
        }
        let text = Self.withoutEnding((kept + new).joined(separator: " "))
        if TextEdit(from: shown, to: text).deletions <= LiveTypingPlan.maxDeletions {
            shown = text
        } else if let joined = LiveTypingPlan.joined(shown, with: text, isCalm: true, isLive: true) {
            // The word stays wrong, or nothing more would be shown until the segment ends.
            shown = joined
        }
    }

    /// The current segment is over, and this is its text; what follows are guesses at the next one.
    ///
    /// Its end lies in the past, so the words shown after it belong to the next segment already. The
    /// guesses that had both know better how one leads to the other: whether a sentence ends there
    /// or only a comma follows. Without them, and without a pause, the last punctuation is made up.
    ///
    /// `position`: where it ends in the recording, in samples; needed for `fix`.
    public mutating func settle(_ final: String, atPause: Bool, at position: Int? = nil) {
        settleSegment(final, atPause: atPause)
        guard let position else { return }
        marks.append((position, settled.split(separator: " ").count))
        correct()
    }

    /// The final text of the recording from its beginning up to `end`, in samples. It takes the place
    /// of the settled segments from the first word on that is another one; before that word, case and
    /// punctuation stay as they were shown, as correcting them would delete everything after them.
    /// If the segments are not settled that far, it waits until they are.
    ///
    /// `quietFrom`: nobody spoke from there to `end`. A segment that ends in that silence ends with the
    /// same word, which tells the place where the words do not: after a change of language the
    /// guesses have others.
    public mutating func fix(_ final: String, upTo end: Int, quietFrom: Int? = nil) {
        let words = TypableText.clean(final).split(separator: " ").map(String.init)
        guard !words.isEmpty, end > prepared?.end ?? 0 else { return }
        prepared = (words, end, quietFrom)
        correct()
    }

    /// The final text may not begin with what `fix` got: nothing more is corrected with it. What is
    /// corrected stays, as the end compares all of it with the final text anyway.
    public mutating func doubt() {
        prepared = nil
    }

    private mutating func correct() {
        guard let prepared else { return }
        guard let after = marks.firstIndex(where: { $0.position >= prepared.end }) else { return correctAtSilence() }
        let old = settled.split(separator: " ").map(String.init), final = prepared.words
        let oldKeys = old.map(\.wordKey), finalKeys = final.map(\.wordKey)
        // The final text ends in this segment. Equal words elsewhere are not its end.
        let earliest = max(Self.wordsAtSeam, correction?.replaced ?? 0, (after > 0 ? marks[after - 1].words : 0) - Self.seamSlack)
        let latest = min(old.count, marks[after].words + Self.seamSlack)
        guard earliest <= latest else { return }
        for taken in stride(from: final.count, through: max(Self.wordsAtSeam, final.count - Self.longestOpenEnd), by: -1) {
            let seam = finalKeys[(taken - Self.wordsAtSeam)..<taken]
            let places = (earliest...latest).filter { oldKeys[($0 - Self.wordsAtSeam)..<$0].elementsEqual(seam) }
            // Twice in one segment: one of them would lose words or double them.
            guard places.count == 1, let replaced = places.first else { continue }
            // What an earlier correction made of the beginning, and the words since as they are shown.
            let shown = correction.map { $0.words + old[$0.replaced..<replaced] } ?? Array(old[..<replaced])
            let same = commonPrefixCount(shown.map(\.wordKey), Array(finalKeys[..<taken]))
            if same < taken || same < shown.count {
                correction = (replaced, Array(shown[..<same] + final[same..<taken]))
            } else if correction != nil {
                correction = (replaced, shown)
            }
            self.prepared = nil
            marks.removeFirst(after)
            return
        }
        correctAtSilence()
    }

    /// Without equal words: the segment that ends in the silence before the end of the final text.
    private mutating func correctAtSilence() {
        guard let prepared, let quietFrom = prepared.quietFrom,
              let mark = marks.firstIndex(where: { (quietFrom...prepared.end + Self.seamLag).contains($0.position) }),
              marks[mark].words >= correction?.replaced ?? 0 else { return }
        let old = settled.split(separator: " ").map(String.init), final = prepared.words, replaced = marks[mark].words
        let shown = correction.map { $0.words + old[$0.replaced..<replaced] } ?? Array(old[..<replaced])
        let same = commonPrefixCount(shown.map(\.wordKey), final.map(\.wordKey))
        if same < final.count || same < shown.count { correction = (replaced, Array(shown[..<same] + final[same...])) }
        self.prepared = nil
        marks.removeFirst(mark)
    }

    private mutating func settleSegment(_ final: String, atPause: Bool) {
        var final = opened(TypableText.clean(final).split(separator: " ").map(String.init))
        opening = nil
        previousGuess = []
        objection = nil
        respelling = nil
        let old = words
        guard !final.isEmpty else {
            settled = live
            shown = ""
            return
        }
        let end = Self.end(of: final, in: old) ?? old.count
        let rest = old[end...].joined(separator: " ")
        if !rest.isEmpty {
            if final[final.count - 1].wordKey == old[end - 1].wordKey { final[final.count - 1] = old[end - 1] }
            opening = old[end]
        }
        let clean = final.joined(separator: " ")
        var ended = !rest.isEmpty ? clean : !atPause || Self.isCutOff(final[final.count - 1]) ? Self.withoutEnding(clean) : clean

        let new = Self.joined(ended, rest)
        if TextEdit(from: shown, to: new).deletions > LiveTypingPlan.maxDeletions {
            // Too much to correct. The final text decides.
            if let joined = LiveTypingPlan.joined(shown, with: new), joined.hasSuffix(rest) {
                settled = Self.joined(settled, String(joined.dropLast(rest.count)).trimmingCharacters(in: .whitespaces))
                shown = rest
                if rest.isEmpty { isAfterPause = true }
                return
            }
            let kept = old[..<end].joined(separator: " ")
            ended = rest.isEmpty ? kept + ended.dropFirst(Self.withoutEnding(ended).count) : kept
        }
        settled = Self.joined(settled, ended)
        shown = rest
        if rest.isEmpty { isAfterPause = true }
    }

    /// How many of the shown words the text covers: they end with its last word. There may be one or
    /// two more or fewer of them, as words are written together or apart.
    private static func end(of text: [String], in shown: [String]) -> Int? {
        guard let last = text.last?.wordKey else { return nil }
        if let end = [0, -1, 1, -2, 2].map({ text.count + $0 })
            .first(where: { $0 > 0 && $0 <= shown.count && shown[$0 - 1].wordKey == last }) { return end }
        // The last word is another one now, or more words differ: count on from the last equal words.
        let common = commonWords(shown.map(\.wordKey), text.map(\.wordKey))
        guard let equal = common.indices.last(where: {
            $0 > 0 && common[$0].old == common[$0 - 1].old + 1 && common[$0].new == common[$0 - 1].new + 1
        }) else { return nil }
        let left = text.count - 1 - common[equal].new
        return left <= longestUnclearEnd ? min(shown.count, common[equal].old + 1 + left) : nil
    }

    private static func joined(_ first: String, _ second: String) -> String {
        first.isEmpty || second.isEmpty ? first + second : first + " " + second
    }

    /// `limit`: how much may be deleted only for case and punctuation.
    private mutating func show(_ new: [String], isExact: Bool, limit: Int) {
        let old = words
        // Nothing in the guesses speaks against the words that are shown beyond them.
        let isWithinShown = commonPrefixCount(old.map(\.wordKey), new.map(\.wordKey)) == new.count
        let new = isWithinShown ? new + old.dropFirst(new.count) : new
        let common = commonPrefixCount(old.map(\.wordKey), new.map(\.wordKey))

        let replaced = Self.withoutEnding(new.joined(separator: " "))
        let deletions = TextEdit(from: shown, to: replaced).deletions
        if common < old.count ? deletions <= LiveTypingPlan.maxDeletions : isExact && deletions <= limit {
            shown = replaced
        } else if common == old.count {
            shown = Self.withoutEnding((Self.punctuated(old, as: new) + new[common...]).joined(separator: " "))
        } else if new.count > old.count, new[old.count - 1].wordKey == old[old.count - 1].wordKey {
            // Too far back to correct. The final text decides.
            shown = Self.withoutEnding((old + new[old.count...]).joined(separator: " "))
        }
    }

    /// The last of the shown words with the punctuation that was held back until a word followed.
    private static func punctuated(_ shown: [String], as guess: [String]) -> [String] {
        guard let last = shown.last, guess.count >= shown.count, guess[shown.count - 1].hasPrefix(last) else { return shown }
        return shown.dropLast() + [guess[shown.count - 1]]
    }

    /// On its own, a segment always begins with a capital.
    private func opened(_ words: [String]) -> [String] {
        guard let opening, let first = words.first, first.lowercased().hasPrefix(opening.lowercased()) else { return words }
        return [opening + String(first.dropFirst(opening.count))] + Array(words.dropFirst())
    }

    /// Whisper marks speech that stops in the middle of a word or sentence.
    private static func isCutOff(_ word: String) -> Bool {
        ["...", "…", "-"].contains { word.hasSuffix($0) }
    }

    private static func commonLetters(_ a: String, _ b: String) -> String {
        withoutEnding(String(a.prefix(commonPrefixCount(Array(a.lowercased()), Array(b.lowercased())))))
    }

    private static func withoutEnding(_ text: String) -> String {
        guard let end = text.lastIndex(where: { !".,;:!?…-–— ".contains($0) }) else { return "" }
        return String(text[...end])
    }
}

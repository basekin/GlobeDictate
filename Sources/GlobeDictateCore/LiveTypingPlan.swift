import Foundation

/// Keeps track of what was really typed into the user's app and decides what may still be done to
/// it. Only characters recorded here are ever deleted, and many at once only at the end, after a
/// closer look.
public struct LiveTypingPlan: Sendable {
    public enum Ending: Equatable, Sendable {
        /// Nothing is missing, or nothing can be done.
        case done
        case edit(TextEdit)
        /// What is typed would mislead, and correcting it deletes more than `maxDeletions`. Only if
        /// it is certain that all of it is ours.
        case rewrite(TextEdit)
        /// The final text lost much of what is typed, as Whisper may do. Nothing is deleted for it.
        case keepLonger
        /// The text cannot be completed in place.
        case leaveOnClipboard
    }

    /// More would visibly rewrite the screen, and take longer than half a second.
    public static let maxDeletions = 80

    public var typed: String { String(characters) }
    public var count: Int { characters.count }
    public var last: Character? { characters.last }
    /// Something changed in the user's app; nothing more is typed until the end.
    public private(set) var isStopped = false
    private var characters: [Character] = []

    public init() {}

    public mutating func didType(_ text: String) { characters += Array(text) }
    public mutating func didDelete() { characters.removeLast() }
    public mutating func stop() { isStopped = true }
    /// The place and the text turned out to be the same after all.
    public mutating func resume() { isStopped = false }

    /// Whether nothing but case and punctuation is different.
    public func hasWords(of text: String) -> Bool {
        typed.split(separator: " ").map { String($0).wordKey } == text.split(separator: " ").map { String($0).wordKey }
    }

    /// nil if there is nothing to do, or too much.
    public func edit(toward target: String) -> TextEdit? {
        let edit = TextEdit(from: typed, to: target)
        return isStopped || edit.isEmpty || edit.deletions > Self.maxDeletions ? nil : edit
    }

    /// What is typed with the words of `target` that come after it, for when nothing may be deleted. nil
    /// if there are none. The next guess can correct the words before them.
    public func continued(toward target: String) -> String? {
        let words = target.split(separator: " "), count = typed.split(separator: " ").count
        return isStopped || words.count <= count ? nil : typed + " " + words[count...].joined(separator: " ")
    }

    /// So many equal words in a row, which stand only once in either text, show for certain where a
    /// text that is wrong further back goes on.
    private static let wordsToGoOn = 3

    /// What is typed up to a place where it meets `target` again, and `target` from there on: the
    /// earliest such place that leaves no more than `limit` letters to delete. For a mistake that is too
    /// far back for now: what is behind it is corrected and goes on, and no word is doubled or lost.
    /// nil if nothing shows such a place.
    public func appended(toward target: String, limit: Int = maxDeletions) -> String? {
        guard !isStopped else { return nil }
        let old = typed.split(separator: " ").map(String.init), new = target.split(separator: " ").map(String.init)
        let oldKeys = old.map(\.wordKey), newKeys = new.map(\.wordKey)
        var inRow = 0, last = (old: -1, new: -1)
        for pair in commonWords(oldKeys, newKeys) {
            inRow = pair.old == last.old + 1 && pair.new == last.new + 1 ? inRow + 1 : 1
            last = pair
            guard inRow >= Self.wordsToGoOn else { continue }
            let text = (old[...pair.old] + new[(pair.new + 1)...]).joined(separator: " ")
            guard TextEdit(from: typed, to: text).deletions <= limit else { continue }
            let stretch = Array(oldKeys[(pair.old + 1 - inRow)...pair.old])
            if Self.isOnce(stretch, in: oldKeys), Self.isOnce(stretch, in: newKeys) { return text }
        }
        return nil
    }

    /// Whether `target` differs further back than may be deleted without a closer look.
    public func isFarBehind(_ target: String) -> Bool {
        !isStopped && TextEdit(from: typed, to: target).deletions > Self.maxDeletions
    }

    /// The recording is over and `final` is its text, which a space separates from the next one.
    /// `placeIsUnchanged`: the caret is still where the typing left it.
    ///
    /// If the final text differs too far back, the end is corrected and the rest stays as it was
    /// typed: case and punctuation in any case, other words only if they are few (`joined`). If they
    /// are not, everything after the last place where both texts meet is written anew.
    public func ending(with final: String, placeIsUnchanged: Bool) -> Ending {
        guard !final.isEmpty else {
            let edit = TextEdit(from: typed, to: "")
            // So much is hardly made up, and there would be no copy of it.
            return placeIsUnchanged && !isStopped && !edit.isEmpty && edit.deletions <= Self.maxDeletions
                ? .edit(edit) : .done
        }
        var edit = TextEdit(from: typed, to: final + " ")
        if edit.isEmpty { return .done }
        if edit.deletions > Self.maxDeletions {
            if let mended = mended(with: final) ?? (isStopped ? nil : Self.joined(typed, with: final, adding: " ")) {
                edit = TextEdit(from: typed, to: mended + " ")
            } else {
                guard placeIsUnchanged, !isStopped else { return .leaveOnClipboard }
                let kept = Self.joined(typed, with: final, isCalm: true, limit: .max) ?? final
                edit = TextEdit(from: typed, to: kept + " ")
                return losesSpeech(edit) ? .keepLonger : .rewrite(edit)
            }
        }
        if placeIsUnchanged, !isStopped || edit.deletions == 0 { return .edit(edit) }
        return typed == final ? .done : .leaveOnClipboard
    }

    /// Whether much of what is typed would go without another text for it: less than half is typed
    /// instead, or the same words with a passage missing. Another language may just be longer.
    private func losesSpeech(_ edit: TextEdit) -> Bool {
        guard edit.deletions - edit.insertion.count > Self.maxDeletions else { return false }
        if edit.insertion.count * 2 < edit.deletions { return true }
        let old = typed.suffix(edit.deletions).split(separator: " ").map { String($0).wordKey }
        let new = edit.insertion.split(separator: " ").map { String($0).wordKey }
        return 3 * commonWords(old, new).count >= 2 * new.count
    }

    /// The beginning as it was typed and as much of the end of `final` as may be corrected.
    private func mended(with final: String) -> String? {
        let old = typed.split(separator: " ").map(String.init), new = final.split(separator: " ").map(String.init)
        let sameWords = commonPrefixCount(old.map(\.wordKey), new.map(\.wordKey))
        for kept in 0...sameWords {
            let text = (old[..<kept] + new[kept...]).joined(separator: " ")
            if TextEdit(from: typed, to: text + " ").deletions <= Self.maxDeletions { return text }
        }
        return nil
    }

    /// So many equal words in a row show that both texts are at the same place.
    private static let wordsAtJoint = 2
    /// More different words in a row could be a whole sentence.
    private static let longestDifference = 3

    /// The beginning as it was typed, with words that `text` has differently, and the end of `text`:
    /// as much of it as may be corrected, or, if `isCalm`, no more than has to be. nil if the beginning
    /// would mislead: a longer passage is different or missing, or more than a third of the words (a
    /// few always may be). `ending` is typed after it. No more than `limit` letters are deleted.
    ///
    /// `isLive`: while the user speaks, a misleading beginning is no reason to show nothing more; the
    /// end decides about it. There, equal words in a row are enough if they show the place for certain.
    static func joined(_ typed: String, with text: String, adding ending: String = "", isCalm: Bool = false, limit: Int = maxDeletions, isLive: Bool = false) -> String? {
        let old = typed.split(separator: " ").map(String.init), new = text.split(separator: " ").map(String.init)
        let oldKeys = old.map(\.wordKey), newKeys = new.map(\.wordKey)
        var equal = 0, inRow = 0, last = (old: -1, new: -1), result: String?, isMisleading = false
        for pair in commonWords(oldKeys, newKeys) {
            let gap = max(pair.old - last.old, pair.new - last.new) - 1
            // What follows would only make it worse.
            if gap > longestDifference {
                guard isLive else { return result }
                isMisleading = true
            }
            inRow = gap == 0 ? inRow + 1 : 1
            equal += 1
            last = pair
            let kept = max(pair.old, pair.new) + 1, different = kept - equal
            guard inRow >= wordsAtJoint else { continue }
            if isMisleading || different > longestDifference && 3 * different > kept {
                // Common words may come more than once, and the text would go on at the wrong place.
                let stretch = Array(oldKeys[(pair.old + 1 - inRow)...pair.old])
                guard isLive, isOnce(stretch, in: oldKeys), isOnce(stretch, in: newKeys) else { continue }
            }
            let text = (old[...pair.old] + new[(pair.new + 1)...]).joined(separator: " ")
            guard TextEdit(from: typed, to: text + ending).deletions <= limit else { continue }
            result = text
            if !isCalm { break }
        }
        return result
    }

    private static func isOnce(_ words: [String], in all: [String]) -> Bool {
        guard all.count >= words.count else { return false }
        return (0...all.count - words.count).count { all[$0...].starts(with: words) } == 1
    }
}

/// The positions of the longest sequence of words that both texts have in this order.
func commonWords(_ a: [String], _ b: [String]) -> [(old: Int, new: Int)] {
    var lengths = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in a.indices.reversed() {
        for j in b.indices.reversed() {
            lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
        }
    }
    var pairs: [(old: Int, new: Int)] = [], i = 0, j = 0
    while i < a.count, j < b.count {
        if a[i] == b[j] {
            pairs.append((i, j))
            i += 1
            j += 1
        } else if lengths[i + 1][j] >= lengths[i][j + 1] {
            i += 1
        } else {
            j += 1
        }
    }
    return pairs
}

extension String {
    /// Equal for words that differ only in case, punctuation or the four Turkish forms of i.
    var wordKey: String {
        let lowered = replacingOccurrences(of: "İ", with: "i").lowercased().replacingOccurrences(of: "ı", with: "i")
        let letters = lowered.filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? self : letters
    }
}

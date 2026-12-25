import Foundation

/// Keeps track of what was really typed into the user's app and decides what may still be done to
/// it. Only characters recorded here are ever deleted, and never many at once.
public struct LiveTypingPlan: Sendable {
    public enum Ending: Equatable, Sendable {
        /// Nothing is missing, or nothing can be done.
        case done
        case edit(TextEdit)
        /// The text cannot be completed in place.
        case leaveOnClipboard
    }

    /// More would visibly rewrite the screen, and take longer than half a second.
    public static let maxDeletions = 80

    public var typed: String { String(characters) }
    public var count: Int { characters.count }
    /// Something changed in the user's app; nothing more is typed until the end.
    public private(set) var isStopped = false
    private var characters: [Character] = []

    public init() {}

    public mutating func didType(_ text: String) { characters += Array(text) }
    public mutating func didDelete() { characters.removeLast() }
    public mutating func stop() { isStopped = true }

    /// nil if there is nothing to do, or too much.
    public func edit(toward target: String) -> TextEdit? {
        let edit = TextEdit(from: typed, to: target)
        return isStopped || edit.isEmpty || edit.deletions > Self.maxDeletions ? nil : edit
    }

    /// The recording is over and `final` is its text, which a space separates from the next one.
    /// `placeIsUnchanged`: the caret is still where the typing left it.
    ///
    /// If the final text differs too far back, but only in case or punctuation, the end is
    /// completed and the rest stays as it is.
    public func ending(with final: String, placeIsUnchanged: Bool) -> Ending {
        guard !final.isEmpty else {
            let edit = TextEdit(from: typed, to: "")
            return placeIsUnchanged && !isStopped && !edit.isEmpty && edit.deletions <= Self.maxDeletions
                ? .edit(edit) : .done
        }
        var edit = TextEdit(from: typed, to: final + " ")
        if edit.isEmpty { return .done }
        if edit.deletions > Self.maxDeletions {
            guard let mended = mended(with: final) else { return .leaveOnClipboard }
            edit = TextEdit(from: typed, to: mended + " ")
        }
        if placeIsUnchanged, !isStopped || edit.deletions == 0 { return .edit(edit) }
        return typed == final ? .done : .leaveOnClipboard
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
}

extension String {
    /// Equal for words that differ only in case, punctuation or the four Turkish forms of i.
    var wordKey: String {
        let lowered = replacingOccurrences(of: "İ", with: "i").lowercased().replacingOccurrences(of: "ı", with: "i")
        let letters = lowered.filter { $0.isLetter || $0.isNumber }
        return letters.isEmpty ? self : letters
    }
}

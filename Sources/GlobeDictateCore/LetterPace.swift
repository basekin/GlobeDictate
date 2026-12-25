import Foundation

/// Spreads letters over the time until more text is expected, so that they flow instead of
/// arriving in bursts. Never holds a letter back for longer than `longestLag`.
public struct LetterPace: Sendable {
    public static let longestLag: TimeInterval = 0.3
    /// More letters than this allows share a key, as every key has its checks.
    private static let shortestPause: TimeInterval = 0.015
    /// Even without hurry, a word is typed quickly.
    private static let longestPause: TimeInterval = 0.035

    /// When no more than `left` letters may be left.
    private struct Mark {
        var left: Int
        var due: TimeInterval
    }

    private var marks: [Mark] = []

    public init() {}

    /// `count` letters are left to type now. The first `waiting` of them were already, and keep
    /// their time.
    public mutating func expect(_ count: Int, waiting: Int, within time: TimeInterval, now: TimeInterval) {
        let added = count - waiting
        marks = marks.filter { $0.left < waiting }.map { Mark(left: $0.left + added, due: $0.due) }
        marks.append(Mark(left: 0, due: now + min(time, Self.longestLag)))
    }

    /// How many of the `left` letters to type now, and the pause after them.
    public mutating func step(left: Int, now: TimeInterval) -> (letters: Int, pause: TimeInterval) {
        marks.removeAll { $0.left >= left }
        var pause = Self.longestPause
        for mark in marks {
            guard mark.due > now else { return (left - mark.left, Self.shortestPause) }
            pause = min(pause, (mark.due - now) / Double(left - mark.left))
        }
        guard pause < Self.shortestPause else { return (1, pause) }
        let letters = pause > 0 ? Int((Self.shortestPause / pause).rounded(.up)) : left
        return (min(left, letters), Self.shortestPause)
    }
}

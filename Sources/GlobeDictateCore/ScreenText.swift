import Foundation

/// Compares what was typed into a terminal with what the terminal says is on its screen. Terminals
/// wrap lines, and programs indent them, draw boxes around them and scroll long input inside.
public enum ScreenText {
    public enum View: Equatable, Sendable {
        /// All of it is there, letter for letter.
        case whole(Surroundings)
        /// Only its last letters are in sight, so many without spaces; the rest has scrolled away.
        case end(Int, Surroundings)
        case otherwise

        fileprivate var surroundings: Surroundings? {
            switch self {
            case .whole(let found), .end(_, let found): found
            case .otherwise: nil
            }
        }
    }

    /// What a screen says against the text. "Not found" is nothing against it: programs draw their
    /// input in many ways, and Claude Code shows a sign in place of a long pasted text.
    public enum Contradiction: Equatable, Sendable {
        /// Letters are missing in between, or there are some that do not belong there.
        case letters
        /// It ends after so many letters, without spaces. The screen may only be behind.
        case cutOff(Int)
    }

    /// What stands around the text, without spaces.
    public struct Surroundings: Equatable, Sendable {
        fileprivate var before: [Unicode.Scalar]
        /// Whether the text begins its line.
        fileprivate var isFirstInLine = false
        fileprivate var after: [Unicode.Scalar]
    }

    /// Less could be anywhere by chance, so it counts only at the end of a line.
    private static let clearLength = 12
    /// So much must be in sight if the beginning is not.
    private static let shortestEnd = 40
    /// A single letter at the end of a line could be anything.
    private static let shortestRest = 2
    private static let shownBefore = 20
    private static let shownAfter = 8

    public static func view(of typed: String, on screen: String) -> View {
        let typed = marks(typed), screen = marks(screen)
        guard !typed.isEmpty else { return .otherwise }
        let head = min(typed.count, clearLength)
        // An older copy proves nothing: the text must not begin once more behind the one that is found.
        var laterBeginning: Int?
        for start in stride(from: screen.count - head, through: 0, by: -1) where isSame(typed[..<head], screen[start...]) {
            let end = start + typed.count
            if isSame(typed[...], screen[start...]), laterBeginning.map({ $0 < end }) ?? true {
                let isAtLineEnd = end == screen.count || screen[end].gap == .lineBreak
                guard typed.count >= clearLength || isAtLineEnd else { return .otherwise }
                return .whole(Surroundings(
                    before: screen[max(0, start - shownBefore)..<start].map(\.scalar),
                    isFirstInLine: start == 0 || screen[start].gap == .lineBreak,
                    after: screen[end..<min(screen.count, end + shownAfter)].map(\.scalar)
                ))
            }
            laterBeginning = laterBeginning ?? start
        }
        return visibleEnd(of: typed, on: screen)
    }

    /// Whether after a deletion the screen shows `kept` and no longer the beginning of `gone` behind it.
    /// `earlier`: what stood around the whole text.
    public static func isCut(to kept: String, from gone: String, on screen: String, earlier: Surroundings?) -> Bool {
        let gone = marks(gone).map(\.scalar)
        let anchor = marks(kept).map(\.scalar)
        if anchor.count >= clearLength {
            guard let after = view(of: kept, on: screen).surroundings?.after else { return false }
            // What stood behind the text before may begin with the same letter.
            if let known = earlier?.after.prefix(4), !known.isEmpty, after.starts(with: known) { return true }
            return after.isEmpty || after.first != gone.first
        }
        // Too little to find; at least a longer rest would show.
        let rest = (earlier?.before.suffix(4) ?? []) + anchor + gone.prefix(6)
        let all = marks(screen).map(\.scalar)
        guard all.count >= rest.count else { return true }
        return !(0...all.count - rest.count).contains { all[$0...].starts(with: rest) }
    }

    /// Whether a rest of `gone`, which began where the text begins now, still stands before it.
    static func hasRest(of gone: String, before now: Surroundings, earlier: Surroundings) -> Bool {
        guard now.before != earlier.before else { return false }
        let gone = marks(gone).map(\.scalar)
        return (1...max(1, min(gone.count, shownBefore))).contains { count in
            gone.count >= count && now.before.suffix(count).elementsEqual(gone.prefix(count))
                && !earlier.before.suffix(count).elementsEqual(gone.prefix(count))
        } || now.before.count == shownBefore && gone.count > shownBefore && contains(now.before, in: gone)
    }

    /// What is on the screen against the text; nil also if it is not found there at all.
    /// `earlier`: what stood around it when it was seen before. `replaced`: what stood there before it.
    public static func contradiction(
        of typed: String, on screen: String, earlier: Surroundings? = nil, replaced: String? = nil
    ) -> Contradiction? {
        if case .whole(let now) = view(of: typed, on: screen) {
            guard let replaced, let earlier else { return nil }
            return hasRest(of: replaced, before: now, earlier: earlier) ? .letters : nil
        }
        if case .end = view(of: typed, on: screen) { return nil }
        let typed = marks(typed), screen = marks(screen), letters = typed.map(\.scalar)
        guard typed.count >= clearLength else { return nil }
        let own = letters + marks(replaced ?? "").map(\.scalar)
        if let start = lastBeginning(of: typed, on: screen) {
            let count = sameCount(typed, screen[start...])
            let next = screen[(start + count)..<min(screen.count, start + count + 6)]
            // Only the end follows on this line, and what belongs before it does not.
            let line = Array(screen[(start + count)...].enumerated().prefix { $0.offset == 0 || $0.element.gap != .lineBreak }.map(\.element.scalar))
            if line.count >= shortestRest, line.count < typed.count - count, letters.suffix(line.count).elementsEqual(line) { return .letters }
            if let first = next.first, first.scalar == typed[count].scalar, typed[count].gap == .none { return nil }
            // More of ours follows, but not what should come there.
            if next.count >= 4, contains(next.map(\.scalar), in: own) { return .letters }
            guard next.first.map({ $0.gap == .lineBreak }) ?? true else { return nil }
            let end = Array(letters.suffix(min(6, typed.count - count)))
            return contains(end, in: screen[(start + count)...].map(\.scalar)) ? nil : .cutOff(count)
        }
        // Only its end is there.
        let tail = typed[(typed.count - clearLength)...]
        guard let start = stride(from: screen.count - clearLength, through: 0, by: -1).first(where: { isSame(tail, screen[$0...]) })
        else { return rest(of: typed, on: screen, earlier: earlier)?.isWrong == true ? .letters : nil }
        var count = clearLength
        while count < typed.count, count - clearLength < start, isJoined(typed, count, screen, start + clearLength) { count += 1 }
        let first = start + clearLength - count
        let above = screen[max(0, first - 6)..<first].map(\.scalar)
        if above.count >= 4, contains(above, in: own) { return .letters }
        // It stands where the beginning stood, behind the same sign. Claude Code has its own only before
        // the beginning, not before the first line in sight.
        guard screen[first].gap != .lineBreak, let sign = above.last else { return nil }
        let isWhereItBegan = earlier.map { !$0.isFirstInLine && $0.before.last == sign } ?? false
        return isWhereItBegan || sign == "❯" ? .letters : nil
    }

    /// Whether nothing of the text is on the screen, not even in a way that `view` does not understand.
    public static func isAbsent(_ typed: String, on screen: String) -> Bool {
        let typed = marks(typed), screen = marks(screen)
        guard !typed.isEmpty, !screen.map(\.scalar).isEmpty else { return !typed.isEmpty }
        // Claude Code shows that in place of much text that came at once.
        if contains(Array("[Pasted".unicodeScalars), in: screen.map(\.scalar)) { return false }
        let length = min(typed.count, clearLength), all = screen.map(\.scalar)
        return !contains(typed.prefix(length).map(\.scalar), in: all) && !contains(typed.suffix(length).map(\.scalar), in: all)
    }

    /// Where the text stands, also if the screen does not show its end yet.
    public static func surroundings(of typed: String, on screen: String) -> Surroundings? {
        if let found = view(of: typed, on: screen).surroundings { return found }
        guard case .cutOff? = contradiction(of: typed, on: screen) else { return nil }
        let typed = marks(typed), screen = marks(screen)
        guard let start = lastBeginning(of: typed, on: screen) else { return nil }
        let end = start + sameCount(typed, screen[start...])
        return Surroundings(
            before: screen[max(0, start - shownBefore)..<start].map(\.scalar),
            isFirstInLine: start == 0 || screen[start].gap == .lineBreak,
            after: screen[end..<min(screen.count, end + shownAfter)].map(\.scalar)
        )
    }

    /// Whether letters went missing since the text was seen, for a correction while more are typed.
    /// `arrived`: so many letters, without spaces, must be on the screen by now, however slow it is.
    public static func hasLost(_ typed: String, on screen: String, earlier: Surroundings, arrived: Int) -> Bool {
        switch contradiction(of: typed, on: screen, earlier: earlier) {
        case .letters: return true
        case .cutOff(let count): return count < arrived
        case nil: break
        }
        guard case .otherwise = view(of: typed, on: screen) else { return false }
        return rest(of: marks(typed), on: marks(screen), earlier: earlier).map { $0.isWrong || $0.count < arrived } ?? false
    }

    /// When hardly anything of the text is left: how much of its beginning stands behind what stood
    /// before it, and whether something else follows on that line. nil if that place is not found.
    private static func rest(of typed: [Mark], on screen: [Mark], earlier: Surroundings?) -> (count: Int, isWrong: Bool)? {
        guard let anchor = earlier.map({ Array($0.before.suffix(4)) }), anchor.count == 4,
              let start = stride(from: screen.count - 4, through: 0, by: -1)
              .first(where: { screen[$0..<$0 + 4].map(\.scalar) == anchor }).map({ $0 + 4 }) else { return nil }
        let count = sameCount(typed, screen[start...])
        guard count < typed.count else { return nil }
        let next = screen[(start + count)...]
        // Claude Code shows that in place of much text that came at once.
        let isSign = next.map(\.scalar).starts(with: "[Pasted".unicodeScalars)
        return (count, !isSign && next.first.map { $0.gap != .lineBreak } ?? false)
    }

    /// How many letters `text` has without spaces.
    public static func length(_ text: some StringProtocol) -> Int { marks(String(text)).count }

    /// Whether every letter is a single scalar: some terminal programs take one backspace for each.
    public static func isDeletableBlindly(_ text: some StringProtocol) -> Bool {
        text.allSatisfy { $0.unicodeScalars.count == 1 }
    }

    // MARK: -

    private enum Gap {
        case none, space, lineBreak
    }

    /// A letter and what is before it.
    private struct Mark {
        var scalar: Unicode.Scalar
        var gap: Gap
    }

    /// Boxes and cursors are drawn with U+2500 to U+259F.
    private static func marks(_ text: String) -> [Mark] {
        var marks: [Mark] = [], gap = Gap.none
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                gap = .lineBreak
            } else if scalar.properties.isWhitespace || (0x2500...0x259f).contains(scalar.value) {
                if gap == .none { gap = .space }
            } else if !scalar.properties.isVariationSelector {
                marks.append(Mark(scalar: scalar, gap: gap))
                gap = .none
            }
        }
        return marks
    }

    /// A typed space must be a gap on the screen, or a lost one would go unnoticed; other gaps there
    /// are line breaks.
    private static func isSame(_ typed: Mark, _ shown: Mark, isFirst: Bool) -> Bool {
        typed.scalar == shown.scalar && (isFirst || (typed.gap == .none ? shown.gap != .space : shown.gap != .none))
    }

    /// Whether `screen` begins with `typed`.
    private static func isSame(_ typed: ArraySlice<Mark>, _ screen: ArraySlice<Mark>) -> Bool {
        screen.count >= typed.count && zip(typed.indices, screen.indices).allSatisfy {
            isSame(typed[$0], screen[$1], isFirst: $0 == typed.startIndex)
        }
    }

    /// Where the text begins for the last time, but not where it only repeats its own beginning.
    private static func lastBeginning(of typed: [Mark], on screen: [Mark]) -> Int? {
        var found: (start: Int, end: Int)?
        for start in stride(from: screen.count - clearLength, through: 0, by: -1) where isSame(typed[..<clearLength], screen[start...]) {
            let end = start + sameCount(typed, screen[start...])
            if found.map({ end >= $0.end }) ?? true { found = (start, end) }
        }
        return found?.start
    }

    /// How many letters are the same from the beginning.
    private static func sameCount(_ typed: [Mark], _ screen: ArraySlice<Mark>) -> Int {
        zip(typed.indices, screen.indices).prefix { isSame(typed[$0], screen[$1], isFirst: $0 == 0) }.count
    }

    /// Whether the last `count` letters of the text, which end at `end` of the screen, go on to the front.
    private static func isJoined(_ typed: [Mark], _ count: Int, _ screen: [Mark], _ end: Int) -> Bool {
        typed[typed.count - 1 - count].scalar == screen[end - 1 - count].scalar
            && isSame(typed[typed.count - count], screen[end - count], isFirst: false)
    }

    /// The longest end of the text that begins with a line of the screen, if what stands above that
    /// line is not ours: then letters are missing in between.
    private static func visibleEnd(of typed: [Mark], on screen: [Mark]) -> View {
        guard typed.count > shortestEnd else { return .otherwise }
        for last in stride(from: screen.count - 1, through: shortestEnd - 1, by: -1) where screen[last].scalar == typed.last?.scalar {
            var count = 1
            while count < typed.count, count <= last, isJoined(typed, count, screen, last + 1) { count += 1 }
            // The line above may end with the same letters by chance, in the middle of its last word.
            let row = (last - count + 1...last).first { screen[$0].gap == .lineBreak }
            if let row, last - count + 1 > 0, screen[last - count + 1].gap == .none, row - (last - count + 1) < 6 { count = last - row + 1 }
            guard count >= shortestEnd else { continue }
            let first = last - count + 1
            guard first == 0 || screen[first].gap == .lineBreak else { return .otherwise }
            let above = screen[max(0, first - 6)..<first].map(\.scalar)
            if above.count == 6, contains(above, in: typed.map(\.scalar)) { return .otherwise }
            return .end(count, Surroundings(
                before: [], isFirstInLine: true, after: screen[(last + 1)..<min(screen.count, last + 1 + shownAfter)].map(\.scalar)
            ))
        }
        return .otherwise
    }

    private static func contains(_ part: [Unicode.Scalar], in all: [Unicode.Scalar]) -> Bool {
        !part.isEmpty && all.count >= part.count && (0...all.count - part.count).contains { all[$0...].starts(with: part) }
    }
}

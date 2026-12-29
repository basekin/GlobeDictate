import Foundation

/// The words that open and close the trial mode, from "Ali Baba and the Forty Thieves": "Open sesame"
/// and "Close sesame", in Turkish "Acil susam acil" and "Kapan susam kapan" (written here without the
/// Turkish letters, as they are compared).
///
/// They need not be heard exactly, but nothing else may be said with them. Each part has to be right
/// by itself, so no mishearing of one phrase is ever taken for the other.
public enum MagicPhrase: Equatable, Sendable {
    case open, close

    /// Two verbs or two ways to hear "sesame" are further apart than this.
    private static let tolerance = 1
    private static let longest = 40

    /// How Whisper may write the parts. Turkish says the verb again at the end.
    private struct Form {
        let phrase: MagicPhrase
        let verb: [String]
        let sesame: [String]
        let repeatsVerb: Bool
    }

    private static let englishSesame = ["sesame", "sesami", "susame", "saysme"]
    private static let turkishSesame = ["susam", "susan"]
    private static let forms = [
        Form(phrase: .open, verb: ["open"], sesame: englishSesame, repeatsVerb: false),
        Form(phrase: .close, verb: ["close", "clothes"], sesame: englishSesame, repeatsVerb: false),
        Form(phrase: .open, verb: ["acil"], sesame: turkishSesame, repeatsVerb: true),
        Form(phrase: .close, verb: ["kapan"], sesame: turkishSesame, repeatsVerb: true),
    ]

    /// nil if `text` is anything else, or could be either.
    public init?(_ text: String) {
        let heard = Self.simplified(text)
        guard !heard.isEmpty, heard.count <= Self.longest else { return nil }
        let found = Self.forms.filter { Self.matches(heard, $0) }.map(\.phrase)
        guard let first = found.first, found.allSatisfy({ $0 == first }) else { return nil }
        self = first
    }

    /// Lower case without accents or punctuation, one blank between words.
    private static func simplified(_ text: String) -> [Character] {
        let plain = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "\u{131}", with: "i")  // the i without a dot is a letter of its own
        return Array(plain.split { !$0.isLetter && !$0.isNumber }.joined(separator: " "))
    }

    /// Whether `heard` can be cut into the parts of `form`. The cuts may be inside a word, as words
    /// may be heard as one.
    private static func matches(_ heard: [Character], _ form: Form) -> Bool {
        let starts = heard.indices.filter { isVerb(heard[..<$0], form) }
        guard form.repeatsVerb else { return starts.contains { isSesame(heard[$0...], form) } }
        let ends = heard.indices.filter { isVerb(heard[$0...], form) }
        return starts.contains { start in ends.contains { $0 > start && isSesame(heard[start..<$0], form) } }
    }

    /// One word, so that "I open" is not taken for a misheard "open".
    private static func isVerb(_ part: ArraySlice<Character>, _ form: Form) -> Bool {
        let word = trimmed(part)
        return !word.contains(" ") && form.verb.contains { distance(word, Array($0)) <= tolerance }
    }

    /// Maybe several words, as in "says me".
    private static func isSesame(_ part: ArraySlice<Character>, _ form: Form) -> Bool {
        let letters = part.filter { $0 != " " }
        return form.sesame.contains { distance(letters, Array($0)) <= tolerance }
    }

    private static func trimmed(_ part: ArraySlice<Character>) -> [Character] {
        Array(part.drop { $0 == " " }.reversed().drop { $0 == " " }.reversed())
    }

    /// Letters to add, drop or change to get from one to the other.
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        guard abs(a.count - b.count) <= tolerance else { return .max }
        var row = Array(0...b.count)
        for (i, letter) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in b.enumerated() {
                let changed = diagonal + (letter == other ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(changed, row[j] + 1, diagonal + 1)
            }
        }
        return row[b.count]
    }
}

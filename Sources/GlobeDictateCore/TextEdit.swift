import Foundation

/// Turns one text into another by deleting from the end and typing.
public struct TextEdit: Equatable, Sendable {
    /// Backspaces, one per character as the user sees it.
    public var deletions: Int
    public var insertion: String

    public init(deletions: Int, insertion: String) {
        self.deletions = deletions
        self.insertion = insertion
    }

    public init(from old: String, to new: String) {
        let old = Array(old), new = Array(new)
        let common = commonPrefixCount(old, new)
        self.init(deletions: old.count - common, insertion: String(new[common...]))
    }

    public var isEmpty: Bool { deletions == 0 && insertion.isEmpty }
}

func commonPrefixCount<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
    zip(a, b).prefix { $0 == $1 }.count
}

public enum TypableText {
    /// NFC text on one line. Without control characters, as a return or an escape would be a
    /// command to a terminal.
    public static func clean(_ text: String) -> String {
        let joiner: Unicode.Scalar = "\u{200d}"  // holds emoji together
        var scalars = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.properties.isWhitespace {
                scalars.append(" ")
            } else if scalar == joiner {
                scalars.append(scalar)
            } else {
                switch scalar.properties.generalCategory {
                case .control, .format, .surrogate, .privateUse, .unassigned: break
                default: scalars.append(scalar)
                }
            }
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }
}

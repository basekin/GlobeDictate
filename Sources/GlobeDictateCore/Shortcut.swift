import CoreGraphics
import Foundation

/// The keys that start and end a dictation: one key and the modifiers held with it.
public struct Shortcut: Equatable, Codable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let fn = Modifiers(rawValue: 1)
        public static let control = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let shift = Modifiers(rawValue: 8)
        public static let command = Modifiers(rawValue: 16)

        static let all: [(modifier: Modifiers, flag: CGEventFlags, name: String)] = [
            (.fn, .maskSecondaryFn, "fn+"), (.control, .maskControl, "⌃"), (.option, .maskAlternate, "⌥"),
            (.shift, .maskShift, "⇧"), (.command, .maskCommand, "⌘"),
        ]

        /// The modifiers in the flags of an event. Without a key, whatever the flags say.
        ///
        /// macOS sets the fn flag for arrow and function keys whether fn is held or not, so there it
        /// says nothing.
        public init(_ flags: CGEventFlags, with code: UInt32? = nil) {
            self = Self.all.reduce(into: []) { if flags.contains($1.flag) { $0.insert($1.modifier) } }
            if let code, Keys.alwaysWithFn.contains(code) { remove(.fn) }
        }

        public var flags: CGEventFlags {
            Self.all.reduce(into: []) { if contains($1.modifier) { $0.insert($1.flag) } }
        }

        /// Every smaller combination of these modifiers, the empty one included.
        public var properSubsets: [Modifiers] {
            (0..<rawValue).filter { $0 & rawValue == $0 }.map(Modifiers.init(rawValue:))
        }
    }

    /// What the key types in the user's keyboard layout. The shortcut follows it to another key
    /// when the layout changes. nil for keys that type nothing.
    public let character: String?
    /// The key itself, also for layouts that do not have the character.
    public let code: UInt32
    public let modifiers: Modifiers

    public static let standard = Shortcut(character: "m", code: 46, modifiers: .fn)

    public init(character: String?, code: UInt32, modifiers: Modifiers) {
        self.character = character
        self.code = code
        self.modifiers = modifiers
    }

    /// ⇧ alone is for typing, and so is a key alone, except for the function keys. ⌘ without fn, ⌃ or
    /// ⌥ is for commands such as copy and quit, which would stop working in all apps.
    public var isAllowed: Bool {
        guard code < 128, (0..<32).contains(modifiers.rawValue) else { return false }
        return !modifiers.isDisjoint(with: [.fn, .control, .option]) || modifiers.isEmpty && Keys.function[code] != nil
    }

    /// Only an event tap sees fn; the system's hotkeys do not have it.
    public var needsEventTap: Bool { modifiers.contains(.fn) }

    /// As shown to the user, for example "fn+M" or "⌃⌥M".
    public func name(locale: Locale = Localization.locale()) -> String {
        Modifiers.all.filter { modifiers.contains($0.modifier) }.map(\.name).joined() + keyName(locale)
    }

    private func keyName(_ locale: Locale) -> String {
        guard let character else { return Keys.name(code) }
        let upper = character.uppercased(with: locale)
        return upper.count == 1 ? upper : character
    }

    // MARK: - Storage

    public var stored: String {
        // Encoding numbers and strings cannot fail.
        String(decoding: try! JSONEncoder().encode(self), as: UTF8.self)
    }

    /// nil if it is damaged or not allowed.
    public init?(stored: String) {
        guard let shortcut = try? JSONDecoder().decode(Shortcut.self, from: Data(stored.utf8)), shortcut.isAllowed
        else { return nil }
        self = shortcut
    }
}

/// Shortcuts besides the one for dictation. The user cannot change them. All have fn, so they need the
/// event tap.
public enum ExtraShortcut: CaseIterable, Sendable {
    /// Types the text that is waiting.
    case typeWaitingText
    /// Opens the listener for the trial mode.
    case trialMode

    public var shortcut: Shortcut {
        switch self {
        case .typeWaitingText: Shortcut(character: "v", code: 9, modifiers: .fn)
        case .trialMode: Shortcut(character: "m", code: 46, modifiers: [.fn, .control])
        }
    }
}

/// Keys that type nothing one could show.
enum Keys {
    static let function: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    private static let moving: [UInt32: String] = [
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 117: "⌦", 114: "Help",
    ]
    private static let other: [UInt32: String] = [
        36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 71: "⌧", 76: "⌤", 65: "Num .", 67: "Num *", 69: "Num +", 75: "Num /",
        78: "Num -", 81: "Num =", 82: "Num 0", 83: "Num 1", 84: "Num 2", 85: "Num 3", 86: "Num 4", 87: "Num 5",
        88: "Num 6", 89: "Num 7", 91: "Num 8", 92: "Num 9",
    ]
    static let alwaysWithFn = Set(function.keys).union(moving.keys)

    static func name(_ code: UInt32) -> String {
        if code == 49 { return Text.keySpace() }
        return function[code] ?? moving[code] ?? other[code] ?? "#\(code)"
    }
}

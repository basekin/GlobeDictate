import CoreGraphics

/// Decides for every key event of the event tap whether it belongs to a shortcut. Only the
/// shortcuts' own keys are swallowed; all others go on to the app they are meant for.
public struct ShortcutFilter: Sendable {
    public enum Kind: Sendable {
        case keyDown, keyUp, modifiers
    }

    /// A key in the present keyboard layout, and the modifiers it needs, no more and no less.
    public struct Key: Equatable, Sendable {
        public var code: UInt32
        public var modifiers: Shortcut.Modifiers

        public init(code: UInt32, modifiers: Shortcut.Modifiers) {
            self.code = code
            self.modifiers = modifiers
        }
    }

    public enum Event: Equatable, Sendable {
        /// The shortcut for dictation.
        case pressed, released, modifierReleased
        /// Another shortcut was pressed. Its release is not reported.
        case extra(ExtraShortcut)
        /// Pressed with fn while the user chooses a new shortcut.
        case captured(code: UInt32, modifiers: Shortcut.Modifiers)
    }

    public struct Verdict: Equatable, Sendable {
        public var isSwallowed = false
        public var event: Event?
    }

    /// The shortcut's key was pressed and not released yet, as far as the tap can tell.
    public var isHeld: Bool { swallowedKey != nil && swallowedKey == main?.code && !isUnsure }
    /// Grows with every key the user pressed, or may have pressed, that was not a shortcut. The extra
    /// ones do not count either: they are swallowed, so nothing was typed into the app.
    public private(set) var otherKeyPresses = 0
    /// The part of them that was not seen.
    public private(set) var hiddenKeyPresses = 0
    /// While the user chooses a new shortcut, the present ones do nothing.
    public var isCapturing = false
    /// What some keyboards send for the globe key, which is fn: no typing.
    private static let globeKey: UInt32 = 179
    /// The shortcut for dictation. nil if it does not come through the tap.
    private var main: Key?
    private var extras: [(extra: ExtraShortcut, key: Key)] = []
    /// Its key down was swallowed, so its repeats and its key up are as well, whatever the
    /// modifiers do in the meantime: the app must not get an "m" because fn was released first.
    private var swallowedKey: UInt32?
    /// The same for the extra shortcuts. Apart from the other, as they can share its key, and as
    /// they may be pressed while it is held.
    private var swallowedExtras: Set<UInt32> = []
    private var isUnsure = false
    private var hasModifiers = false

    /// Watches nothing yet.
    public init() {}

    public init(code: UInt32, modifiers: Shortcut.Modifiers) {
        main = Key(code: code, modifiers: modifiers)
    }

    /// Keys that are held stay swallowed until they are released. If an extra shortcut is the same as
    /// `main`, `main` wins.
    public mutating func watch(_ main: Key?, extras: [(extra: ExtraShortcut, key: Key)] = []) {
        self.main = main
        self.extras = extras
    }

    /// Whether the key is down without the app knowing.
    public func isSwallowed(_ code: UInt32) -> Bool {
        swallowedKey == code || swallowedExtras.contains(code)
    }

    /// Events were missed, among them perhaps the release.
    public mutating func eventsWereMissed() {
        isUnsure = true
        keysWereHidden()
    }

    /// The user may have typed without the tap seeing it, which must count as typing.
    public mutating func keysWereHidden() {
        otherKeyPresses += 1
        hiddenKeyPresses += 1
    }

    public mutating func handle(_ kind: Kind, code: UInt32, flags: CGEventFlags, isRepeat: Bool) -> Verdict {
        switch kind {
        case .modifiers:
            guard let main else { return Verdict() }
            let areHeld = Shortcut.Modifiers(flags).isSuperset(of: main.modifiers)
            defer { hasModifiers = areHeld }
            return Verdict(event: isHeld && hasModifiers && !areHeld ? .modifierReleased : nil)
        case .keyUp:
            if swallowedExtras.remove(code) != nil { return Verdict(isSwallowed: true) }
            guard swallowedKey == code else { return Verdict() }
            swallowedKey = nil
            isUnsure = false
            return Verdict(isSwallowed: true, event: code == main?.code && !isCapturing ? .released : nil)
        case .keyDown:
            if isRepeat, swallowedExtras.contains(code) { return Verdict(isSwallowed: true) }
            if isRepeat, swallowedKey == code {
                isUnsure = false
                return Verdict(isSwallowed: true)
            }
            // Pressed anew although no release was seen.
            if swallowedKey == code { swallowedKey = nil }
            let pressed = Key(code: code, modifiers: Shortcut.Modifiers(flags, with: code))
            if !isRepeat {
                swallowedExtras.remove(code)
                if isCapturing {
                    if pressed.modifiers.contains(.fn) {
                        swallow(code)
                        return Verdict(isSwallowed: true, event: .captured(code: code, modifiers: pressed.modifiers))
                    }
                } else if pressed == main {
                    swallow(code)
                    return Verdict(isSwallowed: true, event: .pressed)
                } else if let match = extras.first(where: { $0.key == pressed }) {
                    swallowedExtras.insert(code)
                    return Verdict(isSwallowed: true, event: .extra(match.extra))
                }
            }
            if code != Self.globeKey { otherKeyPresses += 1 }
            return Verdict()
        }
    }

    private mutating func swallow(_ code: UInt32) {
        swallowedKey = code
        isUnsure = false
        hasModifiers = true
    }
}

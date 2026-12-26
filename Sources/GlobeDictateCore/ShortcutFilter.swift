import CoreGraphics

/// Decides for every key event of the event tap whether it belongs to the shortcut. Only the
/// shortcut's own key is swallowed; all others go on to the app they are meant for.
public struct ShortcutFilter: Sendable {
    public enum Kind: Sendable {
        case keyDown, keyUp, modifiers
    }

    public enum Event: Equatable, Sendable {
        case pressed, released, modifierReleased
        /// Pressed with fn while the user chooses a new shortcut.
        case captured(code: UInt32, modifiers: Shortcut.Modifiers)
    }

    public struct Verdict: Equatable, Sendable {
        public var isSwallowed = false
        public var event: Event?
    }

    /// The shortcut's key was pressed and not released yet, as far as the tap can tell.
    public var isHeld: Bool { swallowedKey == code && !isUnsure }
    /// Grows with every key the user pressed, or may have pressed, that was not the shortcut.
    public private(set) var otherKeyPresses = 0
    /// The part of them that was not seen.
    public private(set) var hiddenKeyPresses = 0
    /// While the user chooses a new shortcut, the present one does nothing.
    public var isCapturing = false
    /// What some keyboards send for the globe key, which is fn: no typing.
    private static let globeKey: UInt32 = 179
    private var code: UInt32
    private var modifiers: Shortcut.Modifiers
    /// Its key down was swallowed, so its repeats and its key up are as well, whatever the
    /// modifiers do in the meantime: the app must not get an "m" because fn was released first.
    private var swallowedKey: UInt32?
    private var isUnsure = false
    private var hasModifiers = false

    public init(code: UInt32, modifiers: Shortcut.Modifiers) {
        self.code = code
        self.modifiers = modifiers
    }

    public mutating func watch(code: UInt32, modifiers: Shortcut.Modifiers) {
        self.code = code
        self.modifiers = modifiers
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
            let areHeld = Shortcut.Modifiers(flags).isSuperset(of: modifiers)
            defer { hasModifiers = areHeld }
            return Verdict(event: isHeld && hasModifiers && !areHeld ? .modifierReleased : nil)
        case .keyUp:
            guard swallowedKey == code else { return Verdict() }
            swallowedKey = nil
            isUnsure = false
            return Verdict(isSwallowed: true, event: code == self.code && !isCapturing ? .released : nil)
        case .keyDown:
            if isRepeat, swallowedKey == code {
                isUnsure = false
                return Verdict(isSwallowed: true)
            }
            // Pressed anew although no release was seen.
            if swallowedKey == code { swallowedKey = nil }
            let held = Shortcut.Modifiers(flags, with: code)
            if !isRepeat {
                if isCapturing {
                    if held.contains(.fn) {
                        swallow(code)
                        return Verdict(isSwallowed: true, event: .captured(code: code, modifiers: held))
                    }
                } else if code == self.code, held == modifiers {
                    swallow(code)
                    return Verdict(isSwallowed: true, event: .pressed)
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

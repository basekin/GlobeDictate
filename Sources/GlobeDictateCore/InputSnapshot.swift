/// The state of the keyboard and mouse hardware at one moment. Our own synthetic keys are not in it.
public struct InputSnapshot: Equatable, Sendable {
    public var keyDowns: UInt32
    public var keyUps: UInt32
    public var clicks: UInt32
    /// How often the hotkey was pressed so far.
    public var hotkeyPresses: Int
    public var isHotkeyDown: Bool
    /// A key other than the hotkey and the modifiers.
    public var isOtherKeyDown: Bool
    /// Counted by the event tap, which knows the hotkey from the other keys. 0 without a tap.
    public var otherKeyPresses: Int
    /// The part of them that the tap may only have missed.
    public var hiddenKeyPresses: Int
    /// Turns of the wheel. No input by themselves, but some terminal programs move the caret.
    public var scrolls: UInt32

    public init(
        keyDowns: UInt32, keyUps: UInt32, clicks: UInt32,
        hotkeyPresses: Int, isHotkeyDown: Bool, isOtherKeyDown: Bool = false,
        otherKeyPresses: Int = 0, hiddenKeyPresses: Int = 0, scrolls: UInt32 = 0
    ) {
        self.keyDowns = keyDowns
        self.keyUps = keyUps
        self.clicks = clicks
        self.hotkeyPresses = hotkeyPresses
        self.isHotkeyDown = isHotkeyDown
        self.isOtherKeyDown = isOtherKeyDown
        self.otherKeyPresses = otherKeyPresses
        self.hiddenKeyPresses = hiddenKeyPresses
        self.scrolls = scrolls
    }

    public enum UserInput: Sendable {
        case click, key
        /// Nothing was seen, but a key may have been missed.
        case hiddenKey
    }

    public func showsUserInput(since earlier: InputSnapshot) -> Bool { userInput(since: earlier) != nil }

    /// Whether the user clicked or used any key but the hotkey since `earlier`.
    /// Key presses alone prove nothing, as a held hotkey may repeat.
    public func userInput(since earlier: InputSnapshot) -> UserInput? {
        if clicks != earlier.clicks { return .click }
        let presses = otherKeyPresses - earlier.otherKeyPresses
        if presses != 0 { return presses == hiddenKeyPresses - earlier.hiddenKeyPresses ? .hiddenKey : .key }
        if isOtherKeyDown, keyDowns != earlier.keyDowns { return .key }
        let hotkeyUps = (earlier.isHotkeyDown ? 1 : 0) + hotkeyPresses - earlier.hotkeyPresses
            - (isHotkeyDown ? 1 : 0)
        return Int(keyUps &- earlier.keyUps) > max(0, hotkeyUps) ? .key : nil
    }
}

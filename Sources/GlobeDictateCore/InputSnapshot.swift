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

    public init(
        keyDowns: UInt32, keyUps: UInt32, clicks: UInt32,
        hotkeyPresses: Int, isHotkeyDown: Bool, isOtherKeyDown: Bool = false,
        otherKeyPresses: Int = 0
    ) {
        self.keyDowns = keyDowns
        self.keyUps = keyUps
        self.clicks = clicks
        self.hotkeyPresses = hotkeyPresses
        self.isHotkeyDown = isHotkeyDown
        self.isOtherKeyDown = isOtherKeyDown
        self.otherKeyPresses = otherKeyPresses
    }

    /// Whether the user clicked or used any key but the hotkey since `earlier`.
    /// Key presses alone prove nothing, as a held hotkey may repeat.
    public func showsUserInput(since earlier: InputSnapshot) -> Bool {
        if clicks != earlier.clicks || otherKeyPresses != earlier.otherKeyPresses { return true }
        if isOtherKeyDown, keyDowns != earlier.keyDowns { return true }
        let hotkeyUps = (earlier.isHotkeyDown ? 1 : 0) + hotkeyPresses - earlier.hotkeyPresses
            - (isHotkeyDown ? 1 : 0)
        return Int(keyUps &- earlier.keyUps) > max(0, hotkeyUps)
    }
}

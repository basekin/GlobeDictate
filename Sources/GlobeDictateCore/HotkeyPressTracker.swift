import Foundation

/// Follows one press of the hotkey by polling the keyboard state until the key is physically up.
///
/// The hotkey itself only reports the key. Polling adds the release of a modifier, and tells how long the
/// key can still auto-repeat into the focused app. A state that was never seen "down" is not
/// trusted when it reads "up", because polling may be blind under Secure Keyboard Entry.
public struct HotkeyPressTracker: Sendable {
    public private(set) var isOver = false
    private let pressedAt: TimeInterval
    private let limit: TimeInterval
    private var sawModifiers = false
    private var sawKey = false
    public private(set) var hotkeyWasReleased = false

    /// `limit` bounds the tracking if the key looks stuck; it must exceed the longest
    /// recording with the key held (hands-free, the key is up).
    public init(pressedAt: TimeInterval, limit: TimeInterval = 125) {
        self.pressedAt = pressedAt
        self.limit = limit
    }

    /// The system reported the release of the hotkey.
    public mutating func hotkeyReleased() {
        hotkeyWasReleased = true
    }

    public mutating func poll(modifiersDown: Bool, keyDown: Bool, at now: TimeInterval) -> [HotkeyEvent] {
        guard !isOver else { return [] }
        var events: [HotkeyEvent] = []
        if modifiersDown {
            sawModifiers = true
        } else if sawModifiers {
            sawModifiers = false
            events.append(.modifierReleased(at: now))
        }
        if keyDown { sawKey = true }
        if (!keyDown && (sawKey || hotkeyWasReleased)) || now - pressedAt >= limit {
            isOver = true
            events.append(.released(at: now))
        } else {
            events.append(.tick(at: now))
        }
        return events
    }
}

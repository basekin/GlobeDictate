import CoreGraphics

/// Current keyboard state. Our own synthetic keys can change the session state, so a key
/// counts as down if either the session or the hardware says so.
enum PhysicalKeys {
    private static let states: [CGEventSourceStateID] = [.combinedSessionState, .hidSystemState]

    static var flags: CGEventFlags {
        states.reduce(into: []) { $0.formUnion(CGEventSource.flagsState($1)) }
    }

    /// Without synthetic events. Always false while the keyboard is hidden by secure input.
    static func isHardwareDown(_ keyCode: UInt32) -> Bool {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode))
    }

    static func isDown(_ keyCode: UInt32) -> Bool {
        states.contains { CGEventSource.keyState($0, key: CGKeyCode(keyCode)) }
    }
}

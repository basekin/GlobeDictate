import Foundation

public enum HotkeyEvent: Sendable, Equatable {
    case pressed(at: TimeInterval)
    case released(at: TimeInterval)
    case modifierReleased(at: TimeInterval)
    case tick(at: TimeInterval)
}

public enum HotkeyAction: Sendable, Equatable {
    case start, finish, cancel
}

/// Turns raw hotkey events into push-to-talk actions.
/// A hold shorter than `minHold` cancels; a hold reaching `maxDuration` finishes automatically.
public struct HotkeyStateMachine: Sendable {
    public let minHold: TimeInterval
    public let maxDuration: TimeInterval
    public private(set) var isActive = false
    private var startedAt: TimeInterval = 0

    public init(minHold: TimeInterval = 0.3, maxDuration: TimeInterval = 120) {
        self.minHold = minHold
        self.maxDuration = maxDuration
    }

    public mutating func handle(_ e: HotkeyEvent) -> HotkeyAction? {
        switch e {
        case .pressed(let t):
            guard !isActive else { return nil }
            isActive = true
            startedAt = t
            return .start
        case .released(let t), .modifierReleased(let t):
            guard isActive else { return nil }
            isActive = false
            return t - startedAt < minHold ? .cancel : .finish
        case .tick(let t):
            guard isActive, t - startedAt >= maxDuration else { return nil }
            isActive = false
            return .finish
        }
    }
}

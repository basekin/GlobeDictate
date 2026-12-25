import Foundation

public enum HotkeyEvent: Sendable, Equatable {
    /// The key went down; its automatic repeats are not reported.
    case pressed(at: TimeInterval)
    case released(at: TimeInterval)
    case modifierReleased(at: TimeInterval)
    case tick(at: TimeInterval)
}

public enum HotkeyAction: Sendable, Equatable {
    case start, finish, cancel
    /// Finish, but the user did not ask for it now and may be elsewhere: the text must not be pasted
    /// wherever the focus happens to be.
    case finishUnattended
    /// The recording goes on without the keys.
    case goHandsFree
}

/// Turns raw hotkey events into recordings: push-to-talk, and hands-free after a double press.
///
/// A hold shorter than `minHold` may be the first half of a double press, so the recording goes on
/// until `secondPressWithin` has passed since the first release. In hands-free mode releases mean
/// nothing, and the next press finishes. Both modes finish by themselves after a while.
public struct HotkeyStateMachine: Sendable {
    private enum State {
        case idle, holding
        case waitingForSecondPress(since: TimeInterval)
        case handsFree
    }

    public let minHold: TimeInterval
    public let secondPressWithin: TimeInterval
    public let maxHold: TimeInterval
    public let maxHandsFree: TimeInterval
    /// When the first press of the recording was.
    public private(set) var startedAt: TimeInterval = 0
    private var state = State.idle

    public var isActive: Bool { if case .idle = state { false } else { true } }
    public var isHandsFree: Bool { if case .handsFree = state { true } else { false } }
    /// A short press that will be cancelled unless a second one follows.
    public var isUndecided: Bool { if case .waitingForSecondPress = state { true } else { false } }

    public init(
        minHold: TimeInterval = 0.3, secondPressWithin: TimeInterval = 0.35,
        maxHold: TimeInterval = 120, maxHandsFree: TimeInterval = 300
    ) {
        self.minHold = minHold
        self.secondPressWithin = secondPressWithin
        self.maxHold = maxHold
        self.maxHandsFree = maxHandsFree
    }

    public mutating func handle(_ event: HotkeyEvent) -> [HotkeyAction] {
        switch (state, event) {
        case (.idle, .pressed(let time)):
            return start(at: time)
        case (.idle, _):
            return []

        case (.holding, .released(let time)), (.holding, .modifierReleased(let time)):
            guard time - startedAt < minHold else { return end(.finish) }
            state = .waitingForSecondPress(since: time)
            return []
        case (.holding, .tick(let time)):
            return time - startedAt >= maxHold ? end(.finish) : []
        case (.holding, .pressed):
            return []

        case (.waitingForSecondPress(let release), .pressed(let time)):
            guard time - release <= secondPressWithin else { return end(.cancel) + start(at: time) }
            state = .handsFree
            return [.goHandsFree]
        case (.waitingForSecondPress(let release), .tick(let time)):
            return time - release > secondPressWithin ? end(.cancel) : []
        case (.waitingForSecondPress, _):
            return []

        case (.handsFree, .pressed):
            return end(.finish)
        case (.handsFree, .tick(let time)):
            return time - startedAt >= maxHandsFree ? end(.finishUnattended) : []
        case (.handsFree, _):
            return []
        }
    }

    /// Ends the recording for another reason than the keys.
    public mutating func stop() -> [HotkeyAction] {
        guard isActive else { return [] }
        return end(isUndecided ? .cancel : .finishUnattended)
    }

    /// There is no recording any more, or none could be started.
    public mutating func reset() {
        state = .idle
    }

    private mutating func start(at time: TimeInterval) -> [HotkeyAction] {
        state = .holding
        startedAt = time
        return [.start]
    }

    private mutating func end(_ action: HotkeyAction) -> [HotkeyAction] {
        state = .idle
        return [action]
    }
}

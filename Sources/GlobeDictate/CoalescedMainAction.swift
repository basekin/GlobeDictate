import Foundation
import os

/// Runs `action` on the main thread shortly after `schedule`. Further calls until then are merged
/// into the same run. `schedule` never blocks and may be called from any thread.
final class CoalescedMainAction: Sendable {
    private let delay: TimeInterval
    private let action: @Sendable () -> Void
    private let isScheduled = OSAllocatedUnfairLock(initialState: false)

    init(delay: TimeInterval, action: @escaping @Sendable () -> Void) {
        self.delay = delay
        self.action = action
    }

    func schedule() {
        let isFirst = isScheduled.withLock { scheduled in
            defer { scheduled = true }
            return !scheduled
        }
        guard isFirst else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            // Cleared first: a change that arrives while the action runs gets a run of its own.
            isScheduled.withLock { $0 = false }
            action()
        }
    }
}

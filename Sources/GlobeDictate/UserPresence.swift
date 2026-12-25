import AppKit

/// Tells when nobody who may use the app is at the screen: it is locked, or another user is active.
@MainActor
final class UserPresence {
    var isAway: Bool { isLocked || isOtherUserActive }
    var onLeave: () -> Void = {}

    private var isLocked = false
    private var isOtherUserActive = false

    /// The centers are replaced in tests.
    init(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        system: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        workspace.addObserver(
            self, selector: #selector(userLeft), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(userCame), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        // Not documented, but there is no other sign of the lock screen.
        for (name, selector) in [("com.apple.screenIsLocked", #selector(locked)), ("com.apple.screenIsUnlocked", #selector(unlocked))] {
            if let system = system as? DistributedNotificationCenter {
                // The app is never active, so notifications must not wait for activation.
                system.addObserver(
                    self, selector: selector, name: .init(name), object: nil, suspensionBehavior: .deliverImmediately)
            } else {
                system.addObserver(self, selector: selector, name: .init(name), object: nil)
            }
        }
    }

    @objc private func locked() { change { isLocked = true } }
    @objc private func unlocked() { change { isLocked = false } }
    @objc private func userLeft() { change { isOtherUserActive = true } }
    @objc private func userCame() { change { isOtherUserActive = false } }

    private func change(_ body: () -> Void) {
        let wasAway = isAway
        body()
        if isAway, !wasAway { onLeave() }
    }
}

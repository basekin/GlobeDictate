import AppKit

/// Tells whether anybody can see the menu bar icon: not while the displays sleep, the screen is
/// locked, another user is active or the menu bar is hidden.
@MainActor
final class IconWatcher {
    private let onChange: (Bool) -> Void
    private weak var button: NSStatusBarButton?
    private var isAsleep = false
    private var isLocked = false
    private var isOtherUserActive = false
    private var wasSeen = true

    init(button: NSStatusBarButton?, onChange: @escaping (Bool) -> Void) {
        self.button = button
        self.onChange = onChange
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(slept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(woke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(userLeft), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(userCame), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        // Not documented, but there is no other sign of the lock screen.
        let system = DistributedNotificationCenter.default()
        system.addObserver(self, selector: #selector(locked), name: .init("com.apple.screenIsLocked"), object: nil)
        system.addObserver(self, selector: #selector(unlocked), name: .init("com.apple.screenIsUnlocked"), object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // From any window: macOS may give the button another one.
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil
        )
    }

    @objc private func slept() { isAsleep = true; update() }
    @objc private func woke() { isAsleep = false; update() }
    @objc private func locked() { isLocked = true; update() }
    @objc private func unlocked() { isLocked = false; update() }
    @objc private func userLeft() { isOtherUserActive = true; update() }
    @objc private func userCame() { isOtherUserActive = false; update() }

    @objc private func screensChanged() { update() }

    @objc private func visibilityChanged(_ notification: Notification) {
        if let window = button?.window, notification.object as? NSWindow === window { update() }
    }

    private func update() {
        // With several displays each menu bar has a copy of the icon. macOS does not tell whether a
        // copy is visible, so the icon goes on even if the menu bar with the original is hidden.
        let isInView = NSScreen.screens.count > 1 || button?.window?.occlusionState.contains(.visible) ?? true
        let isSeen = isInView && !isAsleep && !isLocked && !isOtherUserActive
        guard isSeen != wasSeen else { return }
        wasSeen = isSeen
        onChange(isSeen)
    }
}

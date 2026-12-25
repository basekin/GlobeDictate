import AppKit

/// Brings one of our windows to the front and later gives the focus back to the app it came from.
@MainActor
struct FocusLoan {
    private var previousApp: NSRunningApplication?

    mutating func take(for window: NSWindow) {
        remember()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // macOS may refuse to activate the app; the window must not stay behind others then.
        window.orderFrontRegardless()
    }

    /// For a window that comes to the front by itself.
    mutating func remember() {
        if !NSApp.isActive { previousApp = NSWorkspace.shared.frontmostApplication }
    }

    /// The user went on in this app.
    mutating func follow(_ app: NSRunningApplication) {
        previousApp = app
    }

    mutating func giveBack() {
        // Not if the user is elsewhere by now, for example in System Settings.
        if NSApp.isActive, let previousApp, !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate(from: .current)
        }
        previousApp = nil
    }
}

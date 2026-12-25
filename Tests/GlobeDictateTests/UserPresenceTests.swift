import AppKit
import Testing
@testable import GlobeDictate

/// With centers of its own, so that no other app hears of a locked screen.
@MainActor
@Suite struct UserPresenceTests {
    @Test func lockedScreenAndOtherUserCountAsAway() {
        let workspace = NotificationCenter(), system = NotificationCenter()
        let presence = UserPresence(workspace: workspace, system: system)
        var departures = 0
        presence.onLeave = { departures += 1 }
        #expect(!presence.isAway)
        system.post(name: .init("com.apple.screenIsLocked"), object: nil)
        #expect(presence.isAway && departures == 1)
        // Switching users from the lock screen: gone already.
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(departures == 1)
        system.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        #expect(presence.isAway)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(!presence.isAway)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(presence.isAway && departures == 2)
    }
}

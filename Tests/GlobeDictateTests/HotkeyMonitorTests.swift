import Carbon
import Testing
@testable import GlobeDictate

@MainActor
@Suite struct HotkeyMonitorTests {
    /// The event handler keeps a pointer to the monitor, so it is never released.
    private static let monitor = HotkeyMonitor()

    @Test func reportedReleaseIsDoubtedOnlyWhileTypingLive() {
        for isSecure in [true, false] {
            for isDown in [true, false] {
                #expect(HotkeyMonitor.isRelease(isTypingLive: false, isSecureInput: isSecure, isKeyDown: isDown))
            }
        }
        #expect(!HotkeyMonitor.isRelease(isTypingLive: true, isSecureInput: false, isKeyDown: true))
        #expect(HotkeyMonitor.isRelease(isTypingLive: true, isSecureInput: false, isKeyDown: false))
        #expect(HotkeyMonitor.isRelease(isTypingLive: true, isSecureInput: true, isKeyDown: true))
    }

    /// Holds the real ⌃⌥M for a moment. Does nothing if another app, such as an installed
    /// Globe Dictate, has it.
    @Test func registersOnRetryOnceTheHotkeyIsFree() throws {
        var blocker: EventHotKeyRef?
        let status = RegisterEventHotKey(
            KeyLayout.keyCode(for: "m") ?? UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey),
            EventHotKeyID(signature: 0x7465_7374, id: 1),
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &blocker
        )
        guard status == noErr, let blocker else { return }

        let monitor = Self.monitor
        var changes: [String?] = []
        monitor.onRegistrationChange = { changes.append($0?.localizedDescription) }
        #expect(throws: HotkeyError.self) { try monitor.start() }
        monitor.retryRegistration()
        #expect(changes == [HotkeyError.inUse.localizedDescription])

        UnregisterEventHotKey(blocker)
        monitor.retryRegistration()
        #expect(changes.count == 2 && changes.last == .some(nil))
        // Registered: nothing left to retry.
        monitor.retryRegistration()
        #expect(changes.count == 2)
        monitor.unregister()
    }
}

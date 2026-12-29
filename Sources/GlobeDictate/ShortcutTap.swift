import AppKit
import GlobeDictateCore
import os

/// Sees every key event before the focused app does, and keeps the keys of the shortcuts from it.
///
/// The system waits for the callback before it delivers a key, so the callback has a thread of its
/// own and does next to nothing. No key is ever logged or kept.
final class ShortcutTap {
    /// On the main thread, in order.
    var onEvent: (ShortcutFilter.Event, _ time: TimeInterval) -> Void = { _, _ in }

    private let filter: OSAllocatedUnfairLock<ShortcutFilter>
    private let hasAccess: () -> Bool
    /// Set before the thread starts, and not changed after it.
    private var port: CFMachPort?

    init(_ filter: ShortcutFilter, hasAccess: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.filter = OSAllocatedUnfairLock(initialState: filter)
        self.hasAccess = hasAccess
    }

    var isHeld: Bool { filter.withLock { $0.isHeld } }
    /// Whether the key is down, but was kept from the app.
    func isSwallowed(_ code: UInt32) -> Bool { filter.withLock { $0.isSwallowed(code) } }
    /// Keys the user pressed that were not a shortcut.
    /// `hidden`: those of them that may only have been missed.
    var otherKeyPresses: (all: Int, hidden: Int) { filter.withLock { ($0.otherKeyPresses, $0.hiddenKeyPresses) } }

    func change(_ body: @Sendable (inout ShortcutFilter) -> Void) {
        filter.withLock(body)
    }

    static let keyEvents = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }

    /// False if the system does not allow it. To be called once. The arguments are for tests, which
    /// must not touch the user's keys.
    func start(
        mask: CGEventMask = keyEvents,
        makeSource: (CFMachPort) -> CFRunLoopSource? = { CFMachPortCreateRunLoopSource(nil, $0, 0) }
    ) -> Bool {
        // Where events come from the hardware: before macOS looks for its own fn shortcuts, and
        // before our synthetic keys, which are posted into the session, are added.
        // Every port made here is a tap that the system waits for, until it is invalidated.
        var port: CFMachPort?
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] where port == nil {
            port = CGEvent.tapCreate(
                tap: location, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let tap = Unmanaged<ShortcutTap>.fromOpaque(context).takeUnretainedValue()
                    return tap.handle(type, event) ? nil : Unmanaged.passUnretained(event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        }
        guard let port else { return false }
        guard let source = makeSource(port) else {
            CFMachPortInvalidate(port)
            return false
        }
        self.port = port
        // The thread keeps `self` for as long as the callback may be called.
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            // Ends once the port is invalid and with it the only source.
            while CFMachPortIsValid(port) { CFRunLoopRunInMode(.defaultMode, 60, false) }
            withExtendedLifetime(self) {}
        }
        thread.name = "local.globedictate.shortcut"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    /// For good. Keys no longer pass through here.
    func stop() {
        guard let port else { return }
        // Not disabled first: the system then takes a while to remove it (measured, up to 30 ms).
        CFMachPortInvalidate(port)
    }

    /// Switches it on again if the system has switched it off.
    func revive() {
        guard let port, CFMachPortIsValid(port), !CGEvent.tapIsEnabled(tap: port) else { return }
        filter.withLock { $0.eventsWereMissed() }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// On the tap's thread. Whether the event is kept from everyone else.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let kind: ShortcutFilter.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .flagsChanged: kind = .modifiers
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            filter.withLock { $0.eventsWereMissed() }
            // Without access, insisting could block the keyboard for everyone.
            if hasAccess() { revive() }
            return false
        default: return false
        }
        // Our own synthetic keys, in case the tap had to be placed in the session.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return false }
        let time = ProcessInfo.processInfo.systemUptime
        let code = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags, isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let verdict = filter.withLock { $0.handle(kind, code: code, flags: flags, isRepeat: isRepeat) }
        if let event = verdict.event {
            DispatchQueue.main.async { [self] in onEvent(event, time) }
        }
        return verdict.isSwallowed
    }
}

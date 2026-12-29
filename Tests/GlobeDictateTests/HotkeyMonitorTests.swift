import AppKit
import Carbon
import GlobeDictateCore
import Testing
@testable import GlobeDictate

private let controlOptionM = Shortcut(character: "m", code: 46, modifiers: [.control, .option])

/// Made-up key events, handed straight to the tap's handler. None is posted.
private func keyEvent(_ code: UInt32, _ isDown: Bool, _ flags: CGEventFlags = .maskSecondaryFn, isRepeat: Bool = false) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown)!
    event.flags = flags
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    // As from the keyboard. Events made here carry this process's number.
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return event
}

@MainActor
@Suite struct HotkeyMonitorTests {
    /// The event handler keeps a pointer to the monitor, so it is never released. It gets no tap: a
    /// real one would take the user's keys.
    private static let monitor = HotkeyMonitor(
        shortcut: controlOptionM, system: .init(hasAccess: { false }, startTap: { _ in false })
    )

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
        #expect(changes == [HotkeyError.inUse(controlOptionM).localizedDescription])
        #expect(changes[0]?.contains("⌃⌥M") == true)

        UnregisterEventHotKey(blocker)
        monitor.retryRegistration()
        #expect(changes.count == 2 && changes.last == .some(nil))
        // Registered: nothing left to retry.
        monitor.retryRegistration()
        #expect(changes.count == 2)
        monitor.unregister()
    }

    @Test func fnIsLeftToTheTap() {
        #expect(Shortcut.Modifiers([.control, .option]).carbon == UInt32(controlKey | optionKey))
        #expect(Shortcut.Modifiers([.shift, .command]).carbon == UInt32(shiftKey | cmdKey))
        #expect(Shortcut.Modifiers.fn.carbon == 0)
    }
}

/// The monitor with an event tap that is never really created.
@MainActor
@Suite(.serialized)
final class TapMonitorTests {
    private var hasAccess = true
    private var canStart = true
    private var isSecure = false
    private var physicalKeys: Set<UInt32> = []
    private var flags: CGEventFlags = []
    private var taps: [ShortcutTap] = []
    private var events: [HotkeyEvent] = []
    private var changes: [HotkeyError?] = []
    private var extras: [ExtraShortcut] = []
    private let m = KeyLayout.keyCode(of: .standard)
    private let v = KeyLayout.keyCode(of: ExtraShortcut.typeWaitingText.shortcut)
    private let fnControl: CGEventFlags = [.maskSecondaryFn, .maskControl]
    private lazy var monitor: HotkeyMonitor = {
        let monitor = HotkeyMonitor(shortcut: .standard, system: .init(
            hasAccess: { self.hasAccess },
            startTap: {
                if self.canStart { self.taps.append($0) }
                return self.canStart
            },
            isSecureInput: { self.isSecure }, isKeyDown: { self.physicalKeys.contains($0) }, flags: { self.flags }
        ))
        monitor.onEvent = { self.events.append($0) }
        monitor.onExtraShortcut = { self.extras.append($0) }
        monitor.onRegistrationChange = { self.changes.append($0) }
        return monitor
    }()

    /// Hands events to the tap as its thread does, and lets the main queue deliver what follows.
    private func send(_ all: CGEvent...) async -> [Bool] {
        let swallowed = all.map { event in taps.last!.handle(event.type, event) }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        return swallowed
    }

    private var kinds: [String] {
        events.compactMap {
            switch $0 {
            case .pressed: "pressed"
            case .released: "released"
            case .modifierReleased: "modifier"
            case .tick: nil
            }
        }
    }

    @Test func pressIsSwallowedAndReported() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        let before = ProcessInfo.processInfo.systemUptime
        #expect(await send(keyEvent(m, true), keyEvent(m, true, isRepeat: true)) == [true, true])
        #expect(kinds == ["pressed"])
        guard case .pressed(let time)? = events.first else { return }
        #expect(time >= before && time <= GetCurrentEventTime())
        #expect(!monitor.areKeysUp || flags.isEmpty)
        #expect(await send(keyEvent(m, false), keyEvent(m, true, []), keyEvent(m, false, [])) == [true, false, false])
        #expect(kinds.prefix(2) == ["pressed", "released"])
        #expect(monitor.watch.otherPresses?().all == 1)
    }

    @Test func ownKeysPassAndDoNotCount() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        let own = keyEvent(m, true)
        own.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        #expect(await send(own) == [false])
        #expect(events.isEmpty)
        #expect(monitor.watch.otherPresses?().all == 0)
    }

    @Test func missingAccessIsReportedAndNoticedLater() throws {
        hasAccess = false
        #expect(throws: HotkeyError.noAccess(.standard)) { try self.monitor.start() }
        defer { monitor.unregister() }
        monitor.checkAccess()
        #expect(taps.isEmpty && changes.isEmpty)
        hasAccess = true
        monitor.checkAccess()
        #expect(taps.count == 1 && changes == [nil])
        hasAccess = false
        monitor.checkAccess()
        monitor.checkAccess()
        #expect(changes == [nil, .noAccess(.standard)])
        hasAccess = true
        monitor.checkAccess()
        #expect(taps.count == 2 && changes.last == .some(nil))
    }

    /// Nobody calls `checkAccess` here: the monitor looks by itself.
    @Test func accessGivenLaterWorksWithoutARestart() async throws {
        hasAccess = false
        try? monitor.start()
        defer { monitor.unregister() }
        hasAccess = true
        #expect(await eventually { !self.taps.isEmpty })
        _ = await send(keyEvent(m, true))
        #expect(kinds == ["pressed"])
    }

    @Test func tapThatCannotBeCreatedIsReported() {
        canStart = false
        #expect(throws: HotkeyError.failed(.standard, OSStatus(eventInternalErr))) { try self.monitor.start() }
        monitor.unregister()
    }

    @Test func releaseMissedUnderSecureInputEndsThePress() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        flags = .maskSecondaryFn
        physicalKeys = [m]
        _ = await send(keyEvent(m, true))
        #expect(await eventually { self.events.count > 2 })
        #expect(kinds == ["pressed"])
        isSecure = true
        physicalKeys = []
        #expect(await eventually { self.kinds == ["pressed", "released"] })
    }

    /// What was typed under secure input is hidden from the tap.
    @Test func secureInputDuringADictationCountsAsTyping() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        monitor.needsTicks = { true }
        _ = await send(keyEvent(m, true), keyEvent(m, false))
        let watch = monitor.watch
        #expect(watch.otherPresses?().all == 0)
        isSecure = true
        #expect(await eventually { watch.otherPresses?().all != 0 })
        monitor.needsTicks = { false }
    }

    /// The tap swallowed the key, so the system may not know that it is down.
    @Test func heldKeyNeedsNoHelpFromTheSystem() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        _ = await send(keyEvent(m, true))
        #expect(await eventually { self.events.count > 5 })
        #expect(kinds == ["pressed"])
        _ = await send(keyEvent(m, false))
        #expect(kinds.prefix(2) == ["pressed", "released"])
    }

    @Test func ticksGoOnWhileTheyAreNeeded() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        var isNeeded = true
        monitor.needsTicks = { isNeeded }
        _ = await send(keyEvent(m, true), keyEvent(m, false))
        let count = events.count
        #expect(await eventually { self.events.count > count + 5 })
        isNeeded = false
        // One may be on its way already, longer on a busy Mac.
        try await Task.sleep(for: .milliseconds(400))
        let last = events.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(events.count == last)
    }

    /// When a recording starts, the main thread is busy; a poll must not overtake the keys.
    @Test func eventsThatWaitedComeBeforeALatePoll() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        _ = await send(keyEvent(m, true))
        let now = GetCurrentEventTime()
        events = []
        monitor.poll(at: now + 5)
        #expect(events.isEmpty)
        monitor.poll(at: now + 5.03)
        #expect(events == [.tick(at: now + 5.03)])
    }

    @Test func whileChoosingTheShortcutDoesNothing() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        var captured: [UInt32] = []
        monitor.beginCapture { code, _ in captured.append(code) }
        #expect(await send(keyEvent(m, true), keyEvent(m, false), keyEvent(40, true)) == [true, true, true])
        #expect(captured == [m, 40] && events.isEmpty)
        monitor.endCapture()
        #expect(await send(keyEvent(40, false), keyEvent(m, true)) == [true, true])
        #expect(kinds == ["pressed"])
        #expect(taps.count == 1)
    }

    @Test func newShortcutReplacesTheOldOne() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        let new = KeyLayout.shortcut(code: 40, modifiers: [.fn, .control])
        try monitor.use(new)
        #expect(monitor.shortcut == new)
        #expect(await send(keyEvent(m, true)) == [false])
        #expect(await send(keyEvent(40, true, [.maskSecondaryFn, .maskControl])) == [true])
        #expect(kinds == ["pressed"])
    }

    @Test func refusedShortcutLeavesTheOldOne() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        // Held by "another app" for a moment; an unusual one, so that nobody misses it.
        let taken = Shortcut(character: nil, code: 90, modifiers: [.control, .option, .shift, .command])
        var blocker: EventHotKeyRef?
        let status = RegisterEventHotKey(
            taken.code, taken.modifiers.carbon, EventHotKeyID(signature: 0x7465_7374, id: 2),
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &blocker
        )
        guard status == noErr, let blocker else { return }
        defer { UnregisterEventHotKey(blocker) }
        #expect(throws: HotkeyError.inUse(taken)) { try self.monitor.use(taken) }
        #expect(monitor.shortcut == .standard)
        _ = await send(keyEvent(m, true))
        #expect(kinds == ["pressed"])
    }

    // MARK: Extra shortcuts

    @Test func trialModeIsAlwaysWatched() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        #expect(await send(
            keyEvent(m, true, fnControl), keyEvent(m, true, isRepeat: true), keyEvent(m, false, [])
        ) == [true, true, true])
        #expect(extras == [.trialMode] && events.isEmpty)
        #expect(monitor.watch.otherPresses?().all == 0)
    }

    @Test func waitingTextIsWatchedOnlyWhenEnabled() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        #expect(await send(keyEvent(v, true), keyEvent(v, false)) == [false, false])
        monitor.setEnabled(true, .typeWaitingText)
        #expect(await send(keyEvent(v, true)) == [true])
        monitor.setEnabled(false, .typeWaitingText)
        #expect(await send(keyEvent(v, true, isRepeat: true), keyEvent(v, false)) == [true, true])
        #expect(await send(keyEvent(v, true), keyEvent(v, false)) == [false, false])
        #expect(extras == [.typeWaitingText])
    }

    @Test func extrasDoNothingDuringARecordingButAreSwallowed() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        monitor.setEnabled(true, .typeWaitingText)
        var isRecording = true
        monitor.needsTicks = { isRecording }
        #expect(await send(keyEvent(v, true), keyEvent(v, false)) == [true, true])
        #expect(await send(keyEvent(m, true, fnControl), keyEvent(m, false, fnControl)) == [true, true])
        #expect(extras.isEmpty)
        isRecording = false
        _ = await send(keyEvent(v, true), keyEvent(v, false))
        #expect(extras == [.typeWaitingText])
    }

    @Test func extrasDoNothingWhileChoosing() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        monitor.setEnabled(true, .typeWaitingText)
        var captured: [UInt32] = []
        monitor.beginCapture { code, _ in captured.append(code) }
        _ = await send(keyEvent(v, true), keyEvent(v, false), keyEvent(m, true, fnControl), keyEvent(m, false, fnControl))
        #expect(captured == [v, m] && extras.isEmpty)
        monitor.endCapture()
        _ = await send(keyEvent(v, true), keyEvent(v, false))
        #expect(extras == [.typeWaitingText])
    }

    @Test func dictationKeepsKeysThatAnExtraHasToo() async throws {
        try monitor.start()
        defer { monitor.unregister() }
        try monitor.use(ExtraShortcut.trialMode.shortcut)
        _ = await send(keyEvent(m, true, fnControl), keyEvent(m, false, fnControl))
        #expect(kinds.prefix(2) == ["pressed", "released"] && extras.isEmpty)
        // Free again for the extra one.
        try monitor.use(.standard)
        _ = await send(keyEvent(m, true, fnControl), keyEvent(m, false, fnControl))
        #expect(extras == [.trialMode])
    }

    /// The tap comes and goes with the permission, and the registered shortcut does not mind.
    @Test func extrasGetATapAlthoughDictationNeedsNone() async throws {
        hasAccess = false
        // The event handler keeps a pointer to the monitor.
        _ = Unmanaged.passRetained(monitor)
        defer { monitor.unregister() }
        // An unusual one, so that nobody misses it.
        let withoutFn = Shortcut(character: nil, code: 79, modifiers: [.control, .option, .shift, .command])
        try monitor.use(withoutFn)
        #expect(taps.isEmpty)
        hasAccess = true
        monitor.checkAccess()
        #expect(taps.count == 1)
        #expect(await send(keyEvent(m, true), keyEvent(m, false)) == [false, false])
        #expect(await send(keyEvent(m, true, fnControl), keyEvent(m, false, fnControl)) == [true, true])
        #expect(extras == [.trialMode] && events.isEmpty)
        // The tap does not know the shortcut, so it can answer for neither of these.
        #expect(monitor.watch.otherPresses == nil)
        physicalKeys = [withoutFn.code]
        #expect(!monitor.areKeysUp)
        physicalKeys = []
        #expect(monitor.areKeysUp)

        hasAccess = false
        monitor.checkAccess()
        hasAccess = true
        canStart = false
        monitor.checkAccess()
        #expect(taps.count == 1)
        canStart = true
        monitor.checkAccess()
        #expect(taps.count == 2 && changes.isEmpty)

        // The same tap goes on when the shortcut changes.
        try monitor.use(.standard)
        _ = await send(keyEvent(m, true), keyEvent(m, false))
        #expect(kinds.prefix(2) == ["pressed", "released"] && taps.count == 2)
    }
}

@MainActor
@Suite struct KeyLayoutTests {
    @Test func pressedKeyIsFoundAgain() {
        for code in UInt32(0)..<128 {
            let shortcut = KeyLayout.shortcut(code: code, modifiers: .fn)
            #expect(KeyLayout.keyCode(of: shortcut) == code)
        }
        #expect(KeyLayout.shortcut(code: 49, modifiers: .fn).character == nil)
        #expect(KeyLayout.shortcut(code: 96, modifiers: []).character == nil)
        #expect(KeyLayout.shortcut(code: 83, modifiers: .fn).name() == "fn+Num 1")
    }
}

import Carbon
import Foundation
import GlobeDictateCore
import os

enum HotkeyError: LocalizedError, Equatable {
    case inUse(Shortcut)
    case failed(Shortcut, OSStatus)
    /// Only an event tap can see fn, and macOS does not allow one yet, or no longer.
    case noAccess(Shortcut)

    var errorDescription: String? {
        switch self {
        case .inUse(let shortcut): Text.hotkeyInUse(shortcut.name())
        case .failed(let shortcut, let status): Text.hotkeyFailed(shortcut.name(), status)
        case .noAccess(let shortcut): Text.hotkeyNoAccess(shortcut.name())
        }
    }
}

/// Reports presses and releases of the shortcut, and presses of the extra ones. Main thread only; must
/// live as long as the app.
///
/// There are two ways to notice it, and one is in use at a time. A shortcut with fn needs an event
/// tap and with it the Accessibility permission. All others are registered with the system. While
/// such a key is held, it is also registered with fewer modifiers: if a modifier is released
/// first, the repeating key would otherwise be typed into the focused app.
///
/// The extra shortcuts always need the tap. So there can be one although the shortcut is registered
/// with the system, which then works with or without it: a tap alone does not say how the shortcut
/// arrives, `shortcut.needsEventTap` does.
final class HotkeyMonitor {
    /// What it needs from the system; replaced in tests.
    struct System {
        var hasAccess: () -> Bool = { AXIsProcessTrusted() }
        var startTap: (ShortcutTap) -> Bool = { $0.start() }
        var isSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
        var isKeyDown: (UInt32) -> Bool = PhysicalKeys.isDown
        var flags: () -> CGEventFlags = { PhysicalKeys.flags }
    }

    var onEvent: (HotkeyEvent) -> Void = { _ in }
    /// Once for each press, but not during a recording and not while a shortcut is chosen.
    var onExtraShortcut: (ExtraShortcut) -> Void = { _ in }
    /// Whether synthetic keys may have been on their way at that time.
    var isTypingLive: (TimeInterval) -> Bool = { _ in false }
    /// Whether `.tick` events are needed although the key is up: a recording is going on.
    var needsTicks: () -> Bool = { false }
    /// The shortcut stopped working (non-nil) or works again (nil): after a keyboard layout change,
    /// a retry, or a change of the Accessibility permission.
    var onRegistrationChange: (HotkeyError?) -> Void = { _ in }

    private static let signature: OSType = 0x4744_6374  // 'GDct'
    private static let mainID: UInt32 = 1
    private static let pollInterval = 0.03
    private static let accessInterval = 1.0

    private(set) var shortcut: Shortcut
    private var keyCode: UInt32
    /// Watched whenever there is a tap. The keys of all others go to the app.
    private var enabledExtras: Set<ExtraShortcut> = [.trialMode]
    private let system: System
    /// How often the hotkey was pressed so far. Read on other threads too.
    private let pressCount = OSAllocatedUnfairLock(initialState: 0)
    private var hotkey: EventHotKeyRef?
    private var guards: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var tap: ShortcutTap?
    private var accessTimer: Timer?
    private var onCapture: ((UInt32, Shortcut.Modifiers) -> Void)?
    private var press: HotkeyPressTracker?
    private var timer: Timer?
    private var polledAt: TimeInterval = 0
    private var layoutChangedDuringPress = false

    init(shortcut: Shortcut = .standard, system: System = System()) {
        self.shortcut = shortcut
        self.system = system
        keyCode = KeyLayout.keyCode(of: shortcut)
    }

    func start() throws {
        // The app is never active, so notifications must not wait for activation.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(layoutChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        try register()
    }

    /// Changes the shortcut. If the new one cannot be used, the old one stays.
    func use(_ new: Shortcut) throws {
        let old = shortcut
        onCapture = nil
        tap?.change { $0.isCapturing = false }
        shortcut = new
        do {
            try register()
        } catch {
            shortcut = old
            // Its own trouble, if any, is known already.
            try? register()
            throw error
        }
    }

    /// Tries again if the hotkey could not be registered; the app that had it may be gone, or the
    /// permission given.
    func retryRegistration() {
        if !isRegistered, onCapture == nil { registerAgain() }
    }

    /// Whether the extra shortcut is watched, from the next key on. If the user has chosen the same
    /// keys for dictation, they stay with dictation.
    func setEnabled(_ isEnabled: Bool, _ extra: ExtraShortcut) {
        guard isEnabled != enabledExtras.contains(extra) else { return }
        if isEnabled { enabledExtras.insert(extra) } else { enabledExtras.remove(extra) }
        updateTap()
    }

    func unregister() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        tap?.stop()
        tap = nil
        accessTimer?.invalidate()
        accessTimer = nil
        endPress()
    }

    // MARK: - For the rest of the app

    /// How live typing tells the shortcut from other keys, for one recording.
    var watch: HotkeyWatch {
        HotkeyWatch(
            code: keyCode, presses: { [pressCount] in pressCount.withLock { $0 } },
            // For the tap, a registered shortcut is a key like any other.
            otherPresses: shortcut.needsEventTap ? tap.map { tap in { tap.otherKeyPresses } } : nil,
            isSwallowed: { [tap] in tap?.isSwallowed($0) ?? false }
        )
    }

    /// Whether a paste command would arrive as such. The tap keeps a held key from the app anyway,
    /// if the shortcut comes through it.
    var areKeysUp: Bool {
        system.flags().isDisjoint(with: [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn])
            && (shortcut.needsEventTap && tap != nil || !system.isKeyDown(keyCode))
    }

    // MARK: - Choosing another shortcut

    /// Until `endCapture` or `use`, the shortcut does nothing, so that its keys can be chosen again.
    /// `onCapture` gets the keys pressed with fn, which macOS might take for itself. All others
    /// arrive in the window as usual.
    func beginCapture(_ onCapture: @escaping (UInt32, Shortcut.Modifiers) -> Void) {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        endPress()
        self.onCapture = onCapture
        if tap == nil { _ = startTap() }
        tap?.change { $0.isCapturing = true }
    }

    func endCapture() {
        guard onCapture != nil else { return }
        onCapture = nil
        tap?.change { $0.isCapturing = false }
        registerAgain()
    }

    // MARK: - Registration

    private var isRegistered: Bool { shortcut.needsEventTap ? tap != nil : hotkey != nil }

    private func register() throws {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        keyCode = KeyLayout.keyCode(of: shortcut)
        if shortcut.needsEventTap {
            try registerTap()
        } else {
            // The layout was just looked at.
            layoutChangedDuringPress = false
            endPress()
            // Only for the extra shortcuts, whose trouble must not get in the way of dictation.
            try? registerTap()
            try registerHotkey()
        }
        Log.hotkey.notice("registered, \(self.shortcut.needsEventTap ? "event tap" : "hotkey", privacy: .public)")
    }

    private func registerAgain() {
        do {
            try register()
            onRegistrationChange(nil)
        } catch {
            onRegistrationChange(error as? HotkeyError)
        }
    }

    @objc private func layoutChanged() {
        guard press == nil else {
            layoutChangedDuringPress = true
            return
        }
        guard onCapture == nil else { return }
        if !isRegistered || KeyLayout.keyCode(of: shortcut) != keyCode {
            registerAgain()
        } else {
            updateTap()
        }
    }

    // MARK: - Event tap

    private func registerTap() throws {
        watchAccess()
        guard system.hasAccess() else {
            tap?.stop()
            tap = nil
            throw HotkeyError.noAccess(shortcut)
        }
        if tap != nil {
            updateTap()
        } else if !startTap() {
            // Tried again every second, so not logged for good.
            Log.hotkey.debug("the event tap could not be created")
            throw HotkeyError.failed(shortcut, OSStatus(eventInternalErr))
        }
    }

    private func startTap() -> Bool {
        guard system.hasAccess() else { return false }
        let new = ShortcutTap(ShortcutFilter(), hasAccess: system.hasAccess)
        new.onEvent = { [weak self, weak new] event, time in
            guard let self, let new, tap === new else { return }
            handle(event, at: time)
        }
        watchKeys(with: new)
        guard system.startTap(new) else { return false }
        tap = new
        watchAccess()
        return true
    }

    private func updateTap() {
        if let tap { watchKeys(with: tap) }
    }

    private func watchKeys(with tap: ShortcutTap) {
        let main = shortcut.needsEventTap ? ShortcutFilter.Key(code: keyCode, modifiers: shortcut.modifiers) : nil
        // Looked up here, so that the tap has nothing to do with layouts.
        let extras = ExtraShortcut.allCases.filter(enabledExtras.contains).map {
            (extra: $0, key: ShortcutFilter.Key(
                code: KeyLayout.keyCode(of: $0.shortcut), modifiers: $0.shortcut.modifiers
            ))
        }
        tap.change { $0.watch(main, extras: extras) }
    }

    /// macOS does not say when the permission is given or taken away. A tap must not outlive it: it
    /// would hold up every key on the Mac.
    private func watchAccess() {
        guard accessTimer == nil else { return }
        let timer = Timer(timeInterval: Self.accessInterval, repeats: true) { [weak self] _ in self?.checkAccess() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        accessTimer = timer
    }

    func checkAccess() {
        let hasAccess = system.hasAccess()
        if let tap {
            guard !hasAccess else { return tap.revive() }
            tap.stop()
            self.tap = nil
            Log.hotkey.error("Accessibility access is gone")
            if shortcut.needsEventTap { onRegistrationChange(.noAccess(shortcut)) }
        } else if hasAccess, onCapture == nil {
            // Without the tap, a registered shortcut works all the same, so there is nothing to report.
            if shortcut.needsEventTap { registerAgain() } else { try? registerTap() }
        }
    }

    private func handle(_ event: ShortcutFilter.Event, at time: TimeInterval) {
        switch event {
        case .captured(let code, let modifiers):
            onCapture?(code, modifiers)
        case .pressed:
            guard onCapture == nil else { return }
            beginPress(at: time)
            onEvent(.pressed(at: time))
        case .modifierReleased:
            onEvent(.modifierReleased(at: time))
        case .released:
            press?.hotkeyReleased()
            onEvent(.released(at: time))
        case .extra(let extra):
            guard onCapture == nil, !needsTicks() else { return }
            onExtraShortcut(extra)
        }
    }

    // MARK: - Registered hotkey

    private func registerHotkey() throws {
        try installHandler()
        let status = RegisterEventHotKey(
            keyCode, shortcut.modifiers.carbon, EventHotKeyID(signature: Self.signature, id: Self.mainID),
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &hotkey
        )
        guard status == noErr else {
            Log.hotkey.error("registration failed: \(status)")
            throw status == eventHotKeyExistsErr ? HotkeyError.inUse(shortcut) : .failed(shortcut, status)
        }
    }

    private func installHandler() throws {
        guard handler == nil else { return }
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                return Unmanaged<HotkeyMonitor>.fromOpaque(context).takeUnretainedValue().handle(event)
            },
            types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard status == noErr else { throw HotkeyError.failed(shortcut, status) }
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &id
        )
        guard status == noErr, id.signature == Self.signature else { return OSStatus(eventNotHandledErr) }
        guard id.id == Self.mainID else { return noErr }  // a guard did its job

        // The event's own time: the main thread may have been busy since.
        let time = GetEventTime(event)
        if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
            hotkeyPressed(at: time)
        } else {
            hotkeyReleased(at: time)
        }
        return noErr
    }

    func hotkeyPressed(at time: TimeInterval) {
        // After a release that was doubted, the key that is still held is reported as pressed again.
        guard press?.hotkeyWasReleased ?? true else { return }
        beginPress(at: time)
        addGuards()
        onEvent(.pressed(at: time))
    }

    func hotkeyReleased(at time: TimeInterval) {
        guard Self.isRelease(
            isTypingLive: isTypingLive(time), isSecureInput: system.isSecureInput(),
            isKeyDown: PhysicalKeys.isHardwareDown(keyCode)
        ) else { return }
        press?.hotkeyReleased()
        onEvent(.released(at: time))
    }

    /// While our own keys are being sent, one of them might look like the release; polling will
    /// notice the real one. With secure input we type nothing, and the key state may be hidden.
    static func isRelease(isTypingLive: Bool, isSecureInput: Bool, isKeyDown: Bool) -> Bool {
        !isTypingLive || isSecureInput || !isKeyDown
    }

    private func addGuards() {
        guard guards.isEmpty else { return }
        for (index, modifiers) in shortcut.modifiers.properSubsets.enumerated() {
            var guardKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.mainID + 1 + UInt32(index))
            let status = RegisterEventHotKey(
                keyCode, modifiers.carbon, id, GetEventDispatcherTarget(), 0, &guardKey
            )
            if status == noErr, let guardKey {
                guards.append(guardKey)
            } else {
                Log.hotkey.error("guard registration failed: \(status)")
            }
        }
    }

    // MARK: - Polling

    private func beginPress(at time: TimeInterval) {
        pressCount.withLock { $0 += 1 }
        press = HotkeyPressTracker(pressedAt: time)
        guard timer == nil else { return }
        polledAt = GetCurrentEventTime()
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.poll(at: GetCurrentEventTime())
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func poll(at now: TimeInterval) {
        // The main thread was busy, as when a recording starts. Presses and releases that waited
        // carry their own times, so they come first.
        let isLate = now - polledAt > 2 * Self.pollInterval
        polledAt = isLate ? now + Self.pollInterval : now
        guard !isLate else { return }

        if let tap, system.isSecureInput() { tap.change { $0.keysWereHidden() } }
        var events = [HotkeyEvent.tick(at: now)]
        if var current = press {
            events = current.poll(
                modifiersDown: system.flags().isSuperset(of: shortcut.modifiers.flags), keyDown: isKeyDown, at: now
            )
            press = current
        }
        if press?.isOver == true { endPress() }
        events.forEach(onEvent)
        if press == nil, !needsTicks() { stopPolling() }
    }

    /// The tap knows best, but it misses the release while the keyboard is hidden from it by secure
    /// input, or if the system switched it off for a moment.
    private var isKeyDown: Bool {
        if let tap, tap.isHeld, !system.isSecureInput() { return true }
        return system.isKeyDown(keyCode)
    }

    private func endPress() {
        press = nil
        guards.forEach { UnregisterEventHotKey($0) }
        guards = []
        if layoutChangedDuringPress {
            layoutChangedDuringPress = false
            layoutChanged()
        }
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}

extension Shortcut.Modifiers {
    /// Without fn, which registered hotkeys do not know.
    var carbon: UInt32 {
        let keys: [(Shortcut.Modifiers, Int)] = [
            (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey),
        ]
        return keys.reduce(0) { contains($1.0) ? $0 | UInt32($1.1) : $0 }
    }
}

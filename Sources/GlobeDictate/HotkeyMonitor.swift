import Carbon
import Foundation
import GlobeDictateCore
import os

enum HotkeyError: LocalizedError {
    case inUse
    case failed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .inUse: Text.hotkeyInUse()
        case .failed(let status): Text.hotkeyFailed(status)
        }
    }
}

/// Reports presses and releases of ⌃⌥M. Main thread only; must live as long as the app.
///
/// While M is held, the same key is also registered with fewer modifiers: if ⌃ or ⌥ is released
/// first, the repeating M would otherwise be typed into the focused app.
final class HotkeyMonitor {
    var onEvent: (HotkeyEvent) -> Void = { _ in }
    /// Whether synthetic keys may be on their way.
    var isTypingLive: () -> Bool = { false }
    /// A later registration, after a keyboard layout change or a retry, failed (non-nil) or worked (nil).
    var onRegistrationChange: (HotkeyError?) -> Void = { _ in }

    private static let signature: OSType = 0x4744_6374  // 'GDct'
    private static let mainID: UInt32 = 1
    private static let guardModifiers = [0, controlKey, optionKey]
    private static let pollInterval = 0.03

    private(set) var keyCode = UInt32(kVK_ANSI_M)
    /// How often the hotkey was pressed so far. Read on other threads too.
    let pressCount = OSAllocatedUnfairLock(initialState: 0)
    private var hotkey: EventHotKeyRef?
    private var guards: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var press: HotkeyPressTracker?
    private var timer: Timer?
    private var layoutChangedDuringPress = false

    func start() throws {
        // The app is never active, so notifications must not wait for activation.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(layoutChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        try register()
    }

    /// Tries again if the hotkey could not be registered; the app that had it may be gone.
    func retryRegistration() {
        if hotkey == nil { registerAgain() }
    }

    func unregister() {
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
    }

    // MARK: - Registration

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
        guard status == noErr else { throw HotkeyError.failed(status) }
    }

    private func register() throws {
        try installHandler()
        unregister()
        keyCode = KeyLayout.keyCode(for: "m") ?? UInt32(kVK_ANSI_M)
        let status = RegisterEventHotKey(
            keyCode, UInt32(controlKey | optionKey),
            EventHotKeyID(signature: Self.signature, id: Self.mainID),
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &hotkey
        )
        guard status == noErr else {
            Log.hotkey.error("registration failed: \(status)")
            throw status == eventHotKeyExistsErr ? HotkeyError.inUse : HotkeyError.failed(status)
        }
        Log.hotkey.notice("registered, key code \(self.keyCode)")
    }

    @objc private func layoutChanged() {
        guard press == nil else {
            layoutChangedDuringPress = true
            return
        }
        guard hotkey == nil || KeyLayout.keyCode(for: "m") ?? UInt32(kVK_ANSI_M) != keyCode else { return }
        registerAgain()
    }

    private func registerAgain() {
        do {
            try register()
            onRegistrationChange(nil)
        } catch {
            onRegistrationChange(error as? HotkeyError)
        }
    }

    // MARK: - Events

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
            beginPress(at: time)
            onEvent(.pressed(at: time))
        } else if Self.isRelease(
            isTypingLive: isTypingLive(), isSecureInput: IsSecureEventInputEnabled(),
            isKeyDown: PhysicalKeys.isHardwareDown(keyCode)
        ) {
            press?.hotkeyReleased()
            onEvent(.released(at: time))
        }
        return noErr
    }

    /// While our own keys are being sent, one of them might look like the release; polling will
    /// notice the real one. With secure input we type nothing, and the key state may be hidden.
    static func isRelease(isTypingLive: Bool, isSecureInput: Bool, isKeyDown: Bool) -> Bool {
        !isTypingLive || isSecureInput || !isKeyDown
    }

    private func beginPress(at time: TimeInterval) {
        if press == nil { pressCount.withLock { $0 += 1 } }
        press = HotkeyPressTracker(pressedAt: time)
        addGuards()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        guard var current = press else { return }
        let events = current.poll(
            modifiersDown: PhysicalKeys.flags.isSuperset(of: [.maskControl, .maskAlternate]),
            keyDown: PhysicalKeys.isDown(keyCode), at: GetCurrentEventTime()
        )
        press = current
        if current.isOver { endPress() }
        events.forEach(onEvent)
    }

    private func endPress() {
        press = nil
        timer?.invalidate()
        timer = nil
        guards.forEach { UnregisterEventHotKey($0) }
        guards = []
        if layoutChangedDuringPress {
            layoutChangedDuringPress = false
            layoutChanged()
        }
    }

    private func addGuards() {
        guard guards.isEmpty else { return }
        for (index, modifiers) in Self.guardModifiers.enumerated() {
            var guardKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.mainID + 1 + UInt32(index))
            let status = RegisterEventHotKey(
                keyCode, UInt32(modifiers), id, GetEventDispatcherTarget(), 0, &guardKey
            )
            if status == noErr, let guardKey {
                guards.append(guardKey)
            } else {
                Log.hotkey.error("guard registration failed: \(status)")
            }
        }
    }
}

import AppKit
import Carbon
import GlobeDictateCore
import os

enum TypedKey: Equatable {
    case text(String)
    case backspace

    /// Key down and key up. The shortcut's modifiers may be physically held while these are sent, so the
    /// flags are set explicitly to none.
    func events(from source: CGEventSource) -> [CGEvent] {
        let code = self == .backspace ? kVK_Delete : 0
        return [true, false].compactMap { isDown in
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: isDown)
            event?.flags = []
            if case .text(let text) = self {
                let units = Array(text.utf16)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            return event
        }
    }
}

/// The app in front and the element that has the focus, nil if the app reports none.
struct Focus {
    var app: pid_t
    var element: AXUIElement?

    func isSame(as other: Focus) -> Bool {
        guard app == other.app else { return false }
        switch (element, other.element) {
        case (nil, nil): return true
        case (let element?, let other?): return CFEqual(element, other)
        default: return false
        }
    }
}

/// What an app says about its caret, in UTF-16 units.
struct CaretReading: Equatable {
    var position: Int
    var selectedLength: Int
    var textBefore: String
}

/// How the shortcut is told from the keys that the user types.
struct HotkeyWatch {
    var code: UInt32
    /// How often it was pressed so far.
    var presses: () -> Int
    /// Presses of other keys, counted by the event tap. nil without one: then they are worked out
    /// from what the hardware reports, which for a key that the tap swallows is not documented.
    var otherPresses: (() -> (all: Int, hidden: Int))?
    /// The key is down, but the tap kept it from the app.
    var isSwallowed: (UInt32) -> Bool = { _ in false }
}

/// Watches the real keyboard, mouse and focus, and sends keys. Its functions may be used on the
/// typing queue.
final class TypingSystem {
    enum Answer {
        case value(CFTypeRef)
        /// The app answered that there is no such thing.
        case none
        case noAnswer
    }

    /// The system calls; replaced in tests.
    struct Calls {
        var frontApp: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        var bundleIdentifier: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        var hasAccess: () -> Bool = { AXIsProcessTrusted() }
        var isSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
        /// The element that has the focus in the whole system. Often there is no answer.
        var systemFocus: () -> Answer = {
            TypingSystem.ask(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute, nil)
        }
        var read: (AXUIElement, _ attribute: String, _ parameter: CFTypeRef?) -> Answer = TypingSystem.ask
        var isSettable: (AXUIElement, _ attribute: String) -> Bool = {
            var isSettable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable($0, $1 as CFString, &isSettable) == .success && isSettable.boolValue
        }
        var count: (CGEventSourceStateID, CGEventType) -> UInt32 = { CGEventSource.counterForEventType($0, eventType: $1) }
        var isKeyDown: (CGEventSourceStateID, CGKeyCode) -> Bool = { CGEventSource.keyState($0, key: $1) }
        var post: (CGEvent, CGEventTapLocation) -> Void = { $0.post(tap: $1) }
    }

    /// A slow app must not hold up the text.
    private static let answerTimeout: Float = 0.05
    /// More than a large window full of small letters.
    private static let longestScreen = 40_000
    private static let modifierKeys = kVK_RightCommand...kVK_Function

    /// Until this app quits.
    private static let appsThatShowTexts = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    private let calls: Calls
    private let hotkey: HotkeyWatch
    private let source = CGEventSource(stateID: .privateState)

    init(hotkey: HotkeyWatch, calls: Calls = Calls()) {
        self.hotkey = hotkey
        self.calls = calls
        // By default the real keyboard is ignored for a moment after a synthetic event.
        source?.localEventsSuppressionInterval = 0
    }

    var typerSystem: LiveTyper.System {
        LiveTyper.System(
            // Password fields and Secure Keyboard Entry hide the real keyboard from us.
            mayType: { [calls] in calls.hasAccess() && !calls.isSecureInput() },
            frontApp: { [calls] in calls.frontApp() },
            focus: { [self] in focus() }, target: { [self] in facts(of: $0)?.target },
            input: { [self] in input(earlier: $0) }, caret: { [self] in caret(in: $0, length: $1) },
            screen: { [self] in screen(of: $0) },
            hasShownText: { app in Self.appsThatShowTexts.withLock { $0.contains(app) } },
            didShowText: { app in Self.appsThatShowTexts.withLock { _ = $0.insert(app) } },
            post: { [self] in post($0) },
            bundleIdentifier: { [calls] in calls.bundleIdentifier($0) }
        )
    }

    // MARK: - Focus

    private func focus() -> Focus? {
        guard let app = calls.frontApp(), app != getpid() else { return nil }
        // A launcher's panel gets the keys although another app is in front.
        if case .value(let value) = calls.systemFocus(), let element = Self.element(value), pid(of: element) != app {
            return Focus(app: app, element: element)
        }
        // Asked first-hand: the system's own answer above is missing for many apps.
        switch calls.read(AXUIElementCreateApplication(app), kAXFocusedUIElementAttribute, nil) {
        case .value(let value): return Self.element(value).map { Focus(app: app, element: $0) }
        case .none: return Focus(app: app)
        case .noAnswer: return nil
        }
    }

    /// nil if the app does not answer.
    private func facts(of focus: Focus) -> TargetFacts? {
        let identifier = calls.bundleIdentifier(focus.app)
        guard let element = focus.element else { return TargetFacts(bundleIdentifier: identifier, element: nil) }
        guard case .value(let role) = calls.read(element, kAXRoleAttribute, nil), let role = role as? String else { return nil }
        var facts = TargetFacts.Element(role: role)
        // An unanswered question is not a "no": a web page could pass for a terminal.
        switch calls.read(element, kAXSubroleAttribute, nil) {
        case .value(let subrole): facts.isSecure = subrole as? String == kAXSecureTextFieldSubrole
        case .none: break
        case .noAnswer: return nil
        }
        switch calls.read(element, "AXDOMClassList", nil) {
        case .value: facts.isWebContent = true
        case .none: break
        case .noAnswer: return nil
        }
        if case .noAnswer = calls.read(element, kAXSelectedTextRangeAttribute, nil) { return nil }
        facts.belongsToFrontApp = pid(of: element) == focus.app
        facts.isValueSettable = calls.isSettable(element, kAXValueAttribute)
        facts.isSelectionSettable = calls.isSettable(element, kAXSelectedTextRangeAttribute)
        let selection = selection(of: element)
        facts.selectedLength = selection?.length
        // Before the first character there is nothing to read yet; the first check will tell.
        facts.isTextReadable = selection.map { $0.location == 0 || text(before: $0.location, length: 1, in: element) != nil } ?? false
        return TargetFacts(bundleIdentifier: identifier, element: facts)
    }

    private func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : 0
    }

    private static func element(_ value: CFTypeRef) -> AXUIElement? {
        CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! AXUIElement) : nil
    }

    // MARK: - Caret

    private func caret(in focus: Focus, length: Int) -> CaretReading? {
        guard let element = focus.element, let selection = selection(of: element),
              let text = length == 0 ? "" : text(before: selection.location, length: length, in: element)
        else { return nil }
        return CaretReading(position: selection.location, selectedLength: selection.length, textBefore: text)
    }

    /// The end of what a terminal shows; some add everything that has scrolled away.
    private func screen(of focus: Focus) -> LiveTyper.Screen {
        guard let element = focus.element else { return .untold }
        switch calls.read(element, kAXNumberOfCharactersAttribute, nil) {
        case .none: return .untold
        case .noAnswer: return .noAnswer
        case .value(let count):
            // Something was typed, so an empty screen says nothing.
            guard let count = count as? Int, count > 0 else { return .untold }
            // The screen may have changed since; then this fails, and the next look will tell.
            return text(before: count, length: Self.longestScreen, in: element).map(LiveTyper.Screen.text) ?? .noAnswer
        }
    }

    private func selection(of element: AXUIElement) -> CFRange? {
        guard case .value(let value) = calls.read(element, kAXSelectedTextRangeAttribute, nil),
              CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) && range.location >= 0 ? range : nil
    }

    private func text(before position: Int, length: Int, in element: AXUIElement) -> String? {
        var range = CFRange(location: max(0, position - length), length: min(length, position))
        if range.length == 0 { return "" }
        guard let parameter = AXValueCreate(.cfRange, &range),
              case .value(let value) = calls.read(element, kAXStringForRangeParameterizedAttribute, parameter)
        else { return nil }
        return value as? String
    }

    private static func ask(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef?) -> Answer {
        AXUIElementSetMessagingTimeout(element, answerTimeout)
        var value: CFTypeRef?
        let error = if let parameter {
            AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &value)
        } else {
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        }
        switch error {
        case .success: return value.map(Answer.value) ?? .none
        case .noValue, .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented: return .none
        default: return .noAnswer
        }
    }

    // MARK: - Keyboard and mouse

    /// Only the hardware state: synthetic keys, ours included, do not change it.
    private func input(earlier: InputSnapshot?) -> InputSnapshot {
        let hardware = CGEventSourceStateID.hidSystemState
        let keyDowns = calls.count(hardware, .keyDown)
        // Looking at every key takes 0.1 ms; there is no need to if none was pressed.
        let wasPressed = earlier.map { $0.keyDowns != keyDowns } ?? false
        let isOtherKeyDown = wasPressed && (CGKeyCode(0)...127).contains {
            $0 != CGKeyCode(hotkey.code) && !Self.modifierKeys.contains(Int($0)) && calls.isKeyDown(hardware, $0)
                && !hotkey.isSwallowed(UInt32($0))
        }
        let clicks = calls.count(hardware, .leftMouseDown) &+ calls.count(hardware, .rightMouseDown)
            &+ calls.count(hardware, .otherMouseDown)
        let scrolls = calls.count(hardware, .scrollWheel)
        if let presses = hotkey.otherPresses?() {
            return InputSnapshot(
                keyDowns: keyDowns, keyUps: 0, clicks: clicks, hotkeyPresses: 0, isHotkeyDown: false,
                isOtherKeyDown: isOtherKeyDown, otherKeyPresses: presses.all,
                hiddenKeyPresses: presses.hidden, scrolls: scrolls
            )
        }
        return InputSnapshot(
            keyDowns: keyDowns, keyUps: calls.count(hardware, .keyUp), clicks: clicks,
            hotkeyPresses: hotkey.presses(),
            isHotkeyDown: calls.isKeyDown(hardware, CGKeyCode(hotkey.code)), isOtherKeyDown: isOtherKeyDown,
            scrolls: scrolls
        )
    }

    /// Into the session, as the paste command: before it, these would look like hardware.
    private func post(_ key: TypedKey) -> Bool {
        guard let source else { return false }
        let events = key.events(from: source)
        guard events.count == 2 else { return false }
        events.forEach { calls.post($0, .cgSessionEventTap) }
        return true
    }
}

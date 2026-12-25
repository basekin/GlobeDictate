import AppKit
import Carbon
import GlobeDictateCore

/// Pastes text into the focused app and gives the user's clipboard back. Main thread only.
///
/// One text at a time: the next one waits until the clipboard is restored, so our own text is
/// never mistaken for the user's.
final class TextInserter {
    /// What the inserter needs from the system; replaced in tests.
    struct System {
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var isOwnAppActive: () -> Bool = { MainActor.assumeIsolated { NSApplication.shared.isActive } }
        var areHotkeyKeysUp: () -> Bool = TextInserter.areHotkeyKeysUp
        var paste: () -> Bool = TextInserter.postCommandV
        var snapshot: (NSPasteboard) -> PasteboardSnapshot? = { PasteboardSnapshot(of: $0) }
        var write: (NSPasteboardItem, NSPasteboard) -> Bool = { $1.writeObjects([$0]) }
    }

    /// The text was left on the clipboard because Accessibility access is missing.
    var onMissingPermission: () -> Void = {}

    /// The text could not be pasted; the message is for the user.
    var onProblem: (String) -> Void = { _ in }

    static let transientTypes = [
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
    ]
    private static let restoreDelay = 0.3
    private static let maxKeyWait = 1.0
    private static let keyPollInterval = 0.01

    private let pasteboard: NSPasteboard
    private let system: System
    private enum Job {
        case paste(String)
        case leave(String, problem: String)
    }

    private var waiting: [Job] = []
    private var isBusy = false
    /// The user's clipboard while ours is in its place.
    private var borrowed: (snapshot: PasteboardSnapshot, changeCount: Int)?
    private var leftBehind: (text: String, changeCount: Int)?

    init(pasteboard: NSPasteboard = .general, system: System = System()) {
        self.pasteboard = pasteboard
        self.system = system
    }

    func insert(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        waiting.append(.paste(trimmed))
        insertNext()
    }

    /// Leaves the text on the clipboard for the user to paste, and reports `problem`.
    func leaveOnClipboard(_ text: String, problem: String) {
        waiting.append(.leave(text, problem: problem))
        insertNext()
    }

    /// The same at once, for quitting: gives the clipboard back if it is borrowed, then replaces it.
    func leaveNow(_ text: String) {
        restoreNow()
        _ = leaveOnClipboard(text)
    }

    /// Nothing is waiting to be pasted or restored.
    var isIdle: Bool { !isBusy && waiting.isEmpty }

    /// Gives the clipboard back now if it is still borrowed. For quitting.
    func restoreNow() {
        guard let borrowed else { return }
        self.borrowed = nil
        if PasteboardPolicy.shouldRestore(
            changeCountAfterOurWrite: borrowed.changeCount, currentChangeCount: pasteboard.changeCount
        ) {
            borrowed.snapshot.restore(to: pasteboard)
        }
    }

    private func insertNext() {
        guard !isBusy, !waiting.isEmpty else { return }
        isBusy = true
        let text: String
        switch waiting.removeFirst() {
        case .paste(let next): text = next
        case .leave(let next, let problem):
            keepForLater(next, problem: problem)
            return
        }
        guard system.isTrusted() else {
            Log.insert.notice("no Accessibility access, text left on the clipboard")
            let isLeft = leaveOnClipboard(text)
            finish()
            onMissingPermission()
            if !isLeft { reportLost() }
            return
        }
        whenKeysAreUp(deadline: .now() + Self.maxKeyWait) { [self] in
            // Our only window has no text field, so ⌘V would go nowhere.
            if system.isOwnAppActive() {
                Log.insert.notice("our own window has the focus")
                keepForLater(text, problem: Text.clipboardPaste())
            } else {
                paste(text)
            }
        }
    }

    /// Releasing M first leaves ⌃⌥ down, which would turn ⌘V into another shortcut.
    private func whenKeysAreUp(deadline: DispatchTime, _ action: @escaping () -> Void) {
        if system.areHotkeyKeysUp() || .now() >= deadline {
            action()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyPollInterval) { [self] in
                whenKeysAreUp(deadline: deadline, action)
            }
        }
    }

    private func keepForLater(_ text: String, problem: String) {
        Log.insert.notice("text left on the clipboard")
        if leaveOnClipboard(text) { onProblem(problem) } else { reportLost() }
        finish()
    }

    private func paste(_ text: String) {
        let snapshot = system.snapshot(pasteboard)
        if snapshot == nil { Log.insert.error("clipboard could not be read, it will not be restored") }
        let item = NSPasteboardItem()
        // The space keeps the next dictation from sticking to this one.
        item.setString(text + " ", forType: .string)
        for type in Self.transientTypes { item.setData(Data(), forType: type) }
        // Not offered to the user's other devices.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let isWritten = system.write(item, pasteboard)
        borrowed = snapshot.map { ($0, pasteboard.changeCount) }
        if !isWritten {
            reportLost()
        } else if !system.paste() {
            Log.insert.error("paste failed, text left on the clipboard")
            borrowed = nil
            onProblem(Text.clipboardPasteFailed())
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay) { [self] in
            restoreNow()
            finish()
        }
    }

    private func finish() {
        isBusy = false
        insertNext()
    }

    private func reportLost() {
        Log.insert.error("text could not be written to the clipboard")
        onProblem(Text.clipboardLost())
    }

    /// Texts that pile up before the user pastes them are joined, so that none is lost.
    private func leaveOnClipboard(_ text: String) -> Bool {
        var text = text
        if let leftBehind, leftBehind.changeCount == pasteboard.changeCount {
            text = leftBehind.text + " " + text
        }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.setString(text, forType: .string) else { return false }
        leftBehind = (text, pasteboard.changeCount)
        return true
    }

    // MARK: - System

    private static func areHotkeyKeysUp() -> Bool {
        PhysicalKeys.flags.isDisjoint(with: [.maskControl, .maskAlternate, .maskShift])
            && !PhysicalKeys.isDown(KeyLayout.keyCode(for: "m") ?? UInt32(kVK_ANSI_M))
    }

    private static func postCommandV() -> Bool {
        let key = CGKeyCode(KeyLayout.keyCode(for: "v") ?? UInt32(kVK_ANSI_V))
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        // By default the real keyboard is ignored for a moment after a synthetic event.
        source.localEventsSuppressionInterval = 0
        for event in [down, up] {
            event.flags = .maskCommand
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }
}

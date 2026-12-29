import AppKit
import Carbon
import GlobeDictateCore

/// Pastes text into the focused app and gives the user's clipboard back. A text that cannot be inserted
/// waits inside the app or is left on the clipboard, as the user has chosen. Main thread only.
///
/// One text at a time: the next one waits until the clipboard is restored, so our own text is
/// never mistaken for the user's.
final class TextInserter {
    /// What the inserter needs from the system; replaced in tests.
    struct System {
        var isTrusted: () -> Bool = { AXIsProcessTrusted() }
        var isOwnAppActive: () -> Bool = { MainActor.assumeIsolated { NSApplication.shared.isActive } }
        /// The screen is locked or shows another user.
        var isUserAway: () -> Bool = { false }
        var areHotkeyKeysUp: () -> Bool = { true }
        var paste: () -> Bool = TextInserter.postCommandV
        var snapshot: (NSPasteboard) -> PasteboardSnapshot? = { PasteboardSnapshot(of: $0) }
        var write: (NSPasteboardItem, NSPasteboard) -> Bool = { $1.writeObjects([$0]) }
        var unfinished: () -> UnfinishedText = { .selected }
        /// Of the dictation that is typed live.
        var dictation: () -> LiveTyping.Phase = { .none }
        /// The shortcut that types the waiting text, as the user reads it. nil if only the menu does.
        var waitingShortcut: () -> String? = { "fn+V" }
        /// To type the waiting text; without it, it is pasted.
        var typing: (() -> LiveTyper.System)?
        var isPasswordField: ((Focus) -> Bool)?
    }

    /// Why a text is kept instead of inserted.
    enum Reason {
        case notInserted, interrupted, pasteFailed, noAccess
        /// Only of a text that was waiting already.
        case restIsLeft, password
    }

    /// Accessibility access is missing. What became of the text is told as for every other problem.
    var onMissingPermission: () -> Void = {}

    /// The text could not be inserted and is on the clipboard; the message is for the user.
    var onProblem: (String) -> Void = { _ in }

    /// The same, but the text waits for its shortcut. Also when it still waits after that was pressed.
    /// The message holds until `waitingText.onChange` tells that nothing waits any more.
    var onWaiting: (String) -> Void = { _ in }

    let waitingText: WaitingText

    static let transientTypes = [
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
    ]
    private static let restoreDelay = 0.3
    private static let maxKeyWait = 1.0
    private static let keyPollInterval = 0.01
    /// How long the waiting text waits for the end of a dictation, which may still be transcribed.
    private static let maxDictationWait = 30.0
    private static let dictationPollInterval = 0.05

    private let pasteboard: NSPasteboard
    private let system: System
    fileprivate enum Job {
        case paste(String)
        case keep(String, Reason)
        case typeWaiting

        var text: String? {
            switch self {
            case .paste(let text), .keep(let text, _): text
            case .typeWaiting: nil
            }
        }
    }

    private var waiting: [Job] = []
    private var isBusy = false
    /// Taken from `waiting`, and neither inserted nor kept yet.
    private var underWay: Job?
    private var typer: WaitingTextTyper?
    /// The user's clipboard while ours is in its place.
    private var borrowed: (snapshot: PasteboardSnapshot, changeCount: Int)?
    private var leftBehind: (text: String, changeCount: Int)?

    init(pasteboard: NSPasteboard = .general, waitingText: WaitingText = WaitingText(), system: System = System()) {
        self.pasteboard = pasteboard
        self.waitingText = waitingText
        self.system = system
    }

    func insert(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        waiting.append(.paste(trimmed))
        insertNext()
    }

    /// Does not insert the text, but keeps it for the user and tells why.
    func keep(_ text: String, because reason: Reason) {
        waiting.append(.keep(text, reason))
        insertNext()
    }

    /// Types the waiting text at the caret of the focused app. What cannot be typed goes on waiting.
    func typeWaitingText() {
        guard !waitingText.isEmpty, underWay?.isTypeWaiting != true, !waiting.contains(where: \.isTypeWaiting) else { return }
        waiting.append(.typeWaiting)
        insertNext()
    }

    /// Only because the user asks for it: the waiting text replaces the clipboard.
    @discardableResult
    func copyWaitingText() -> Bool {
        guard !waitingText.isEmpty else { return true }
        restoreNow()
        guard leaveOnClipboard(waitingText.text) else {
            reportLost(isKept: true)
            return false
        }
        waitingText.forget()
        return true
    }

    /// Because the user asks for it.
    func discardWaitingText() {
        haltTyping()
        waitingText.forget()
    }

    /// After the start: a text that was still waiting when the app quit.
    func takeOverWaitingText() {
        if waitingText.takeOver() { tellWaiting(.notInserted) }
    }

    /// Not one more key; what is not typed yet goes on waiting.
    func haltTyping() { typer?.halt() }

    /// For quitting, at once: gives the clipboard back if it is borrowed, and keeps `text` and everything
    /// that is not inserted yet, on the clipboard or for the next run of the app.
    func quit(leaving text: String) {
        restoreNow()
        if let typer { waitingText.didType(typer.end()) }
        typer = nil
        if unfinished == .waits {
            for text in ([underWay] + waiting).compactMap({ $0?.text }) + [text] { waitingText.add(text) }
            waiting = []
            underWay = nil
        } else if !text.isEmpty {
            _ = leaveOnClipboard(text)
        }
        waitingText.handOver()
    }

    /// What happens to a text that is not inserted.
    var unfinished: UnfinishedText { system.unfinished() }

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
        let job = waiting.removeFirst()
        underWay = job
        if case .keep(let text, let reason) = job { return keepForLater(text, reason) }
        guard system.isTrusted() else {
            Log.insert.notice("no Accessibility access, text not inserted")
            // First, as the message about the text is the one to stay.
            onMissingPermission()
            stayUninserted(job, .noAccess)
            return
        }
        if case .typeWaiting = job {
            whenDictationHasEnded(deadline: .now() + Self.maxDictationWait) { [self] in insertWhenKeysAreUp(job) }
        } else {
            insertWhenKeysAreUp(job)
        }
    }

    private func insertWhenKeysAreUp(_ job: Job) {
        whenKeysAreUp(deadline: .now() + Self.maxKeyWait) { [self] in
            // Our windows have no text field, so ⌘V would go nowhere.
            if system.isOwnAppActive() || system.isUserAway() {
                Log.insert.notice("our own window has the focus, or the user is away")
                stayUninserted(job, .notInserted)
            } else if case .paste(let text) = job {
                paste(text)
            } else {
                typeAtCaret()
            }
        }
    }

    // MARK: - The waiting text

    /// The corrections at the end of a dictation go backwards from the caret, so nothing may be typed
    /// behind it before they are done. While the user speaks, that would take too long to wait for.
    private func whenDictationHasEnded(deadline: DispatchTime, _ action: @escaping () -> Void) {
        if system.dictation() != .ending || .now() >= deadline {
            action()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.dictationPollInterval) { [self] in
                whenDictationHasEnded(deadline: deadline, action)
            }
        }
    }

    private func typeAtCaret() {
        let text = waitingText.text
        // It may be gone since the shortcut was pressed, or the user may be speaking.
        guard !text.isEmpty, system.dictation() == .none else { return stayUninserted(.typeWaiting, .notInserted) }
        waitingText.keepLonger()
        guard let typing = system.typing else { return paste(text, isWaiting: true) }
        let typer = system.isPasswordField.map { WaitingTextTyper(text, system: typing(), isPasswordField: $0) }
            ?? WaitingTextTyper(text, system: typing())
        self.typer = typer
        typer.start { [weak self] outcome in
            // Not after quitting.
            guard let self, self.typer === typer else { return }
            self.typer = nil
            switch outcome {
            case .typed:
                Log.insert.notice("waiting text typed")
                waitingText.didType(text.count)
                finish()
            case .stopped(let count):
                waitingText.didType(count)
                stayUninserted(.typeWaiting, count > 0 ? .restIsLeft : .notInserted)
            case .doubtful: stayUninserted(.typeWaiting, .interrupted)
            case .password: stayUninserted(.typeWaiting, .password)
            case .notHere:
                // Time has passed since the last look.
                if system.isOwnAppActive() || system.isUserAway() {
                    stayUninserted(.typeWaiting, .notInserted)
                } else {
                    paste(text, isWaiting: true)
                }
            }
        }
    }

    private func tellWaiting(_ reason: Reason) {
        guard !waitingText.isEmpty else { return }
        onWaiting(reason.whileWaiting(for: system.waitingShortcut()))
    }

    private func stayUninserted(_ job: Job, _ reason: Reason) {
        if let text = job.text { return keepForLater(text, reason) }
        tellWaiting(reason)
        finish()
    }

    // MARK: - One text after another

    /// Releasing the key first leaves its modifiers down, which would turn ⌘V into another shortcut.
    private func whenKeysAreUp(deadline: DispatchTime, _ action: @escaping () -> Void) {
        if system.areHotkeyKeysUp() || .now() >= deadline {
            action()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyPollInterval) { [self] in
                whenKeysAreUp(deadline: deadline, action)
            }
        }
    }

    private func keepForLater(_ text: String, _ reason: Reason) {
        store(text, reason)
        finish()
    }

    private func store(_ text: String, _ reason: Reason) {
        underWay = nil
        if unfinished == .waits {
            Log.insert.notice("text waits in the app")
            waitingText.add(text)
            tellWaiting(reason)
        } else {
            Log.insert.notice("text left on the clipboard")
            if leaveOnClipboard(text) { onProblem(reason.onClipboard) } else { reportLost() }
        }
    }

    /// `isWaiting`: it is the waiting text, which goes on waiting if this fails.
    private func paste(_ text: String, isWaiting: Bool = false) {
        let mayReplaceClipboard = !isWaiting && unfinished == .clipboard
        let snapshot = system.snapshot(pasteboard)
        if snapshot == nil {
            Log.insert.error("clipboard could not be read, so it could not be restored")
            guard mayReplaceClipboard else {
                return stayUninserted(isWaiting ? .typeWaiting : .paste(text), .pasteFailed)
            }
        }
        let item = NSPasteboardItem()
        // The space keeps the next dictation from sticking to this one.
        item.setString(text + " ", forType: .string)
        for type in Self.transientTypes { item.setData(Data(), forType: type) }
        // Not offered to the user's other devices.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let isWritten = system.write(item, pasteboard)
        borrowed = snapshot.map { ($0, pasteboard.changeCount) }
        if isWritten, system.paste() {
            if isWaiting { waitingText.didType(text.count) }
        } else if isWaiting {
            tellWaiting(.pasteFailed)
        } else if !mayReplaceClipboard {
            store(text, .pasteFailed)
        } else if !isWritten {
            reportLost()
        } else {
            Log.insert.error("paste failed, text left on the clipboard")
            borrowed = nil
            onProblem(Reason.pasteFailed.onClipboard)
        }
        underWay = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restoreDelay) { [self] in
            restoreNow()
            finish()
        }
    }

    private func finish() {
        isBusy = false
        underWay = nil
        insertNext()
    }

    /// `isKept`: it still waits in the app.
    private func reportLost(isKept: Bool = false) {
        Log.insert.error("text could not be written to the clipboard")
        if isKept { tellWaiting(.notInserted) } else { onProblem(Text.clipboardLost()) }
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

private extension TextInserter.Job {
    var isTypeWaiting: Bool { if case .typeWaiting = self { true } else { false } }
}

extension TextInserter.Reason {
    /// The rest and the password field are only met by a waiting text, which never gets there.
    var onClipboard: String {
        switch self {
        case .notInserted, .restIsLeft, .password: Text.clipboardPaste()
        case .interrupted: Text.typingInterrupted()
        case .pasteFailed: Text.clipboardPasteFailed()
        case .noAccess: Text.noAccessibility()
        }
    }

    /// `shortcut`: nil if only the menu types the text.
    func whileWaiting(for shortcut: String?) -> String {
        let state = switch self {
        case .notInserted: Text.waitingType()
        case .interrupted: Text.waitingInterrupted()
        case .restIsLeft: Text.waitingRest()
        case .pasteFailed: Text.waitingPasteFailed()
        case .noAccess: Text.waitingNoAccess()
        case .password: Text.waitingPassword()
        }
        return state + " " + (shortcut.map { Text.waitingShortcut($0) } ?? Text.waitingMenu())
    }
}

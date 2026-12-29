import AppKit
import GlobeDictateCore
import Testing
import os
@testable import GlobeDictate

/// A made-up app that takes letters. Used on the typing queue.
private final class FakeApp: Sendable {
    struct State {
        var text = ""
        var target: LiveTarget? = .textField
        var mayType = true
        var clicks: UInt32 = 0
        /// The user clicks once so many keys have arrived.
        var clickAfter: Int?
        var keys = 0
        /// What the app makes of the text after each key.
        var change: (String) -> String = { $0 }
        /// Holds up the next key.
        var gate: DispatchSemaphore?
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let clock = OSAllocatedUnfairLock(initialState: 0.0)

    subscript<T>(_ path: WritableKeyPath<State, T>) -> T {
        get { state.withLockUnchecked { $0[keyPath: path] } }
        set { state.withLockUnchecked { $0[keyPath: path] = newValue } }
    }

    var system: LiveTyper.System {
        .init(
            mayType: { self[\.mayType] }, frontApp: { 100 },
            focus: { Focus(app: 100, element: nil) }, target: { _ in self[\.target] },
            input: { _ in
                InputSnapshot(keyDowns: 0, keyUps: 0, clicks: self[\.clicks], hotkeyPresses: 0, isHotkeyDown: false)
            },
            caret: { _, length in
                let units = Array(self[\.text].utf16)
                return CaretReading(
                    position: units.count, selectedLength: 0,
                    textBefore: String(decoding: units.suffix(length), as: UTF16.self)
                )
            },
            post: { key in
                self[\.gate]?.wait()
                self.state.withLockUnchecked { state in
                    switch key {
                    case .text(let text): state.text = state.change(state.text + text)
                    case .backspace: state.text.removeLast()
                    }
                    state.keys += 1
                    if state.keys == state.clickAfter { state.clicks += 1 }
                }
                return true
            },
            pause: { time in self.clock.withLock { $0 += time } }, now: { self.clock.withLock { $0 } },
            later: { _, action in action() }
        )
    }
}

/// A clock that is set by hand.
private final class Time {
    var now = Date(timeIntervalSince1970: 1_000_000)
    var timers: [(due: Date, action: () -> Void)] = []

    func pass(_ seconds: TimeInterval) {
        now += seconds
        let due = timers.filter { $0.due <= now }
        timers.removeAll { $0.due <= now }
        due.forEach { $0.action() }
    }
}

private func message(_ reason: TextInserter.Reason) -> String { reason.whileWaiting(for: "⌃V") }

/// Uses private pasteboards only, never the user's.
@MainActor
@Suite(.serialized)
final class WaitingTextTests {
    private let pasteboard = NSPasteboard.withUniqueName()
    private let handover = WaitingText.Handover(name: .init("local.test.waiting.\(UUID().uuidString)"))
    private let app = FakeApp()
    private let time = Time()
    private var changes: [Bool] = []
    private var messages: [String] = []
    private var pasted: [String?] = []
    private var isTrusted = true, isOwnAppActive = false, isUserAway = false, areKeysUp = true
    private var canPaste = true, canWrite = true, canRead = true, isPassword = false
    private var dictation = LiveTyping.Phase.none
    private var shortcut: String? = "⌃V"
    private lazy var waiting = makeWaitingText()
    private lazy var inserter = TextInserter(pasteboard: pasteboard, waitingText: waiting, system: .init(
        isTrusted: { self.isTrusted }, isOwnAppActive: { self.isOwnAppActive }, isUserAway: { self.isUserAway },
        areHotkeyKeysUp: { self.areKeysUp },
        paste: {
            self.pasted.append(self.pasteboard.string(forType: .string))
            return self.canPaste
        },
        snapshot: { self.canRead ? PasteboardSnapshot(of: $0) : nil },
        write: { self.canWrite && $1.writeObjects([$0]) },
        unfinished: { .waits }, dictation: { self.dictation }, waitingShortcut: { self.shortcut },
        typing: { self.app.system }, isPasswordField: { _ in self.isPassword }
    ))
    private let long = "bir iki üç dört beş altı yedi sekiz dokuz on on bir on iki"

    init() {
        pasteboard.clearContents()
        pasteboard.setString("eski", forType: .string)
    }

    deinit {
        pasteboard.releaseGlobally()
        NSPasteboard(name: handover.name).releaseGlobally()
    }

    private func makeWaitingText() -> WaitingText {
        WaitingText(handover: handover, now: { self.time.now }, later: { self.time.timers.append((self.time.now + $0, $1)) })
    }

    private var clipboard: String? { pasteboard.string(forType: .string) }

    /// The text waits, and the callbacks are watched from here on.
    private func wait(_ text: String) {
        waiting.add(text)
        waiting.onChange = { self.changes.append($0) }
        inserter.onWaiting = { self.messages.append($0) }
        inserter.onProblem = { self.messages.append("clipboard: " + $0) }
    }

    private func letters(_ text: String) -> String { text.filter { $0 != " " } }

    // MARK: The text itself

    @Test func textsAreJoinedAndForgottenAfterAWhile() {
        waiting.onChange = { self.changes.append($0) }
        waiting.add(" \n")
        #expect(changes.isEmpty)
        waiting.add("bir\niki ")
        time.pass(WaitingText.lifetime - 1)
        waiting.add("üç")
        #expect(waiting.text == "bir iki üç" && changes == [true])
        // The new text has its own time.
        time.pass(2)
        #expect(waiting.text == "bir iki üç")
        time.pass(WaitingText.lifetime)
        #expect(waiting.isEmpty && changes == [true, false])
    }

    @Test func onlyWhatWasTypedGoes() {
        waiting.add("bir iki")
        waiting.add("üç")
        waiting.didType(5)
        #expect(waiting.text == "ki üç")
        waiting.didType(2)
        #expect(waiting.text == "üç")
        waiting.didType(9)
        #expect(waiting.isEmpty)
    }

    @Test func nextRunTakesItOnceAndNotTooLate() {
        waiting.add("bir")
        waiting.handOver()
        #expect(waiting.isEmpty)
        time.pass(60)
        let next = makeWaitingText()
        #expect(next.takeOver() && next.text == "bir")
        #expect(!makeWaitingText().takeOver())
        // The time goes on where it was.
        time.pass(WaitingText.lifetime - 61)
        #expect(!next.isEmpty)
        time.pass(2)
        #expect(next.isEmpty)

        waiting.add("iki")
        waiting.handOver()
        time.pass(WaitingText.lifetime + 1)
        #expect(!makeWaitingText().takeOver())
        #expect(NSPasteboard(name: handover.name).string(forType: .string) == nil)
    }

    // MARK: Instead of the clipboard

    @Test func whatCannotBeInsertedWaitsAndTheClipboardStays() {
        wait("sıfır")
        var permissions = 0
        inserter.onMissingPermission = { permissions += 1 }
        isTrusted = false
        inserter.insert("bir")
        isTrusted = true
        isOwnAppActive = true
        inserter.insert("iki")
        isOwnAppActive = false
        isUserAway = true
        inserter.insert("üç")
        isUserAway = false
        inserter.keep("dört", because: .interrupted)
        #expect(waiting.text == "sıfır bir iki üç dört")
        #expect(permissions == 1 && pasted.isEmpty && clipboard == "eski" && inserter.isIdle)
        #expect(messages == [message(.noAccess), message(.notInserted), message(.notInserted), message(.interrupted)])
    }

    @Test func withoutAShortcutTheMessageNamesTheMenu() {
        wait("bir")
        shortcut = nil
        inserter.keep("iki", because: .interrupted)
        #expect(messages == [Text.waitingInterrupted() + " " + Text.waitingMenu()])
    }

    @Test func failedPasteGivesTheClipboardBack() async {
        wait("sıfır")
        canPaste = false
        inserter.insert("bir")
        #expect(await eventually { self.inserter.isIdle })
        canPaste = true
        canWrite = false
        inserter.insert("iki")
        #expect(await eventually { self.inserter.isIdle })
        #expect(clipboard == "eski")
        // Nor is it replaced if it could not be given back.
        canWrite = true
        canRead = false
        inserter.insert("üç")
        #expect(await eventually { self.inserter.isIdle })
        #expect(clipboard == "eski" && pasted == ["bir "])
        #expect(waiting.text == "sıfır bir iki üç")
        #expect(messages == Array(repeating: message(.pasteFailed), count: 3))
    }

    // MARK: Typing it

    @Test(arguments: [LiveTarget.textField, .terminal])
    func isTypedWithoutTheClipboard(target: LiveTarget) async {
        app[\.target] = target
        app[\.text] = "önce "
        wait(long)
        areKeysUp = false
        inserter.typeWaitingText()
        inserter.typeWaitingText()
        #expect(!inserter.isIdle && app[\.keys] == 0)
        areKeysUp = true
        #expect(await eventually { self.inserter.isIdle })
        #expect(app[\.text] == "önce " + long + " ")
        #expect(changes == [false] && messages.isEmpty && pasted.isEmpty && clipboard == "eski")
        // Nothing is left to type.
        inserter.typeWaitingText()
        #expect(inserter.isIdle)
    }

    /// Its corrections would otherwise delete the letters of the waiting text.
    @Test func waitsForTheEndOfADictation() async throws {
        wait("bir")
        dictation = .ending
        inserter.typeWaitingText()
        try await Task.sleep(for: .milliseconds(200))
        #expect(app[\.keys] == 0 && !inserter.isIdle && messages.isEmpty)
        dictation = .none
        #expect(await eventually { self.inserter.isIdle })
        #expect(app[\.text] == "bir " && waiting.isEmpty)
    }

    @Test func interruptedTypingLeavesTheRest() async {
        wait(long)
        app[\.clickAfter] = 2
        inserter.typeWaitingText()
        #expect(await eventually { self.inserter.isIdle })
        let typed = app[\.text]
        #expect(!typed.isEmpty && typed.count < long.count)
        #expect(letters(typed + waiting.text) == letters(long))
        #expect(messages == [message(.restIsLeft)] && pasted.isEmpty)
        inserter.typeWaitingText()
        #expect(await eventually { self.inserter.isIdle })
        #expect(waiting.isEmpty)
        #expect(letters(app[\.text]) == letters(long))
    }

    @Test func textThatTheAppChangedStaysWhole() async {
        wait(long)
        app[\.change] = { $0.count > 20 ? "?" : $0 }
        inserter.typeWaitingText()
        #expect(await eventually { self.inserter.isIdle })
        #expect(waiting.text == long && messages == [message(.interrupted)] && pasted.isEmpty)
    }

    @Test func textAddedMeanwhileWaitsForTheNextTime() async {
        wait("bir iki")
        let gate = DispatchSemaphore(value: 0)
        app[\.gate] = gate
        inserter.typeWaitingText()
        inserter.keep("üç", because: .interrupted)
        app[\.gate] = nil
        gate.signal()
        #expect(await eventually { self.inserter.isIdle })
        #expect(app[\.text] == "bir iki " && waiting.text == "üç")
    }

    @Test func isPastedWhereLettersCannotBeTyped() async {
        app[\.target] = nil
        wait("bir")
        inserter.typeWaitingText()
        #expect(await eventually { self.inserter.isIdle })
        #expect(pasted == ["bir "] && waiting.isEmpty && clipboard == "eski" && app[\.keys] == 0)
        canPaste = false
        waiting.add("iki")
        inserter.typeWaitingText()
        #expect(await eventually { self.inserter.isIdle })
        #expect(waiting.text == "iki" && clipboard == "eski")
    }

    @Test func isNotTypedWhereItDoesNotBelong() async {
        wait("bir")
        let cases: [(set: (Bool) -> Void, reason: TextInserter.Reason)] = [
            ({ self.isOwnAppActive = $0 }, .notInserted), ({ self.isUserAway = $0 }, .notInserted),
            ({ self.dictation = $0 ? .speaking : .none }, .notInserted), ({ self.isTrusted = !$0 }, .noAccess),
            // Secure input, and a password field that does not use it.
            ({ self.app[\.mayType] = !$0 }, .password),
            ({ self.isPassword = $0; self.app[\.target] = $0 ? nil : .textField }, .password),
        ]
        for one in cases {
            messages = []
            one.set(true)
            inserter.typeWaitingText()
            #expect(await eventually { self.inserter.isIdle })
            #expect(messages == [message(one.reason)])
            one.set(false)
        }
        #expect(waiting.text == "bir" && app[\.keys] == 0 && pasted.isEmpty && clipboard == "eski")
    }

    // MARK: Quitting

    /// In the middle of the typing: the next run gets the rest and what was still to be inserted.
    @Test func quittingLosesAndDoublesNothing() async {
        wait(long)
        let gate = DispatchSemaphore(value: 0)
        app[\.gate] = gate
        inserter.typeWaitingText()
        inserter.insert("sonraki")
        gate.signal()
        #expect(await eventually { self.app[\.keys] == 1 })
        // The second key may be on its way; then quitting waits for it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { gate.signal() }
        inserter.quit(leaving: "son")
        app[\.gate] = nil
        gate.signal()
        await withCheckedContinuation { done in LiveTyper.afterCurrentWork { done.resume() } }
        let next = makeWaitingText()
        #expect(next.takeOver())
        #expect(letters(app[\.text] + next.text) == letters(long + "sonraki" + "son"))
        #expect(clipboard == "eski" && pasted.isEmpty)
    }

    @Test func nextRunTellsThatATextWaits() {
        waiting.add("bir")
        inserter.quit(leaving: "")
        wait("")
        inserter.takeOverWaitingText()
        #expect(waiting.text == "bir" && changes == [true] && messages == [message(.notInserted)])
    }

    @Test func quittingByHandAsksOnlyIfATextWaits() {
        #expect(QuitQuestion.allowsQuitting(inserter) { Issue.record("asked"); return .stay })
        waiting.add("bir")
        #expect(!QuitQuestion.allowsQuitting(inserter) { .stay })
        #expect(waiting.text == "bir" && clipboard == "eski")
        #expect(QuitQuestion.allowsQuitting(inserter) { .copy })
        #expect(waiting.isEmpty && clipboard == "bir")
        waiting.add("iki")
        #expect(QuitQuestion.allowsQuitting(inserter) { .forget })
        #expect(waiting.isEmpty && clipboard == "bir")
    }
}

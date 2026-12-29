import AppKit
import Carbon
import GlobeDictateCore
import Testing
import os
@testable import GlobeDictate

/// A made-up app with one text field or terminal. Used on the typing queue.
private final class FakeApp: @unchecked Sendable {
    struct State {
        var text = ""
        var target: LiveTarget? = .textField
        var app: pid_t = 100
        var element: AXUIElement? = AXUIElementCreateApplication(100)
        var answersFocus = true
        var answersCaret = true
        /// So many questions about the caret stay without an answer.
        var missedAnswers = 0
        var selectedLength = 0
        /// How far the caret is behind while letters flow, as the app has not read the last keys yet.
        var caretLag = 0
        var input = InputSnapshot(keyDowns: 0, keyUps: 0, clicks: 0, hotkeyPresses: 1, isHotkeyDown: true)
        var mayType = true
        var canPost = true
        var keys: [TypedKey] = []
        /// Runs once so many keys have arrived, like something the user or the app does.
        var afterKey: [Int: (inout State) -> Void] = [:]
        /// What the app makes of the text after each key.
        var change: (String) -> String = { $0 }
        /// Passes only while the typer pauses.
        var clock = 0.0
        var keyTimes: [Double] = []
        /// How often the app was asked for its focus or caret.
        var questions = 0
        var answerTime = 0.0
        /// The focus is not reported so many times.
        var missedFocus = 0
        /// What a terminal says about its screen: how it draws the text, nil if it does not tell.
        var screen: (String) -> String? = { _ in nil }
        /// So many questions about the screen get no answer in time.
        var missedScreens = 0
        /// How far the caret is from the end of the text, as after a wheel that acts as arrow keys.
        var caretBack = 0
        /// So many of the next keys go nowhere, as while a program shows a question.
        var lostKeys = 0
        /// The screens of this app have shown a text of ours before.
        var hasShownText = false
        /// Turns of the wheel that still follow, one for each time it is asked.
        var scrollsToCome = 0
        /// Has the focus as soon as the typer pauses.
        var elementAfterScroll: AXUIElement?
        /// Letters come only when `nextLetter` is called.
        var isHeld = false
        var held: [(TimeInterval, () -> Void)] = []
    }

    let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(_ target: LiveTarget = .textField) { self[\.target] = target }

    subscript<T>(_ path: WritableKeyPath<State, T>) -> T {
        get { state.withLockUnchecked { $0[keyPath: path] } }
        set { state.withLockUnchecked { $0[keyPath: path] = newValue } }
    }

    var system: LiveTyper.System {
        .init(
            mayType: { self[\.mayType] },
            frontApp: { self[\.app] },
            focus: {
                self.state.withLockUnchecked { state in
                    state.questions += 1
                    state.clock += state.answerTime
                    state.missedFocus -= 1
                    return state.answersFocus && state.missedFocus < 0 ? Focus(app: state.app, element: state.element) : nil
                }
            },
            target: { _ in self[\.target] },
            input: { _ in
                self.state.withLockUnchecked { state in
                    if state.scrollsToCome > 0 { state.scrollsToCome -= 1; state.input.scrolls += 1 }
                    return state.input
                }
            },
            caret: { _, length in
                self.state.withLockUnchecked { state in
                    state.questions += 1
                    state.missedAnswers -= 1
                    guard state.answersCaret, state.missedAnswers < 0 else { return nil }
                    let units = Array(state.text.utf16)
                    return CaretReading(
                        position: units.count - (length == 0 ? min(units.count, state.caretLag) : 0), selectedLength: state.selectedLength,
                        textBefore: String(decoding: units.suffix(length), as: UTF16.self)
                    )
                }
            },
            screen: { _ in
                self.state.withLockUnchecked { state in
                    state.missedScreens -= 1
                    return state.missedScreens >= 0 ? .noAnswer : state.screen(state.text).map(LiveTyper.Screen.text) ?? .untold
                }
            },
            hasShownText: { _ in self[\.hasShownText] }, didShowText: { _ in self[\.hasShownText] = true },
            post: { key in
                self.state.withLockUnchecked { state in
                    guard state.canPost else { return false }
                    state.keys.append(key)
                    state.keyTimes.append(state.clock)
                    if state.lostKeys > 0 {
                        state.lostKeys -= 1
                    } else {
                        let behind = String(state.text.suffix(state.caretBack))
                        state.text.removeLast(behind.count)
                        switch key {
                        case .backspace: if !state.text.isEmpty { state.text.removeLast() }
                        case .text(let text): state.text = state.change(state.text + text)
                        }
                        state.text += behind
                    }
                    state.afterKey.removeValue(forKey: state.keys.count)?(&state)
                    return true
                }
            },
            pause: { time in
                self.state.withLockUnchecked { state in
                    state.clock += time
                    if let next = state.elementAfterScroll { state.element = next }
                }
            }, now: { self[\.clock] },
            later: { time, action in
                if self[\.isHeld] { return self.state.withLockUnchecked { $0.held.append((time, action)) } }
                self[\.clock] += time
                action()
            }
        )
    }

    /// The screen without the last letters for a while.
    func lateScreen(_ text: String, shown: String) -> String? {
        looks.withLock { $0 += 1; return $0 } < 6 && text == shown ? String(text.dropLast(9)) : text
    }
    private let looks = OSAllocatedUnfairLock(initialState: 0)

    /// False if nothing is left to do.
    func nextLetter() async -> Bool {
        await withCheckedContinuation { done in
            LiveTyper.queue.async {
                let next = self.state.withLockUnchecked { $0.held.isEmpty ? nil : $0.held.removeFirst() }
                self[\.clock] += next?.0 ?? 0
                next?.1()
                done.resume(returning: next != nil)
            }
        }
    }
}

private extension LiveTyper {
    /// Letter by letter, as while speaking.
    func update(to target: String) { update(to: target, within: 0.3) }
}

@MainActor
@Suite struct LiveTyperTests {
    private let app = FakeApp()

    private func finish(_ typer: LiveTyper, _ text: String) async -> LiveTyper.Result {
        await withCheckedContinuation { done in typer.finish(with: text) { done.resume(returning: $0) } }
    }

    /// Lets everything that was asked for be typed.
    private func settle() async {
        await withCheckedContinuation { done in LiveTyper.afterCurrentWork { done.resume() } }
    }

    @Test(arguments: [LiveTarget.textField, .terminal])
    func typesCorrectsAndCompletes(in target: LiveTarget) async {
        let app = FakeApp(target)
        app[\.text] = "önceki "
        let typer = LiveTyper(system: app.system)
        typer.update(to: "kontrol edelim")
        typer.update(to: "kontrol et, sonra")
        #expect(await finish(typer, "Kontrol et, sonra yaz.") == .completed)
        #expect(app[\.text] == "önceki Kontrol et, sonra yaz. ")
    }

    /// Each condition alone: nothing is typed, and the text is pasted at the end.
    @Test func doesNotBeginWithoutASafeTarget() async {
        let changes: [(inout FakeApp.State) -> Void] = [
            { $0.mayType = false }, { $0.target = nil }, { $0.answersFocus = false }, { $0.answersCaret = false },
            { $0.selectedLength = 3 },
        ]
        for change in changes {
            let app = FakeApp()
            app.state.withLockUnchecked { change(&$0) }
            let typer = LiveTyper(system: app.system)
            typer.update(to: "metin")
            #expect(await finish(typer, "metin") == .neverStarted)
            #expect(app[\.keys].isEmpty)
        }
    }

    @Test func beginsLaterIfItMayNotAtFirst() async {
        app[\.mayType] = false
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        app[\.mayType] = true
        typer.update(to: "bir iki")
        #expect(await finish(typer, "bir iki") == .completed)
        #expect(app[\.text] == "bir iki ")
    }

    @Test func withoutAnyGuessNothingIsTyped() async {
        #expect(await finish(LiveTyper(system: app.system), "metin") == .neverStarted)
        #expect(app[\.keys].isEmpty)
    }

    @Test func emptyFinalTextTakesTheGuessBack() async {
        app[\.text] = "x "
        let typer = LiveTyper(system: app.system)
        typer.update(to: "you")
        #expect(await finish(typer, "") == .completed)
        #expect(app[\.text] == "x ")
    }

    /// The user types, clicks or switches apps, or the focus moves by itself, at every moment of a
    /// correction and of the final edit. Not one more key may follow.
    @Test(arguments: [LiveTarget.textField, .terminal], 1...75)
    func interruptionStopsTheKeys(in target: LiveTarget, after key: Int) async {
        let interruptions: [(inout FakeApp.State) -> Void] = [
            { $0.text += "USER"; $0.input.keyDowns += 4; $0.input.keyUps += 4 },
            { $0.input.clicks += 1; $0.text = "elsewhere" },
            { $0.app = 200; $0.text = "elsewhere" },
            { $0.mayType = false },
            { $0.element = AXUIElementCreateApplication(101); $0.text = "elsewhere, long enough" },
            { $0.element = nil; $0.text = "elsewhere, long enough" },
            { $0.answersFocus = false },
        ]
        for change in interruptions {
            let app = FakeApp(target)
            app[\.text] = "önceki "
            var before = 0
            app[\.afterKey] = [key: { change(&$0); before = $0.keys.count }]
            let typer = LiveTyper(system: app.system)
            typer.update(to: "kontrol edelim bunu")
            typer.update(to: "kontrol et, sonra bir daha bak")
            _ = await finish(typer, "Kontrol et.")
            guard app[\.afterKey].isEmpty else { continue }
            #expect(app[\.keys].count == before)
        }
    }

    /// A list where backspace removes rows, or a field with a limited length: nothing is deleted
    /// that was not read there as ours immediately before.
    @Test func textRefusedOrCutByTheAppIsNeverDeleted() async {
        for limit in [7, 9, 12] {
            let app = FakeApp()
            app[\.text] = "önceki "
            app[\.change] = { String($0.prefix(limit)) }
            let typer = LiveTyper(system: app.system)
            typer.update(to: "kontrol edelim")
            typer.update(to: "kontrol et, sonra")
            #expect(await finish(typer, "Başka") == .interrupted)
            #expect(app[\.text] == String("önceki kontrol edelim".prefix(limit)))
            #expect(!app[\.keys].contains(.backspace))
        }
    }

    /// The final text equals the live one, so that only the space at the end is left to type.
    @Test func changedTextIsNoticedAlsoIfOnlyTheLastSpaceIsMissing() async {
        for change in [{ String($0.prefix(4)) }, { $0.replacingOccurrences(of: "iki ", with: "ikinci ") }] as [@Sendable (String) -> String] {
            let app = FakeApp()
            app[\.change] = change
            let typer = LiveTyper(system: app.system)
            typer.update(to: "bir iki uc")
            await settle()
            #expect(await finish(typer, "bir iki uc") == .interrupted)
        }
    }

    /// What is in the field looks like our text, but is not.
    @Test func sameTextInAnotherPositionIsNotOurs() async {
        let old = "ha ha ha ha ha ha ha ha ha"
        app[\.text] = old
        app[\.change] = { String($0.prefix(old.count)) }
        let typer = LiveTyper(system: app.system)
        typer.update(to: " ha ha")
        #expect(await finish(typer, "yok") == .interrupted)
        #expect(app[\.text] == old)
    }

    /// The app changes the text in the middle of a long deletion.
    @Test func longDeletionIsCheckedOnTheWay() async {
        let foreign = "someone else's text of the same or another length"
        let typer = LiveTyper(system: app.system)
        typer.update(to: String(repeating: "söz ", count: 10) + "x")
        await settle()
        let typed = app[\.keys].count
        app[\.afterKey] = [typed + 10: { $0.text = foreign }]
        #expect(await finish(typer, "Başka") == .interrupted)
        #expect(app[\.text].count >= foreign.count - 6)
        #expect(app[\.keys].count <= typed + 16)
    }

    /// 75 backspaces. An app that is slow to answer is waited for at the end, but not for long, and
    /// none is sent without an answer.
    @Test(arguments: [0.0001, 0.001, 0.01, 0.04], [LiveTarget.textField, .terminal])
    func longDeletionWaitsOnlySoLongForASlowApp(answerTime: Double, target: LiveTarget) async {
        let app = FakeApp(target)
        let typer = LiveTyper(system: app.system)
        typer.update(to: "a" + String(repeating: "b", count: 75))
        await settle()
        app[\.answerTime] = answerTime
        let typed = app[\.keys].count, start = app[\.clock]
        let result = await finish(typer, "a")
        let backspaces = app[\.keys].dropFirst(typed).count { $0 == .backspace }
        // A text field can be read again and again, so a pause there does no harm.
        let isCompleted = answerTime <= 0.01 || target == .textField
        #expect(result == (isCompleted ? .completed : .interrupted))
        #expect(backspaces == 75 || !isCompleted)
        #expect(app[\.clock] - start < 8)
    }

    /// A pause without an answer in the middle of a deletion is waited for; a very long one ends it.
    @Test(arguments: [(3, true), (12, true), (400, false)])
    func deletionWaitsForAnAnswerAboutTheFocus(missed: Int, isCompleted: Bool) async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki üç")
        await settle()
        let typed = app[\.keys].count
        app[\.afterKey] = [typed + 2: { $0.missedFocus = missed }]
        #expect(await finish(typer, "bir") == (isCompleted ? .completed : .interrupted))
        #expect(app[\.text] == (isCompleted ? "bir " : "bir iki "))
    }

    @Test func caretThatFallsSilentEndsTheTyping() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki")
        await settle()
        app[\.answersCaret] = false
        typer.update(to: "bir on")
        typer.update(to: "bir iki üç")
        #expect(await finish(typer, "bir on") == .interrupted)
        #expect(app[\.text] == "bir iki")
    }

    @Test func missedAnswersAreAskedForAgain() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki")
        await settle()
        app[\.missedAnswers] = 2
        #expect(await finish(typer, "bir on") == .completed)
        #expect(app[\.text] == "bir on ")
    }

    @Test func selectionMadeByTheAppIsNotDeleted() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "gith")
        await settle()
        app[\.selectedLength] = 6  // the rest of a suggestion
        #expect(await finish(typer, "başka") == .interrupted)
        #expect(!app[\.keys].contains(.backspace))
    }

    @Test func focusThatReturnsByItselfLetsTheRestBeAppended() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        app[\.app] = 7
        typer.update(to: "bir iki")
        await settle()
        #expect(app[\.text] == "bir")
        app[\.app] = 100
        // Not before the end, when it is known what to write.
        typer.update(to: "bir iki üç")
        await settle()
        #expect(app[\.text] == "bir")
        #expect(await finish(typer, "bir iki üç") == .completed)
        #expect(app[\.text] == "bir iki üç ")
    }

    /// Changed while speaking, and changed only by the final edit.
    @Test(arguments: [["(", "()"], ["teh", "the"], ["claude", "Claude"], ["...", "…"]], [true, false])
    func textChangedByTheAppIsNeitherDeletedNorCalledComplete(change: [String], whileSpeaking: Bool) async {
        app[\.change] = { $0.replacingOccurrences(of: change[0], with: change[1]) }
        let typer = LiveTyper(system: app.system)
        typer.update(to: whileSpeaking ? "a \(change[0]) b" : "a")
        #expect(await finish(typer, "a \(change[0]) b c") == .interrupted)
        #expect(!app[\.keys].contains(.backspace))
    }

    /// More text would only add to the mess.
    @Test func nothingIsAppendedToTextTheAppChanged() async {
        app[\.change] = { $0.replacingOccurrences(of: "(", with: "()") }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "a (b")
        typer.update(to: "a (b c")
        #expect(await finish(typer, "a (b c d") == .interrupted)
        #expect(app[\.text] == "a ()")
    }

    @Test func curledQuotesAndHardSpacesAreStillOurText() async {
        app[\.change] = { $0.replacingOccurrences(of: "'", with: "’").replacingOccurrences(of: " ", with: "\u{a0}") }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "Claude'un bir")
        #expect(await finish(typer, "tamam") == .completed)
        #expect(app[\.text] == "tamam\u{a0}")
    }

    /// Enter right after the last key empties the field; the text has been sent.
    @Test func inputAfterTheLastKeyDoesNotMakeItIncomplete() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        app[\.afterKey] = [app[\.keys].count + 1: {
            $0.text = ""
            $0.input.keyDowns += 1
            $0.input.isOtherKeyDown = true
        }]
        #expect(await finish(typer, "bir iki") == .completed)
    }

    @Test func finalTextThatDiffersTooFarBackLeavesTheScreenAlone() async {
        let long = (10..<30).map { "sözcük\($0)" }.joined(separator: " ")
        let app = FakeApp(.terminal)
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir " + long)
        #expect(await finish(typer, nonsense) == .interrupted)
        #expect(app[\.text] == "bir " + long)
        #expect(typer.stopReason == .screenUnproven)
    }

    // MARK: Replacing a misleading text

    private let nonsense = "Now, the test of this report is done, then the journal of the document, the document document, and the document. You can see the changes."
    private let final = "Şimdi bu reponun içindeki testleri çalıştır. Sonra commit at ama push etme, bana önce ne değiştiğini kısaca anlat."

    /// A field that can be read, and terminals that show their screen as it is, wrapped, or in a box.
    @Test(arguments: [(LiveTarget.textField, 0), (.terminal, 0), (.terminal, 37), (.terminal, -30)])
    func misleadingTextIsReplacedInPlace(target: LiveTarget, width: Int) async {
        let app = FakeApp(target)
        app[\.text] = "önceki "
        app[\.screen] = { Self.draw($0, width: width) }
        let typer = LiveTyper(system: app.system)
        typer.update(to: nonsense)
        await settle()
        let letters = app[\.text].count - "önceki ".count
        #expect(await finish(typer, final) == .completed)
        #expect(app[\.text] == "önceki " + final + " ")
        // What it typed itself, and not one more.
        #expect(app[\.keys].count { $0 == .backspace } == letters)
        #expect(typer.stopReason == nil)
    }

    /// Lines of `width` letters; negative: in a box, as some programs draw their input.
    private static func draw(_ text: String, width: Int) -> String {
        guard width != 0 else { return "~ % " + text }
        let letters = Array(text)
        let lines = stride(from: 0, to: letters.count, by: abs(width)).map { String(letters[$0..<min(letters.count, $0 + abs(width))]) }
        return width > 0 ? "~ % " + lines.joined(separator: "\n")
            : "╭───╮\n" + lines.map { "│ > \($0) │" }.joined(separator: "\n").replacingOccurrences(of: "\n│ >", with: "\n│  ") + "\n╰───╯\n? help"
    }

    /// The terminal lost a letter or space of one of the 17 keys. Deleting as many as were typed would take one of the user's own.
    @Test(arguments: 1...17)
    func lostLetterInATerminalIsNeverPaidWithTheUsersText(key: Int) async {
        let app = FakeApp(.terminal)
        app[\.text] = "git commit "
        app[\.screen] = { "~ % " + $0 }
        app[\.afterKey] = [key: { $0.text.removeLast() }]
        let typer = LiveTyper(system: app.system)
        typer.update(to: nonsense)
        await settle()
        #expect(app[\.keys].count == 17)
        #expect(await finish(typer, final) == .interrupted)
        #expect(app[\.text].hasPrefix("git commit "))
        #expect(!app[\.keys].contains(.backspace))
        #expect(typer.stopReason == .screenUnproven)
    }

    /// It updates what it says about its screen only twice a second.
    @Test func screenThatIsALittleBehindIsWaitedFor() async {
        let app = FakeApp(.terminal)
        let typer = LiveTyper(system: app.system)
        typer.update(to: nonsense)
        await settle()
        let shown = app[\.text]
        app[\.screen] = { [app] text in app.lateScreen(text, shown: shown) }
        #expect(await finish(typer, final) == .completed)
        #expect(app[\.text] == final + " ")
    }

    /// Without a look at the screen, only as long as enough of our own text stays before it.
    @Test(arguments: [(20, false), (60, true)])
    func unreadableTerminalIsCorrectedOnlyBehindOurOwnText(kept: Int, isCompleted: Bool) async {
        let app = FakeApp(.terminal)
        app[\.text] = "önceki "
        let first = String("ilk bölüm olduğu gibi kalıyor ve bunun için yeterince uzun bir cümle söylendi".prefix(kept))
            .split(separator: " ").dropLast().joined(separator: " ")
        let typer = LiveTyper(system: app.system)
        typer.update(to: first + " " + nonsense)
        await settle()
        let before = app[\.text]
        #expect(await finish(typer, first + " " + final) == (isCompleted ? .completed : .interrupted))
        #expect(app[\.text] == (isCompleted ? "önceki " + first + " " + final + " " : before))
    }

    /// The user or the app does something at any moment of the replacement: not one more key, and the
    /// user's text stays. The caller then has the whole text for the clipboard.
    @Test(arguments: [LiveTarget.textField, .terminal])
    func replacementStopsAtOnce(in target: LiveTarget) async {
        let interruptions: [(LiveTyper.StopReason, (inout FakeApp.State) -> Void)] = [
            (.key, { $0.input.otherKeyPresses += 1; $0.text += "x" }), (.click, { $0.input.clicks += 1 }),
            (.otherApp, { $0.app = 200; $0.text = "başka" }), (.otherFocus, { $0.element = AXUIElementCreateApplication(101); $0.text = "başka" }),
            (.notAllowed, { $0.mayType = false }), (.keyFailed, { $0.canPost = false }),
        ]
        for (reason, change) in interruptions {
            for moment in [1, 7, 8, 9, 60, 100, 130, 134, 137, 139] {
                let app = FakeApp(target)
                app[\.text] = "önceki "
                app[\.screen] = { "% " + $0 }
                let typer = LiveTyper(system: app.system)
                typer.update(to: nonsense)
                await settle()
                var keys = 0, text = ""
                app[\.afterKey] = [app[\.keys].count + moment: { change(&$0); keys = $0.keys.count; text = $0.text }]
                let result = await finish(typer, final)
                guard app[\.afterKey].isEmpty else { Issue.record("moment \(moment) never came"); continue }
                #expect(result == .interrupted, "\(reason) at \(moment)")
                #expect(typer.stopReason == reason)
                #expect(app[\.keys].count == keys && app[\.text] == text)
                #expect(text.hasPrefix("önceki ") || text == "başka")
            }
        }
    }

    /// The app makes something else of the text in the middle of it.
    @Test func replacementStopsWhenTheTextIsNoLongerOurs() async {
        let typer = LiveTyper(system: app.system)
        app[\.text] = "önceki "
        typer.update(to: nonsense)
        await settle()
        app[\.afterKey] = [app[\.keys].count + 40: { $0.text = "someone else's long text that is none of our business at all" }]
        #expect(await finish(typer, final) == .interrupted)
        #expect(app[\.text].count >= 60 - LiveTypingPlan.maxDeletions / 10)
        #expect(typer.stopReason == .textChanged)
    }

    @Test(arguments: ["👨‍👩‍👧", "👍🏽", "🇹🇷", "x\u{323}\u{307}"])
    func composedLettersAreReplacedOnlyWhereTheyCanBeRead(letter: String) async {
        for target in [LiveTarget.textField, .terminal] {
            let app = FakeApp(target)
            app[\.text] = "önceki "
            app[\.screen] = { "% " + $0 }
            let typer = LiveTyper(system: app.system)
            typer.update(to: nonsense + " " + letter + " son")
            await settle()
            let before = app[\.text]
            let result = await finish(typer, final + " " + letter)
            #expect(result == (target == .textField ? .completed : .interrupted))
            #expect(app[\.text] == (target == .textField ? "önceki " + final + " " + letter + " " : before))
        }
    }

    // MARK: What a readable screen says

    private let own = "USER TEXT "
    private let start = "Bu dikte uzun bir cümleyle başlıyor ve o cümle hiç değişmeden olduğu gibi kalıyor. "

    /// A program swallowed a stretch of the letters while the user spoke, for a question it asked. The
    /// letters that were sent are no proof that they arrived.
    @Test(arguments: [10, 60, 95], [true, false])
    func lostStretchIsNeverPaidWithOtherText(lost: Int, isShortCorrection: Bool) async {
        let app = FakeApp(.terminal)
        app[\.text] = own
        app[\.screen] = { "% " + $0 }
        let typed = start + (isShortCorrection ? "son" : nonsense)
        let typer = LiveTyper(system: app.system)
        typer.update(to: String(typed.prefix(40)))
        typer.update(to: typed)
        await settle()
        let whole = app[\.text]
        // Gone from the beginning of ours, or from its end.
        app[\.text] = own + String(typed.dropFirst(min(lost, typed.count - 5)))
        let before = app[\.text]
        #expect(whole.count > before.count)
        #expect(await finish(typer, start + (isShortCorrection ? "sonra" : final)) == .interrupted)
        #expect(app[\.text].hasPrefix(before))
        #expect(!app[\.keys].contains(.backspace))
    }

    /// Short dictations as well: "bir" of which only "bi" arrived.
    @Test func lostLetterOfAShortTextIsNoticed() async {
        for (screenText, isCompleted) in [("USER bir", true), ("USER bi", false)] {
            let app = FakeApp(.terminal)
            app[\.text] = "USER "
            app[\.screen] = { "bir şey\n% " + $0 + "  \n? help" }
            let typer = LiveTyper(system: app.system)
            typer.update(to: "bir")
            await settle()
            app[\.text] = screenText
            #expect(await finish(typer, "On.") == (isCompleted ? .completed : .interrupted))
            #expect(app[\.text] == (isCompleted ? "USER On. " : "USER bi"))
        }
    }

    /// The wheel moves the caret in some programs. If it was counted, a dot shows where the caret is
    /// and is taken back; if not, the screen tells before much is gone.
    @Test(arguments: [true, false])
    func movedCaretDoesNotCostTheUsersText(isCounted: Bool) async {
        let app = FakeApp(.terminal)
        app[\.text] = own
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: nonsense + " " + nonsense)
        await settle()
        var left = ""
        app[\.afterKey] = [app[\.keys].count + 20: {
            $0.caretBack = 30
            left = $0.text
            if isCounted { $0.input.scrolls += 3 }
        }]
        #expect(await finish(typer, final + " " + final + " " + final) == .interrupted)
        #expect(app[\.text].hasPrefix(own + "Now"))
        if isCounted { #expect(app[\.text] == left) }
        #expect(app[\.keys].count { $0 == .backspace } <= (isCounted ? 21 : LiveTypingPlan.maxDeletions))
        #expect(typer.stopReason == (isCounted ? .scroll : .screenDiffers))
    }

    /// A page in another window, or the terminal's own history: field and caret are as they were.
    @Test(arguments: [LiveTarget.terminal, .textField], [true, false])
    func wheelThatMovesNothingDoesNotCostTheCorrection(target: LiveTarget, isLong: Bool) async {
        for moment in [0, 1, 20] {
            let app = FakeApp(target)
            app[\.text] = own
            app[\.screen] = { "% " + $0 }
            let typer = LiveTyper(system: app.system)
            typer.update(to: isLong ? nonsense : "önce testleri çalıştır hemn")
            await settle()
            if moment == 0 { app[\.input].scrolls += 4 } else { app[\.afterKey] = [app[\.keys].count + moment: { $0.input.scrolls += 4 }] }
            let text = isLong ? final : "Önce testleri çalıştır, hemen şimdi."
            #expect(await finish(typer, text) == .completed)
            #expect(app[\.text] == own + text + " ", "\(moment)")
        }
    }

    /// A swipe runs out for a while. No key before it rests, and an end to the waiting.
    @Test(arguments: [(5, true), (10_000, false)])
    func wheelIsWaitedFor(turns: Int, isCompleted: Bool) async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.scrollsToCome] = turns
        app[\.input].scrolls += 1
        let keys = app[\.keys].count, start = app[\.clock]
        #expect(await finish(typer, "Önce testleri") == (isCompleted ? .completed : .interrupted))
        #expect(app[\.text] == (isCompleted ? "Önce testleri " : "önce testleri"))
        if !isCompleted { #expect(app[\.keys].count == keys && app[\.clock] - start < 6) }
    }

    /// The user goes on in the moment the dot is there: it is left, rather than a letter of the user's taken.
    @Test func dotIsNotTakenBackOnceTheUserTyped() async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.input].scrolls += 1
        app[\.afterKey] = [app[\.keys].count + 1: { $0.text += "x"; $0.input.otherKeyPresses += 1 }]
        #expect(await finish(typer, "Önce testleri") == .interrupted)
        #expect(app[\.text] == "önce testleri.x")
        #expect(typer.stopReason == .key)
    }

    /// Reading while speaking is no reason to stop: the letters that follow show where the caret is.
    @Test func wheelBetweenLettersDoesNoHarm() async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.input].scrolls += 5
        typer.update(to: "önce testleri çalıştır")
        #expect(await finish(typer, "Önce testleri çalıştır.") == .completed)
        #expect(app[\.text] == "Önce testleri çalıştır. ")
    }

    /// Some backspaces went nowhere. The final text is not typed behind what is left, and that is not
    /// called complete.
    @Test(arguments: [1, 5, 30, 79])
    func lostBackspacesAreNoticed(lost: Int) async {
        for kept in ["", start] {
            let app = FakeApp(.terminal)
            app[\.text] = own
            app[\.screen] = { "% " + $0 + "\n? for shortcuts" }
            let typer = LiveTyper(system: app.system)
            typer.update(to: kept + nonsense)
            await settle()
            let keys = app[\.keys].count
            app[\.afterKey] = [keys + 30: { $0.lostKeys = lost }]
            #expect(await finish(typer, kept + final) == .interrupted, "\(lost) \(kept.count)")
            #expect(app[\.text].hasPrefix(own + kept))
            #expect(typer.stopReason == .screenDiffers)
            if lost >= 6 || !kept.isEmpty { #expect(!app[\.keys].dropFirst(keys).contains { $0 != .backspace }) }
        }
    }

    /// Letters of the end went nowhere, with or without a correction before them.
    @Test func incompleteEndIsNotCalledComplete() async {
        for guess in ["önce testleri", "once testleri"] {
            let app = FakeApp(.terminal)
            app[\.screen] = { "% " + $0 }
            let typer = LiveTyper(system: app.system)
            typer.update(to: guess)
            await settle()
            app[\.change] = { $0.replacingOccurrences(of: "bana", with: "ba") }
            #expect(await finish(typer, "önce testleri çalıştır, sonra bana anlat") == .interrupted)
            #expect(typer.stopReason == .screenDiffers)
        }
    }

    /// Enter right after the last key: the text has been sent and is no longer on the screen.
    @Test func textSentAtOnceIsComplete() async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.afterKey] = [app[\.keys].count + 1: { $0.text = ""; $0.input.otherKeyPresses += 1 }]
        #expect(await finish(typer, "önce testleri") == .completed)
    }

    /// Long input scrolls inside its box: only its last lines can be seen.
    @Test func endOfAScrolledInputIsEnoughForWhatIsInSight() async {
        for (guess, isCompleted) in [(start + start + "sonunda testlri", true), ("Yanlış dil " + nonsense + "son", false)] {
            let app = FakeApp(.terminal)
            app[\.screen] = { text in
                let letters = Array(text)
                let lines = stride(from: 0, to: letters.count, by: 30).map { String(letters[$0..<min(letters.count, $0 + 30)]) }
                return "● Bash(ls)\n────────\n" + lines.suffix(3).map { "  " + $0 }.joined(separator: "\n") + "\n────────\n? help"
            }
            let typer = LiveTyper(system: app.system)
            typer.update(to: guess)
            await settle()
            let before = app[\.text]
            #expect(await finish(typer, start + start + "sonunda testleri çalıştır") == (isCompleted ? .completed : .interrupted))
            #expect(app[\.text] == (isCompleted ? start + start + "sonunda testleri çalıştır " : before))
        }
    }

    /// The terminal is busy with output just when the dictation ends.
    @Test(arguments: [1, 3, 10])
    func silentScreenIsAskedAgain(missed: Int) async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: nonsense)
        await settle()
        app[\.missedScreens] = missed
        #expect(await finish(typer, final) == .completed)
        #expect(app[\.text] == final + " ")
    }

    /// It told its screen before, so silence is no permission.
    @Test func lastingSilenceIsNoPermission() async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: start)
        typer.update(to: start + nonsense)
        await settle()
        app[\.missedScreens] = .max
        let before = app[\.text]
        #expect(await finish(typer, start + final) == .interrupted)
        #expect(app[\.text] == before)
    }

    /// One that never tells is treated as such, also if it was busy once.
    @Test(arguments: [1, 100_000])
    func terminalThatNeverTellsStaysOne(missed: Int) async {
        let app = FakeApp(.terminal)
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri çalıştır hemn")
        await settle()
        app[\.missedScreens] = missed
        #expect(await finish(typer, "Önce testleri çalıştır hemen.") == .completed)
        #expect(app[\.text] == "Önce testleri çalıştır hemen. ")
    }

    // MARK: The end is only a failure if the screen says so

    /// Drawings that are not understood, although the text is complete.
    @Test func completeTextIsNotReportedForAnUnfamiliarScreen() async {
        let screens: [@Sendable (String) -> String] = [
            { _ in "❯ [Pasted text #1]\n────────────\n  paste again to expand" }, { _ in "Dosya  Düzen  Görünüm" },
            { text in text.split(separator: " ").map { "│ " + $0 + "   │ total 48 │" }.joined(separator: "\n") },
        ]
        for screen in screens {
            let app = FakeApp(.terminal)
            app[\.screen] = screen
            let typer = LiveTyper(system: app.system)
            typer.update(to: "önce testleri çalıştır, sonra")
            let start = app[\.clock]
            #expect(await finish(typer, "önce testleri çalıştır, sonra bana anlat") == .completed)
            #expect(app[\.text] == "önce testleri çalıştır, sonra bana anlat ")
            #expect(app[\.clock] - start < 1)
        }
    }

    /// A question took all of the letters. This app has shown our texts before, so this one is missing.
    @Test(arguments: [true, false])
    func textSwallowedWholeIsReportedWhereTextsAreSeen(isKnown: Bool) async {
        for (guess, final) in [("önce testleri çalıştır", "önce testleri çalıştır, sonra anlat"), ("Evet", "Evet, yap.")] {
            for screen in ["❯", "Do you want to proceed?\n❯ 1. Yes\n  2. No"] {
                let app = FakeApp(.terminal)
                app[\.hasShownText] = isKnown
                app[\.screen] = { _ in screen }
                let typer = LiveTyper(system: app.system)
                typer.update(to: guess)
                #expect(await finish(typer, final) == (isKnown ? .interrupted : .completed), "\(final)")
                #expect(typer.stopReason == (isKnown ? .nothingOnScreen : nil))
            }
        }
    }

    /// Where texts are seen, these are still no sign of a loss.
    @Test func unusualButCompleteTextIsNotReportedWhereTextsAreSeen() async {
        let cases: [(String, @Sendable (String) -> String)] = [
            ("önce testleri çalıştır, sonra anlat", { _ in "❯ [Pasted text #1]\n──────\n  paste again to expand" }),
            ("Evet, yap.", { "% " + $0 + "     14:32:07 main ✓" }),
            ("önce testleri çalıştır, sonra anlat", { text in "| " + text.prefix(16) + " |\n| " + text.dropFirst(16) + " |" }),
        ]
        for (final, screen) in cases {
            let app = FakeApp(.terminal)
            app[\.hasShownText] = true
            app[\.screen] = screen
            let typer = LiveTyper(system: app.system)
            typer.update(to: String(final.prefix(4)))
            #expect(await finish(typer, final) == .completed)
        }
        // The user has scrolled back, and the input is out of sight.
        let app = FakeApp(.terminal)
        app[\.hasShownText] = true
        app[\.screen] = { _ in "eski çıktı\neski çıktı" }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.afterKey] = [app[\.keys].count + 1: { $0.input.scrolls += 3 }]
        #expect(await finish(typer, "önce testleri") == .completed)
    }

    /// Only a text that was really recognised is remembered.
    @Test func appThatShowsTextsIsRemembered() async {
        for (text, screen, isShown) in [
            ("önce testleri çalıştır", "% ", true), ("evet", "% ", false), ("önce testleri çalıştır", nil, false),
        ] as [(String, String?, Bool)] {
            let app = FakeApp(.terminal)
            app[\.screen] = { shown in screen.map { $0 + shown } }
            let typer = LiveTyper(system: app.system)
            typer.update(to: text)
            _ = await finish(typer, text)
            #expect(app[\.hasShownText] == isShown)
        }
    }

    /// The focus moves to another pane by itself while the dot is there, or before. A backspace there
    /// would take a letter of the user's.
    @Test(arguments: [true, false])
    func dotIsNotTakenBackInAnotherPane(isDotThere: Bool) async {
        let app = FakeApp(.terminal)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri")
        await settle()
        app[\.input].scrolls += 1
        let keys = app[\.keys].count, other = AXUIElementCreateApplication(101)
        if isDotThere {
            app[\.afterKey] = [keys + 1: { $0.element = other; $0.text = "başka bölme" }]
        } else {
            // While the wheel is waited for.
            app[\.elementAfterScroll] = other
        }
        #expect(await finish(typer, "Önce testleri") == .interrupted)
        #expect(app[\.keys].count == keys + (isDotThere ? 1 : 0))
        #expect(app[\.text] == (isDotThere ? "başka bölme" : "önce testleri"))
        #expect(typer.stopReason == .otherFocus)
    }

    // MARK: Corrections while speaking

    /// The wheel was turned since the last letter: no backspace until letters have shown where the
    /// caret is. The new words come at once, and the wrong one is corrected after them.
    @Test func wheelWhileSpeakingHoldsUpOnlyTheCorrection() async {
        let app = FakeApp(.terminal)
        app[\.text] = own
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri çalıştır hemn")
        await settle()
        let keys = app[\.keys].count
        app[\.input].scrolls += 2
        // Nothing new: nothing happens, and at the release neither.
        typer.update(to: "önce testleri çalıştır hemen")
        await settle()
        #expect(app[\.keys].count == keys)
        typer.update(to: "önce testleri çalıştır hemen şimdi")
        await settle()
        #expect(app[\.text] == own + "önce testleri çalıştır hemn şimdi")
        #expect(!app[\.keys].contains(.backspace))
        typer.update(to: "önce testleri çalıştır hemen şimdi sonra")
        await settle()
        #expect(app[\.text] == own + "önce testleri çalıştır hemen şimdi sonra")
        #expect(await finish(typer, "önce testleri çalıştır hemen şimdi, sonra anlat") == .completed)
    }

    /// And if it had moved the caret, the letters show that as well.
    @Test func wheelThatMovesTheCaretWhileSpeakingCostsNothingOfTheUsers() async {
        let app = FakeApp(.terminal)
        app[\.text] = own
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri çalıştır hemn")
        typer.update(to: "önce testleri çalıştır hemn sonr")
        await settle()
        app[\.input].scrolls += 2
        app[\.caretBack] = 30
        for text in ["önce testleri çalıştır hemen sonra", "önce testleri çalıştır hemen sonra bana", "önce testleri çalıştır hemen sonra bana kısaca"] {
            typer.update(to: text)
            await settle()
        }
        typer.hurry()
        #expect(await finish(typer, "Önce testleri çalıştır, hemen sonra bana kısaca anlat.") == .interrupted)
        #expect(!app[\.keys].contains(.backspace))
        #expect(app[\.text].hasPrefix("USER TEX"))
    }

    /// A program swallowed letters and is back. No correction eats what stands before them, neither
    /// the next one nor the one at the release; new letters are not held up.
    @Test func correctionWhileSpeakingSparesTheUsersText() async {
        for lost in [12, 30] {
            let app = FakeApp(.terminal)
            app[\.text] = own
            app[\.screen] = { "% " + $0 }
            let typer = LiveTyper(system: app.system)
            typer.update(to: "önce testleri çalıştır")
            typer.update(to: "önce testleri çalıştır, sonra ban")
            await settle()
            app[\.text] = own + String("önce testleri çalıştır, sonra ban".dropFirst(lost))
            let left = app[\.text]
            typer.update(to: "once tekstleri çalıştır, sonra bana")
            typer.hurry()
            await settle()
            #expect(app[\.text] == left)
            typer.update(to: "önce testleri çalıştır, sonra bana kısaca")
            await settle()
            #expect(app[\.text] == left + "a kısaca")
            #expect(await finish(typer, "Önce testleri çalıştır, sonra bana kısaca anlat.") == .interrupted)
            #expect(app[\.text].hasPrefix(left))
        }
    }

    /// For the next report from the user: what held the typing up.
    @Test func journalTellsWhatHeldTheTypingUp() async throws {
        func reasons(_ change: (inout FakeApp.State) -> Void) async throws -> [String] {
            let app = FakeApp(.terminal), typer = LiveTyper(system: app.system), journal = DictationJournal(date: .now, details: [:])
            app[\.screen] = { "% " + $0 }
            typer.journal = journal
            typer.update(to: "önce testleri çalıştır")
            typer.update(to: "önce testleri çalıştır, sonra ban")
            await settle()
            app.state.withLockUnchecked { change(&$0) }
            for _ in 0..<2 { typer.update(to: "önce tekstleri çalıştır, sonra bana") }
            await settle()
            return try journal.lines().compactMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .filter { $0["event"] as? String == "held" }.compactMap { $0["reason"] as? String }
        }
        #expect(try await reasons { $0.text = String($0.text.dropFirst(12)) } == ["letters-lost"])
        #expect(try await reasons { $0.input.scrolls += 1 } == ["wheel"])
        #expect(try await reasons { $0.input.clicks += 1 } == ["stopped"])
        #expect(try await reasons { _ in } == [])
    }

    /// Letters that were typed in place of deleted ones are new: a screen that does not show the last
    /// of them yet has lost nothing.
    @Test func lettersTypedAfterACorrectionAreNotTakenForLostOnes() async throws {
        let app = FakeApp(.terminal), typer = LiveTyper(system: app.system), journal = DictationJournal(date: .now, details: [:])
        let lag = OSAllocatedUnfairLock(initialState: 0)
        app[\.screen] = { "% " + $0.dropLast(lag.withLock { $0 }) }
        typer.journal = journal
        typer.update(to: "first words and the wrong")
        typer.update(to: "first words and the wrong ending here")
        await settle()
        app[\.clock] += 2
        typer.update(to: "first words and a better ending now")
        await settle()
        lag.withLock { $0 = 5 }
        typer.update(to: "first words and a better end for it")
        await settle()
        #expect(app[\.text] == "first words and a better end for it")
        let held = try journal.lines().compactMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .filter { $0["event"] as? String == "held" }
        #expect(held.isEmpty)
    }

    /// A terminal tells its screen only now and then: right after a correction it still shows what was
    /// replaced. Nothing is lost then. A second later it is.
    @Test func screenThatStillShowsWhatWasCorrectedHasLostNothing() async throws {
        let app = FakeApp(.terminal), typer = LiveTyper(system: app.system), journal = DictationJournal(date: .now, details: [:])
        let old = OSAllocatedUnfairLock<String?>(initialState: nil)
        app[\.screen] = { "user@host % " + (old.withLock { $0 } ?? $0) }
        typer.journal = journal
        typer.update(to: "first words and the wrong")
        typer.update(to: "first words and the wrong ending here")
        await settle()
        app[\.clock] += 2
        old.withLock { $0 = "first words and the wrong ending here" }
        typer.update(to: "first words and a better ending now")
        await settle()
        typer.update(to: "first words and a better end for it")
        await settle()
        #expect(app[\.text] == "first words and a better end for it")
        func held() throws -> [String] {
            try journal.lines().compactMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .filter { $0["event"] as? String == "held" }.compactMap { $0["reason"] as? String }
        }
        #expect(try held().isEmpty)
        app[\.clock] += 2
        typer.update(to: "first words and a better one")
        await settle()
        #expect(app[\.text] == "first words and a better end for it")
        #expect(try held() == ["letters-lost"])
    }

    /// The screen may be behind, or drawn in a way that is not understood: corrections go on as ever.
    @Test(arguments: [0, 1, 2])
    func correctionWhileSpeakingIsNotHeldUp(kind: Int) async {
        let app = FakeApp(.terminal)
        app[\.screen] = { kind == 0 ? "% " + $0.dropLast(6) : kind == 1 ? "[Pasted text #1]" : nil }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri çalıştır, sonra")
        typer.update(to: "önce testleri çalıştır, sonra ban")
        typer.update(to: "önce testleri çalıştır, sonunda bana")
        await settle()
        #expect(app[\.text] == "önce testleri çalıştır, sonunda bana")
    }

    /// Input that has scrolled inside its box, of a misleading text: it comes into sight again row by
    /// row, and each row is looked at before it goes.
    @Test func scrolledTextIsReplacedStepByStep() async {
        for isLost in [false, true] {
            let app = FakeApp(.terminal)
            app[\.text] = own
            app[\.screen] = { text in
                let letters = Array(text)
                let lines = stride(from: 0, to: letters.count, by: 50).map { String(letters[$0..<min(letters.count, $0 + 50)]) }
                return "─── ↑ \(max(0, lines.count - 5)) more ───\n" + lines.suffix(5).map { "  " + $0 }.joined(separator: "\n") + "\n────────\n  ⏵⏵ auto mode"
            }
            let typer = LiveTyper(system: app.system)
            let typed = nonsense + " " + nonsense + " " + nonsense
            typer.update(to: typed)
            await settle()
            // Long out of sight when it happened.
            if isLost { app[\.text] = own + typed.dropFirst(25) }
            let text = final + " " + final + " " + final
            #expect(await finish(typer, text) == (isLost ? .interrupted : .completed))
            #expect(isLost ? app[\.text].hasPrefix(own) : app[\.text] == own + text + " ")
        }
    }

    // MARK: A final text that lost something

    @Test(arguments: [LiveTarget.textField, .terminal])
    func goodLiveTextSurvivesAnEmptyOrCutFinalText(in target: LiveTarget) async {
        let live = start + start + start
        for (final, result) in [("", LiveTyper.Result.completed), (start.trimmingCharacters(in: .whitespaces), .interrupted)] {
            let app = FakeApp(target)
            app[\.screen] = { "% " + $0 }
            let typer = LiveTyper(system: app.system)
            typer.update(to: live)
            await settle()
            let before = app[\.text]
            #expect(await finish(typer, final) == result)
            #expect(app[\.text] == before)
            if result == .interrupted { #expect(typer.stopReason == .finalMuchShorter) }
        }
    }

    /// Five minutes of speech with a sentence missing near the end: only the end is replaced.
    @Test func longTextIsReplacedOnlyFromWhereItDiffers() async {
        let app = FakeApp(.terminal)
        let long = (0..<600).map { "kelime\($0)" }.joined(separator: " ")
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir " + long + " " + nonsense)
        #expect(await finish(typer, "on " + long + " " + final) == .completed)
        #expect(app[\.text] == "bir " + long + " " + final + " ")
        #expect(app[\.keys].count { $0 == .backspace } <= nonsense.count + 1)
    }

    // MARK: A stop that is over

    /// The app was busy for a moment while the user spoke. The place and the text are the same, so
    /// the end is written there.
    @Test(arguments: [LiveTarget.textField, .terminal])
    func typingThatWasHeldUpIsCompletedAtTheEnd(in target: LiveTarget) async {
        let app = FakeApp(target)
        app[\.screen] = { "% " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "önce testleri çalıştır")
        await settle()
        app[\.answersFocus] = false
        typer.update(to: "önce testleri çalıştır sonra")
        await settle()
        #expect(typer.stopReason == .focusUnanswered)
        app[\.answersFocus] = true
        #expect(await finish(typer, "Önce tekstleri çalıştır, sonra anlat.") == .completed)
        #expect(app[\.text] == "Önce tekstleri çalıştır, sonra anlat. ")
    }

    /// The user did something meanwhile. That is not over, whatever the text looks like.
    @Test func typingStoppedByTheUserStaysStopped() async {
        for change in [{ $0.input.clicks += 1 }, { $0.input.otherKeyPresses += 1 }] as [@Sendable (inout FakeApp.State) -> Void] {
            let app = FakeApp()
            let typer = LiveTyper(system: app.system)
            typer.update(to: "önce testleri çalıştır")
            await settle()
            app.state.withLockUnchecked { change(&$0) }
            typer.update(to: "önce testleri çalıştır sonra")
            #expect(await finish(typer, "Önce tekstleri çalıştır.") == .interrupted)
            #expect(app[\.text] == "önce testleri çalıştır")
        }
    }

    /// Busy only when the end is to be written.
    @Test func busyAppIsWaitedForAtTheEnd() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki")
        await settle()
        app[\.missedFocus] = 8
        #expect(await finish(typer, "bir on") == .completed)
        #expect(app[\.text] == "bir on ")
    }

    @Test(arguments: [LiveTarget.textField, .terminal])
    func farWordStaysAndTheEndIsCompleted(in target: LiveTarget) async {
        let long = (10..<30).map { "sözcük\($0)" }.joined(separator: " ")
        let app = FakeApp(target)
        app[\.text] = "önceki "
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir " + long + " sonr")
        #expect(await finish(typer, "on " + long + " sonra.") == .completed)
        #expect(app[\.text] == "önceki bir " + long + " sonra. ")
        #expect(typer.stopReason == nil)
    }

    /// What the log says about each way to end on the clipboard.
    @Test func reasonIsKnownForEveryInterruption() async {
        let cases: [(LiveTyper.StopReason, @Sendable (inout FakeApp.State) -> Void)] = [
            (.notAllowed, { $0.mayType = false }), (.otherApp, { $0.app = 7 }),
            (.otherFocus, { $0.element = AXUIElementCreateApplication(7) }), (.focusUnanswered, { $0.answersFocus = false }),
            (.click, { $0.input.clicks += 1 }), (.key, { $0.input.otherKeyPresses += 1 }),
            (.hiddenKey, { $0.input.otherKeyPresses += 1; $0.input.hiddenKeyPresses += 1 }),
            (.caretUnanswered, { $0.answersCaret = false }), (.textChanged, { $0.text = "x" }), (.keyFailed, { $0.canPost = false }),
        ]
        for isWhileTyping in [true, false] {
            for (reason, change) in cases {
                let app = FakeApp()
                let typer = LiveTyper(system: app.system)
                typer.update(to: "bir iki")
                await settle()
                app.state.withLockUnchecked { change(&$0) }
                if isWhileTyping { typer.update(to: "bir iki üç") }
                #expect(await finish(typer, "bir iki üç dört") == .interrupted, "\(reason)")
                #expect(typer.stopReason == reason, "\(reason), while typing: \(isWhileTyping)")
            }
        }
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        typer.halt()
        #expect(await finish(typer, "bir iki") == .interrupted)
        #expect(typer.stopReason == .halted)
    }

    @Test func failedKeyIsNotCountedAsTyped() async {
        let typer = LiveTyper(system: app.system)
        app[\.afterKey] = [1: { $0.canPost = false }]
        typer.update(to: "uzunca bir metin daha")
        #expect(await finish(typer, "uzunca bir metin daha var") == .interrupted)
        #expect(app[\.text] == "uz")
    }

    @Test func haltedTyperSendsNothing() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        typer.halt()
        typer.update(to: "bir iki")
        #expect(await finish(typer, "bir iki") == .interrupted)
        #expect(app[\.text] == "bir")
    }

    // MARK: Letter by letter

    private func type(_ text: String, letters: Int, with typer: LiveTyper) async {
        app[\.isHeld] = true
        typer.update(to: text)
        await settle()
        for _ in 1..<letters { _ = await app.nextLetter() }
        #expect(app[\.text] == String(text.prefix(letters)))
    }

    @Test func lettersFlowInsteadOfComingInBursts() async {
        let typer = LiveTyper(system: app.system)
        let text = "iyi 👨‍👩‍👧 é ağ"
        typer.update(to: text)
        await settle()
        #expect(app[\.keys] == text.map { .text(String($0)) })
        let times = app[\.keyTimes]
        for (a, b) in zip(times, times.dropFirst()) { #expect(b - a >= 0.01 && b - a <= 0.05) }
    }

    /// However much there is to type, the app is asked only so often.
    @Test func questionsToTheAppAreBounded() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: String(repeating: "uzun ", count: 40) + "x")
        await settle()
        #expect(app[\.text].count == 201)
        #expect(app[\.keys].count <= 21 && app[\.questions] <= 40)
        #expect(app[\.keyTimes].last! < 0.3)
    }

    /// While letters flow without end, at the quickest pace that has a key for each.
    @Test func questionsPerSecondAreBoundedOverAWholeDictation() async {
        let typer = LiveTyper(system: app.system)
        var text = ""
        for index in 0..<30 {
            text += "abcde fghijk lmnopq "
            typer.update(to: text + "\(index)", within: 0.3)
        }
        await settle()
        let seconds = app[\.keyTimes].last! - app[\.keyTimes].first!
        #expect(seconds > 5)
        #expect(Double(app[\.questions]) / seconds <= 100)
    }

    /// The natural place to avoid a correction.
    @Test func lettersANewerTextDropsAreNeverTyped() async {
        let typer = LiveTyper(system: app.system)
        await type("bir özellikler", letters: 8, with: typer)
        typer.update(to: "bir özelliği")
        await settle()
        while await app.nextLetter() {}
        #expect(app[\.text] == "bir özelliği")
        #expect(!app[\.keys].contains(.backspace))
    }

    @Test func lettersThatWaitAreTypedAtOnceAtTheRelease() async {
        let typer = LiveTyper(system: app.system)
        await type("merhaba dünya", letters: 3, with: typer)
        typer.hurry()
        await settle()
        #expect(app[\.text] == "merhaba dünya" && app[\.keys].count == 4)
        while await app.nextLetter() {}
        #expect(app[\.text] == "merhaba dünya")
        #expect(await finish(typer, "merhaba dünya") == .completed)
    }

    @Test func finalTextCallsOffTheLettersThatWait() async {
        let typer = LiveTyper(system: app.system)
        await type("merhaba dünya", letters: 9, with: typer)
        #expect(await finish(typer, "Merhaba.") == .completed)
        while await app.nextLetter() {}
        #expect(app[\.text] == "Merhaba. ")
    }

    /// Between two letters, without a key at that moment.
    @Test func whatHappensBetweenTwoLettersStopsTheNext() async {
        let interruptions: [(inout FakeApp.State) -> Void] = [
            { $0.input.keyDowns += 1; $0.input.keyUps += 1 }, { $0.input.clicks += 1 }, { $0.app = 200 },
            { $0.mayType = false }, { $0.element = AXUIElementCreateApplication(101) }, { $0.element = nil },
        ]
        for change in interruptions {
            let app = FakeApp()
            app[\.isHeld] = true
            let typer = LiveTyper(system: app.system)
            typer.update(to: "merhaba dünya")
            await settle()
            _ = await app.nextLetter()
            app.state.withLockUnchecked { change(&$0) }
            while await app.nextLetter() {}
            typer.update(to: "merhaba dünya nasıl")
            typer.hurry()
            await settle()
            while await app.nextLetter() {}
            #expect(app[\.text] == "me")
        }
    }

    /// The app selects the rest of a suggestion while the letters wait. The next one would replace it.
    @Test func lettersDoNotReplaceASelectionMadeByTheApp() async {
        for letters in 1..<8 {
            let app = FakeApp()
            app[\.isHeld] = true
            let typer = LiveTyper(system: app.system)
            // Slow enough for the longest pause between two letters.
            typer.update(to: "merhabalar")
            await settle()
            for _ in 1..<letters { _ = await app.nextLetter() }
            app[\.selectedLength] = 6
            while await app.nextLetter() {}
            #expect(app[\.text] == String("merhabalar".prefix(letters)))
        }
    }

    /// Also if it was not there when the app had yet to answer about its focus.
    @Test func selectionIsLookedForAgainAfterAWait() async {
        let typer = LiveTyper(system: app.system)
        await type("merhaba", letters: 3, with: typer)
        app[\.missedFocus] = 1
        _ = await app.nextLetter()
        app[\.selectedLength] = 6
        while await app.nextLetter() {}
        #expect(app[\.text] == "mer")
    }

    /// A key takes a moment to arrive. That alone must not hold up the next letter.
    @Test func caretThatIsALittleBehindDoesNotSlowTheLetters() async {
        app[\.caretLag] = 1
        let typer = LiveTyper(system: app.system)
        await type("abcde", letters: 3, with: typer)
        #expect(app[\.clock] < 0.12)
    }

    @Test func haltStopsBetweenTwoLetters() async {
        let typer = LiveTyper(system: app.system)
        await type("merhaba", letters: 3, with: typer)
        typer.halt()
        typer.hurry()
        while await app.nextLetter() {}
        #expect(app[\.text] == "mer")
    }

    /// A busy app is given time, but gets no key without an answer; then the usual rule ends it.
    @Test(arguments: [true, false])
    func letterWaitsForAnAppThatDoesNotAnswer(answersLater: Bool) async {
        let typer = LiveTyper(system: app.system)
        await type("merhaba", letters: 3, with: typer)
        app[\.answersFocus] = false
        _ = await app.nextLetter()
        #expect(app[\.text] == "mer")
        app[\.answersFocus] = answersLater
        while await app.nextLetter() {}
        #expect(app[\.text] == (answersLater ? "merhaba" : "mer"))
        app[\.answersFocus] = true
        app[\.isHeld] = false
        typer.update(to: "merhaba dünya")
        await settle()
        #expect(app[\.text] == (answersLater ? "merhaba dünya" : "mer"))
    }

    /// Corrections wait as well, and the text of the last moment is the one that is typed.
    @Test func correctionWaitsForAnAppThatDoesNotAnswer() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki")
        await settle()
        app[\.isHeld] = true
        app[\.answersFocus] = false
        typer.update(to: "bir on")
        typer.update(to: "bir on bir")
        await settle()
        #expect(app[\.text] == "bir iki")
        app[\.answersFocus] = true
        while await app.nextLetter() {}
        #expect(app[\.text] == "bir on bir")
    }

    /// The caret is only asked for now and then, so a few letters may still come.
    @Test func lettersStopWhenTheCaretFallsSilent() async {
        let typer = LiveTyper(system: app.system)
        await type("uzunca bir metin", letters: 3, with: typer)
        app[\.answersCaret] = false
        while await app.nextLetter() {}
        #expect(app[\.text].count < 11)
        app[\.answersCaret] = true
        typer.update(to: "uzunca bir metin daha")
        await settle()
        #expect(app[\.text].count < 11)
    }

    /// The app answers the last backspace with a completion of its own.
    @Test func nothingIsInsertedIfTheAppChangesTheTextDuringACorrection() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki")
        await settle()
        app[\.afterKey] = [app[\.keys].count + 3: { $0.text = "bir ikinci" }]
        typer.update(to: "bir on")
        await settle()
        #expect(app[\.text] == "bir ikinci")
    }

    /// The focus moves by itself between two pieces of a long text at the end.
    @Test func longFinalTextStopsWhenTheElementChanges() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        app[\.afterKey] = [app[\.keys].count + 1: { $0.element = AXUIElementCreateApplication(101); $0.text = "" }]
        #expect(await finish(typer, "bir iki üç dört beş altı yedi sekiz dokuz on") == .interrupted)
        #expect(app[\.text] == "")
    }

    /// The same for letters that had to wait, and are typed at once at the release.
    @Test func longCatchUpStopsWhenTheElementChanges() async {
        app[\.isHeld] = true
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir iki üç dört beş altı yedi sekiz dokuz on")
        await settle()
        app[\.afterKey] = [2: { $0.element = AXUIElementCreateApplication(101); $0.text = "" }]
        typer.hurry()
        await settle()
        #expect(app[\.keys].count == 2 && app[\.text] == "")
    }

    /// What stopped the typing first stays the reason, or a changed text would pass for complete.
    @Test func changedTextIsNotForgottenWhenThePlaceChangesAsWell() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: "bir")
        await settle()
        app[\.text] = "bin"
        typer.update(to: "bir iki")
        await settle()
        app[\.app] = 200
        typer.update(to: "bir iki üç")
        #expect(await finish(typer, "bir") == .interrupted)
    }

    /// The app replaces something in the middle of a flow: only a few letters may still follow.
    @Test func changedTextIsNoticedWhileLettersFlow() async {
        app[\.afterKey] = [4: { $0.text = "başka" }]
        let typer = LiveTyper(system: app.system)
        typer.update(to: "merhaba dünya")
        #expect(await finish(typer, "merhaba dünya") == .interrupted)
        #expect(app[\.keys].count < 12 && !app[\.keys].contains(.backspace))
    }

    @Test func eventsStayWithinTheirLimit() async {
        let long = String(repeating: "uzun bir söz 👨‍👩‍👧 ", count: 5) + "x"
        let typer = LiveTyper(system: app.system)
        typer.update(to: long)
        await settle()
        for case .text(let text) in app[\.keys] { #expect(text.utf16.count <= 20) }
        #expect(app[\.text] == long)
    }

    // MARK: - Corrections far back while speaking

    private static let middle = (1...20).map { "word\($0)" }.joined(separator: " ")
    private static let typed = "wrong start here \(middle) and"
    private static let corrected = "the right beginning \(middle) and more"

    private func correctingTyper(_ app: FakeApp) async -> LiveTyper {
        let typer = LiveTyper(system: app.system)
        typer.correctsWhileSpeaking = true
        typer.update(to: Self.typed, within: 0)
        await settle()
        return typer
    }

    @Test(arguments: [LiveTarget.textField, .terminal])
    func mistakeFarBackIsCorrectedInAPause(in target: LiveTarget) async {
        let app = FakeApp(target)
        app[\.text] = "user "
        app[\.screen] = { "$ " + $0 }
        let typer = await correctingTyper(app)
        #expect(app[\.text] == "user " + Self.typed)
        // While the speech flows, only the new words come.
        typer.update(to: Self.corrected, within: 0)
        await settle()
        #expect(app[\.text] == "user " + Self.typed + " more")
        #expect(!app[\.keys].contains(.backspace))
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == "user " + Self.corrected)
        #expect(await finish(typer, Self.corrected + " now.") == .completed)
        #expect(app[\.text] == "user " + Self.corrected + " now. ")
    }

    /// As up to v0.0.6: nothing so far back is touched before the end.
    @Test func mistakeFarBackWaitsForTheEndUnlessChosen() async {
        let typer = LiveTyper(system: app.system)
        typer.update(to: Self.typed, within: 0)
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == Self.typed)
    }

    /// A terminal that does not tell its screen, or shows something else: the end decides, and the new words go on.
    @Test(arguments: [false, true])
    func unprovenCorrectionFarBackIsLeftForTheEnd(tellsScreen: Bool) async {
        let app = FakeApp(.terminal)
        if tellsScreen { app[\.screen] = { _ in "$ something else" } }
        let typer = await correctingTyper(app)
        for _ in 1...4 { typer.update(to: Self.corrected, within: 0, inPause: true) }
        await settle()
        #expect(app[\.text] == Self.typed + " more")
        #expect(!app[\.keys].contains(.backspace))
    }

    /// Guesses in a pause follow each other quickly: a screen that is late refuses once, not for good.
    @Test func correctionFarBackIsTriedAgainInALaterPause() async {
        let app = FakeApp(.terminal)
        let typer = await correctingTyper(app)
        for _ in 1...4 { typer.update(to: Self.corrected, within: 0, inPause: true) }
        await settle()
        #expect(!app[\.keys].contains(.backspace))
        app[\.screen] = { "$ " + $0 }
        app[\.clock] += 1.1
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == Self.corrected)
    }

    /// Three pauses without proof: the end decides.
    @Test func correctionFarBackIsGivenUpIfItIsNeverProven() async {
        let app = FakeApp(.terminal)
        let typer = await correctingTyper(app)
        for _ in 1...3 {
            typer.update(to: Self.corrected, within: 0, inPause: true)
            await settle()
            app[\.clock] += 1.1
        }
        app[\.screen] = { "$ " + $0 }
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(!app[\.keys].contains(.backspace))
    }

    private static func texts(words: Int) -> (typed: String, corrected: String) {
        let middle = (1...words).map { "word\($0)" }.joined(separator: " ")
        return ("wrong start here \(middle) and", "the right beginning \(middle) and more")
    }

    /// Much that waits does not wait for a real pause; a breath is enough. Little does.
    @Test(arguments: [(20, false), (50, true)])
    func muchThatWaitsIsCorrectedInAShorterSilence(words: Int, isCorrected: Bool) async {
        let texts = Self.texts(words: words)
        let typer = LiveTyper(system: app.system)
        typer.correctsWhileSpeaking = true
        typer.update(to: texts.typed, within: 0)
        typer.update(to: texts.corrected, within: 0, quiet: 0.05)
        await settle()
        #expect(app[\.text] == texts.typed + " more")
        typer.update(to: texts.corrected, within: 0, quiet: 0.1)
        await settle()
        #expect(app[\.text] == (isCorrected ? texts.corrected : texts.typed + " more"))
    }

    /// A mistake more than 800 letters back waits for the end, but what is wrong behind it does not:
    /// that is corrected in a pause, and the text goes on. No word is doubled or lost.
    @Test(arguments: [LiveTarget.textField, .terminal])
    func mistakeBehindOneTooFarBackIsCorrected(in target: LiveTarget) async {
        let early = (1...120).map { "early\($0)" }.joined(separator: " "), late = (1...30).map { "late\($0)" }.joined(separator: " ")
        let app = FakeApp(target)
        app[\.text] = "user "
        app[\.screen] = { "$ " + $0 }
        let typer = LiveTyper(system: app.system)
        typer.correctsWhileSpeaking = true
        typer.update(to: "wrong start here \(early) a bad middle \(late) and", within: 0)
        let corrected = "the right beginning \(early) one good center \(late) and"
        typer.update(to: corrected + " more", within: 0)
        await settle()
        #expect(app[\.text] == "user wrong start here \(early) a bad middle \(late) and more")
        typer.update(to: corrected + " more", within: 0, inPause: true)
        await settle()
        let kept = "wrong start here \(early) one good center \(late) and more"
        #expect(app[\.text] == "user " + kept)
        let keys = app[\.keys].count
        // Nothing is left to do there, pause or not.
        typer.update(to: corrected + " more words", within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == "user " + kept + " words")
        #expect(!app[\.keys][keys...].contains(.backspace))
        // The end keeps the three old words, as up to v0.0.6, and deletes nothing for them.
        #expect(await finish(typer, corrected + " more words.") == .completed)
        #expect(app[\.text] == "user " + kept + " words. ")
    }

    /// More than 800 letters would take too long in the middle of a dictation: that is for the end.
    @Test func veryLongCorrectionWaitsForTheEnd() async throws {
        let texts = Self.texts(words: 130)
        let typer = LiveTyper(system: app.system), journal = DictationJournal(date: .now, details: [:])
        typer.journal = journal
        typer.correctsWhileSpeaking = true
        typer.update(to: texts.typed, within: 0)
        typer.update(to: texts.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == texts.typed + " more")
        #expect(!app[\.keys].contains(.backspace))
        let reasons = try journal.lines().compactMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .filter { $0["event"] as? String == "held" }.compactMap { $0["reason"] as? String }
        #expect(reasons == ["correction-too-long"])
        // As up to v0.0.6: so few other words so far back stay.
        #expect(await finish(typer, texts.corrected) == .completed)
        #expect(app[\.text] == texts.typed + " more ")
    }

    /// The text element holds something else far back, as after an automatic correction of a word.
    @Test func changedTextFarBackIsNotDeletedWhileSpeaking() async {
        let typer = await correctingTyper(app)
        app[\.text] = "Wrong" + app[\.text].dropFirst(5)
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.text] == "Wrong" + Self.typed.dropFirst(5) + " more")
        #expect(!app[\.keys].contains(.backspace))
    }

    /// The user types in the middle of it: not one more key, and the end leaves the rest alone.
    @Test func keyStopsACorrectionFarBack() async {
        let typer = await correctingTyper(app)
        let keys = app[\.keys].count
        app[\.afterKey][keys + 30] = { $0.input.keyDowns += 1; $0.input.keyUps += 1; $0.text += "x" }
        typer.update(to: Self.corrected, within: 0, inPause: true)
        await settle()
        #expect(app[\.keys].count == keys + 30)
        #expect(await finish(typer, Self.corrected) == .interrupted)
        #expect(app[\.keys].count == keys + 30)
    }

    /// The end comes right behind the pause: the correction is completed first, then the final text.
    @Test func endAfterACorrectionFarBackCompletesTheText() async {
        let typer = await correctingTyper(app)
        typer.update(to: Self.corrected, within: 0, inPause: true)
        typer.hurry()
        #expect(await finish(typer, Self.corrected + " and the end.") == .completed)
        #expect(app[\.text] == Self.corrected + " and the end. ")
    }
}

/// The checks against made-up system calls. No event is posted and no app is asked.
@MainActor
@Suite struct TypingSystemTests {
    private final class Fake: @unchecked Sendable {
        var counts: [CGEventSourceStateID.RawValue: [CGEventType.RawValue: UInt32]] = [:]
        var keysDown: Set<CGKeyCode> = []
        var posted: [(event: CGEvent, tap: CGEventTapLocation)] = []
        var hasAccess = true
        var isSecure = false
        var systemFocus = TypingSystem.Answer.noAnswer
        var attributes: [String: TypingSystem.Answer] = [:]
        var identifier = "com.apple.TextEdit"
        var settable: Set<String> = [kAXValueAttribute, kAXSelectedTextRangeAttribute]
        var text = "abc"

        func select(_ location: Int, _ length: Int) {
            var range = CFRange(location: location, length: length)
            attributes[kAXSelectedTextRangeAttribute] = .value(AXValueCreate(.cfRange, &range)!)
        }

        /// Set if there is an event tap.
        var otherPresses: Int?

        lazy var system = TypingSystem(hotkey: .init(code: 46, presses: { 1 }, otherPresses: otherPresses.map { _ in { (self.otherPresses!, 0) } }), calls: .init(
            frontApp: { 1 }, bundleIdentifier: { _ in self.identifier },
            hasAccess: { self.hasAccess }, isSecureInput: { self.isSecure }, systemFocus: { self.systemFocus },
            read: { _, attribute, parameter in
                guard let parameter else { return self.attributes[attribute] ?? TypingSystem.Answer.none }
                var range = CFRange()
                AXValueGetValue(parameter as! AXValue, .cfRange, &range)
                let units = Array(self.text.utf16)[range.location..<range.location + range.length]
                return .value(String(decoding: units, as: UTF16.self) as CFString)
            },
            isSettable: { self.settable.contains($1) },
            count: { self.counts[$0.rawValue]?[$1.rawValue] ?? 0 },
            isKeyDown: { $0 == .hidSystemState && self.keysDown.contains($1) },
            post: { self.posted.append(($0, $1)) }
        )).typerSystem
    }

    private let fake = Fake()

    private func makeField() {
        fake.attributes[kAXFocusedUIElementAttribute] = .value(AXUIElementCreateApplication(1))
        fake.attributes[kAXRoleAttribute] = .value(kAXTextAreaRole as CFString)
        fake.select(3, 0)
    }

    @Test func onlyHardwareInputCounts() {
        fake.keysDown = [46]
        let before = fake.system.input(nil)
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let hardware = CGEventSourceStateID.hidSystemState.rawValue
        fake.counts[CGEventSourceStateID.combinedSessionState.rawValue] = Dictionary(uniqueKeysWithValues: types.map { ($0.rawValue, 9) })
        #expect(!fake.system.input(before).showsUserInput(since: before))
        for type in types.dropFirst() {
            fake.counts[hardware] = [type.rawValue: 1]
            #expect(fake.system.input(before).showsUserInput(since: before))
        }
        fake.counts[hardware] = [CGEventType.keyDown.rawValue: 1]
        #expect(!fake.system.input(before).showsUserInput(since: before))
        fake.keysDown = [46, 58, 59]  // ⌃⌥ are held as well
        #expect(!fake.system.input(before).showsUserInput(since: before))
        fake.keysDown = [46, 0]
        #expect(fake.system.input(before).showsUserInput(since: before))
    }

    /// The wheel is only counted. By itself it is no reason to stop.
    @Test func wheelIsCountedButIsNoInput() {
        let before = fake.system.input(nil)
        fake.counts[CGEventSourceStateID.hidSystemState.rawValue] = [CGEventType.scrollWheel.rawValue: 7]
        let now = fake.system.input(before)
        #expect(now.scrolls == 7 && !now.showsUserInput(since: before))
    }

    /// The tap swallows the shortcut's key; whatever the hardware counters make of that, pressing
    /// it to finish a hands-free recording is not typing.
    @Test func withATapOnlyItsCountTellsOtherKeys() {
        fake.otherPresses = 3
        let before = fake.system.input(nil)
        let hardware = CGEventSourceStateID.hidSystemState.rawValue
        for (downs, ups, keys) in [(0, 0, []), (1, 0, [46]), (1, 1, []), (30, 0, [46, 63]), (0, 1, [])] as [(UInt32, UInt32, Set<CGKeyCode>)] {
            fake.counts[hardware] = [CGEventType.keyDown.rawValue: downs, CGEventType.keyUp.rawValue: ups]
            fake.keysDown = keys
            #expect(!fake.system.input(before).showsUserInput(since: before))
        }
        fake.otherPresses = 4
        #expect(fake.system.input(before).showsUserInput(since: before))
        fake.otherPresses = 3
        fake.counts[hardware] = [CGEventType.leftMouseDown.rawValue: 1]
        #expect(fake.system.input(before).showsUserInput(since: before))
    }

    @Test func keysGoIntoTheSessionWithoutModifiers() {
        let isText = fake.system.post(.text("ş")), isBackspace = fake.system.post(.backspace)
        #expect(isText && isBackspace)
        #expect(fake.posted.count == 4)
        #expect(fake.posted.allSatisfy { $0.tap == .cgSessionEventTap && $0.event.flags.isEmpty })
    }

    @Test func accessAndSecureInputDecideWhetherKeysMayBeSent() {
        #expect(fake.system.mayType())
        fake.isSecure = true
        #expect(!fake.system.mayType())
        fake.isSecure = false
        fake.hasAccess = false
        #expect(!fake.system.mayType())
    }

    @Test func editableElementIsRecognisedAndRead() throws {
        makeField()
        let focus = try #require(fake.system.focus())
        #expect(fake.system.target(focus) == .textField)
        #expect(fake.system.caret(focus, 2) == CaretReading(position: 3, selectedLength: 0, textBefore: "bc"))
        #expect(fake.system.caret(focus, 9)?.textBefore == "abc")
    }

    @Test func elementThatFallsShortIsNoTarget() throws {
        let changes: [(Fake) -> Void] = [
            { $0.settable = [kAXValueAttribute] }, { $0.settable = [kAXSelectedTextRangeAttribute] },
            { $0.select(0, 2) }, { $0.attributes[kAXSelectedTextRangeAttribute] = TypingSystem.Answer.none },
            { $0.attributes[kAXSubroleAttribute] = .value(kAXSecureTextFieldSubrole as CFString) },
            { $0.attributes[kAXRoleAttribute] = .noAnswer },
            { $0.attributes[kAXRoleAttribute] = .value(kAXTableRole as CFString) },
        ]
        for change in changes {
            fake.attributes = [:]
            fake.settable = [kAXValueAttribute, kAXSelectedTextRangeAttribute]
            makeField()
            change(fake)
            #expect(fake.system.target(try #require(fake.system.focus())) == nil)
        }
    }

    /// An element that doesn't say whether it is part of a web page might be one, for example in
    /// the browser that cmux has built in.
    @Test func terminalThatLeavesAQuestionOpenIsNoTarget() throws {
        fake.identifier = "com.cmuxterm.app"
        makeField()
        fake.settable = []
        #expect(fake.system.target(try #require(fake.system.focus())) == .terminal)
        for attribute in [kAXSubroleAttribute, "AXDOMClassList", kAXSelectedTextRangeAttribute] {
            let answer = fake.attributes[attribute]
            fake.attributes[attribute] = .noAnswer
            #expect(fake.system.target(try #require(fake.system.focus())) == nil, "\(attribute)")
            fake.attributes[attribute] = answer
        }
    }

    /// Terminals tell their screen as the text of the element, at times with all that has scrolled away.
    @Test func screenOfATerminalIsItsText() throws {
        makeField()
        let focus = try #require(fake.system.focus())
        #expect(fake.system.screen(focus) == .untold)
        fake.text = String(repeating: "eski satır\n", count: 5_000) + "% son"
        fake.attributes[kAXNumberOfCharactersAttribute] = .value(fake.text.utf16.count as CFNumber)
        guard case .text(let screen) = fake.system.screen(focus) else { Issue.record("no text"); return }
        #expect(screen.hasSuffix("% son") && screen.utf16.count == 40_000)
        fake.attributes[kAXNumberOfCharactersAttribute] = .noAnswer
        #expect(fake.system.screen(focus) == .noAnswer)
        #expect(fake.system.screen(Focus(app: 1)) == .untold)
    }

    @Test func missingElementAndMissingAnswerAreNotTheSame() throws {
        let focus = try #require(fake.system.focus())
        #expect(focus.element == nil && fake.system.target(focus) == nil)
        fake.attributes[kAXFocusedUIElementAttribute] = .noAnswer
        #expect(fake.system.focus() == nil)
    }

    /// A launcher's panel has the keyboard while another app stays in front.
    @Test func focusOfAnotherAppsPanelIsSeen() throws {
        makeField()
        let before = try #require(fake.system.focus())
        let panel = AXUIElementCreateApplication(2)
        fake.systemFocus = .value(panel)
        let focus = try #require(fake.system.focus())
        #expect(focus.element.map { CFEqual($0, panel) } == true)
        #expect(!focus.isSame(as: before))
    }

    @Test func focusIsTheSameOnlyWithTheSameElement() {
        let one = AXUIElementCreateApplication(1), two = AXUIElementCreateApplication(2)
        #expect(Focus(app: 1, element: one).isSame(as: Focus(app: 1, element: AXUIElementCreateApplication(1))))
        #expect(Focus(app: 1).isSame(as: Focus(app: 1)))
        #expect(!Focus(app: 1, element: one).isSame(as: Focus(app: 1, element: two)))
        #expect(!Focus(app: 1, element: one).isSame(as: Focus(app: 1)))
        #expect(!Focus(app: 1).isSame(as: Focus(app: 1, element: one)))
        #expect(!Focus(app: 1).isSame(as: Focus(app: 2)))
    }
}

/// The real key events, handed straight to a text view of this process. Nothing is posted.
@MainActor
@Suite struct TypedKeyTests {
    private let source = CGEventSource(stateID: .privateState)!

    @Test func eventsCarryNoModifiersWhateverIsHeld() {
        source.localEventsSuppressionInterval = 0
        for key in [TypedKey.backspace, .text("ş"), .text("👨‍👩‍👧 iki")] {
            let events = key.events(from: source)
            #expect(events.map(\.type) == [.keyDown, .keyUp])
            #expect(events.allSatisfy { $0.flags.isEmpty })
        }
    }

    @Test func textViewShowsWhatWasTyped() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        view.isAutomaticQuoteSubstitutionEnabled = false
        window.contentView = view
        window.makeFirstResponder(view)
        // Key bindings such as backspace need it in an app that is not active.
        view.inputContext?.activate()

        func press(_ key: TypedKey) {
            for event in key.events(from: source).compactMap(NSEvent.init(cgEvent:)) {
                #expect(event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]))
                if event.type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
            }
        }
        let text = "Işık, İğde öyküsü \"çğş\" µ €5 👍🏽 é"
        text.split(separator: " ", omittingEmptySubsequences: false).forEach { press(.text($0 + " ")) }
        press(.backspace)
        #expect(view.string == text)
        let edit = TextEdit(from: text, to: "Işık, iğde")
        for _ in 0..<edit.deletions { press(.backspace) }
        press(.text(edit.insertion))
        #expect(view.string == "Işık, iğde")
    }
}

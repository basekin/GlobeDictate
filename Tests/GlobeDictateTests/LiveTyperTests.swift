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
            input: { _ in self[\.input] },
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
            post: { key in
                self.state.withLockUnchecked { state in
                    guard state.canPost else { return false }
                    state.keys.append(key)
                    state.keyTimes.append(state.clock)
                    switch key {
                    case .backspace: if !state.text.isEmpty { state.text.removeLast() }
                    case .text(let text): state.text = state.change(state.text + text)
                    }
                    state.afterKey.removeValue(forKey: state.keys.count)?(&state)
                    return true
                }
            },
            pause: { self[\.clock] += $0 }, now: { self[\.clock] },
            later: { time, action in
                if self[\.isHeld] { return self.state.withLockUnchecked { $0.held.append((time, action)) } }
                self[\.clock] += time
                action()
            }
        )
    }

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

    /// 75 backspaces. An app that is slow to answer holds them up for 0.25 s at most in all, and none
    /// is sent without an answer.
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
        #expect(result == (answerTime <= 0.001 ? .completed : .interrupted))
        #expect(backspaces == 75 || answerTime > 0.001)
        // The keys, the budget and the checks every 8 keys, which have always been there.
        #expect(app[\.clock] - start < 75 * 0.003 + 0.25 + 14 * answerTime + 0.05)
    }

    /// A moment without an answer in the middle of a deletion is waited for; a longer one ends it.
    @Test(arguments: [(3, true), (12, false)])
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
        #expect(await finish(typer, "on " + long + " son") == .interrupted)
        #expect(app[\.text] == "bir " + long)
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

        lazy var system = TypingSystem(hotkey: .init(code: 46, presses: { 1 }, otherPresses: otherPresses.map { _ in { self.otherPresses! } }), calls: .init(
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

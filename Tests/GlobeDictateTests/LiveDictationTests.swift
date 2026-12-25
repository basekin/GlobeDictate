import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// A recording that grows by itself and a sidecar that answers when told.
private final class FakeRecording: RecordedAudio, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded = 0
    private(set) var wasReadOnMain = false
    var count: Int {
        get { lock.withLock { recorded } }
        set { lock.withLock { recorded = newValue } }
    }

    func samples(from start: Int) -> [Float] {
        lock.withLock {
            wasReadOnMain = wasReadOnMain || Thread.isMainThread
            return [Float](repeating: 0.1, count: recorded - start)
        }
    }
}

/// A terminal that collects what is typed.
private final class TypedText: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var clicks: UInt32 = 0
    var value: String { lock.withLock { text } }

    func click() { lock.withLock { clicks += 1 } }

    /// Keeps all letters but the first of each text waiting.
    var isHeld = false
    private var held: [() -> Void] = []
    func releaseLetters() { LiveTyper.queue.sync { held.forEach { $0() }; held = [] } }
    private var isRefusing = false
    func refuseKeys() { lock.withLock { isRefusing = true } }

    private func press(_ key: TypedKey) {
        lock.withLock { if case .text(let new) = key { text += new } else { text.removeLast() } }
    }

    func makeTyper() -> LiveTyper {
        LiveTyper(system: .init(
            mayType: { true }, frontApp: { 1 }, focus: { Focus(app: 1) }, target: { _ in .terminal },
            input: { _ in
                InputSnapshot(keyDowns: 0, keyUps: 0, clicks: self.lock.withLock { self.clicks }, hotkeyPresses: 1, isHotkeyDown: true)
            },
            caret: { _, _ in nil }, post: { key in
                if self.lock.withLock({ self.isRefusing }) { return false }
                self.press(key)
                return true
            }, pause: { _ in }, later: { if self.isHeld { self.held.append($1) } else { $1() } }
        ))
    }
}

@MainActor
@Suite(.serialized)
final class LiveDictationTests {
    private let audio = FakeRecording()
    private var recorded: Int {
        get { audio.count }
        set { audio.count = newValue }
    }
    private var canGuess = true
    private var canBegin = true
    private var asked: [(wav: URL, language: String?, answer: (Result<Guess, Error>) -> Void)] = []
    private var typed: [String] = []

    private func makeDictation() -> LiveDictation {
        LiveDictation(audio: audio, typer: text.makeTyper(), surroundings: .init(
            canGuess: { self.canGuess },
            guess: { self.asked.append(($0, $1, $2)) },
            canBegin: { self.canBegin }
        ))
    }

    private let text = TypedText()

    private func answer(_ guess: String) async {
        let count = asked.count
        recorded += 8_000
        #expect(await eventually { self.asked.count == count + 1 })
        asked.last?.answer(.success(Guess(text: guess, language: "tr")))
    }

    @Test func oneGuessAtATimeAndItsFileIsDeleted() async throws {
        let dictation = makeDictation()
        recorded = 4_000
        try await Task.sleep(for: .milliseconds(150))
        #expect(asked.isEmpty)
        recorded = 20_000
        #expect(await eventually { self.asked.count == 1 })
        recorded = 60_000
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked.count == 1)
        #expect(FileManager.default.fileExists(atPath: asked[0].wav.path))
        asked[0].answer(.failure(TranscriptionError.failed))
        #expect(!FileManager.default.fileExists(atPath: asked[0].wav.path))
        // A failure is ignored and the next guess follows.
        #expect(await eventually { self.asked.count == 2 })
        #expect(!audio.wasReadOnMain)
        dictation.stopGuessing()
        asked[1].answer(.failure(TranscriptionError.interrupted))
        #expect(!FileManager.default.fileExists(atPath: asked[1].wav.path))
    }

    @Test func agreedWordsAreTypedAndTheFinalTextCompletesThem() async {
        let dictation = makeDictation()
        recorded = 8_000
        await answer("merhaba")
        await answer("merhaba dünya")
        #expect(await eventually { self.text.value == "merhaba" })
        await answer("merhaba dünya nasıl")
        await answer("merhaba dünya nasıl")
        #expect(asked.last?.language == nil)  // too short to be sure
        recorded += 20_000
        #expect(await eventually { self.text.value == "merhaba dünya nasıl" })
        var result: LiveTyper.Result?
        dictation.finish(with: "Merhaba dünya, nasılsın?") { result = $0 }
        #expect(await eventually { result == .completed })
        #expect(text.value == "Merhaba dünya, nasılsın? ")
    }

    @Test func guessThatArrivesAfterTheReleaseTypesNothing() async throws {
        let dictation = makeDictation()
        recorded = 8_000
        await answer("bir")
        recorded += 8_000
        #expect(await eventually { self.asked.count == 2 })
        dictation.stopGuessing()
        asked[1].answer(.success(Guess(text: "bir", language: "tr")))
        var result: LiveTyper.Result?
        dictation.finish(with: "bir") { result = $0 }
        #expect(await eventually { result == .neverStarted })
        #expect(text.value == "")
    }

    @Test func waitsUntilTypingMayBeginAndThenTypesAllOfIt() async throws {
        canBegin = false
        let dictation = makeDictation()
        recorded = 8_000
        await answer("bir iki")
        await answer("bir iki")
        #expect(text.value == "")
        canBegin = true
        await answer("bir iki üç")
        #expect(await eventually { self.text.value == "bir iki" })
        dictation.stopGuessing()
    }

    @Test func asksNothingWhileTheModelIsNotFree() async throws {
        canGuess = false
        let dictation = makeDictation()
        recorded = 32_000
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked.isEmpty)
        dictation.stopGuessing()
    }
}

/// From the start of a recording to its text in the app or on the clipboard.
@MainActor
@Suite(.serialized)
final class LiveTypingTests {
    private let audio = FakeRecording()
    private let text = TypedText()
    private let pasteboard = NSPasteboard.withUniqueName()
    private var pasted: [String] = []
    private var problems: [String] = []
    private var areKeysUp = true
    private var asked: [(Result<Guess, Error>) -> Void] = []
    private var conditions = LiveConditions(
        isTurnedOn: true, isModelFree: true, hasAccess: true, isSecureInput: false, isOwnAppActive: false, isEarlierTextDone: false
    )
    private lazy var inserter = TextInserter(pasteboard: pasteboard, system: .init(
        isTrusted: { true }, isOwnAppActive: { false }, areHotkeyKeysUp: { self.areKeysUp },
        paste: { self.pasted.append(self.pasteboard.string(forType: .string) ?? ""); return true }
    ))
    private lazy var live = LiveTyping(inserter: inserter, surroundings: .init(
        conditions: { self.conditions }, audio: { self.audio }, makeTyper: { self.text.makeTyper() },
        guess: { _, _, answer in self.asked.append(answer) }
    ))
    private let wav = URL(filePath: "/nonexistent/a.wav")

    init() {
        pasteboard.clearContents()
        pasteboard.setString("eski", forType: .string)
    }

    deinit {
        pasteboard.releaseGlobally()
    }

    /// Two agreeing guesses.
    private func speak(_ guess: String) async {
        for _ in 0..<2 {
            let count = asked.count
            audio.count += 16_000
            // The recording goes on, as a slow answer is followed by a longer pause.
            #expect(await eventually { self.audio.count += 160; return self.asked.count > count })
            asked.last?(.success(Guess(text: guess, language: "tr")))
        }
    }

    private func end(with final: String, mayPaste: Bool = true) {
        live.expectText(of: wav, for: live.recordingEnded(), mayPaste: mayPaste)
        live.textArrived(final, of: wav) { if !final.isEmpty { live.insert(final) } }
    }

    @Test func textIsTypedLiveAndTheClipboardLeftAlone() async {
        live.recordingStarted()
        #expect(live.isActive)
        await speak("bir iki")
        #expect(await eventually { self.text.value == "bir iki" })
        end(with: "Bir iki.")
        #expect(await eventually { self.text.value == "Bir iki. " && !self.live.isActive })
        #expect(pasted.isEmpty && problems.isEmpty)
        #expect(pasteboard.string(forType: .string) == "eski")
    }

    /// The toggle, or a model that is loading or busy: not even a guess is asked for.
    /// The globe stays until the text is complete.
    @Test func actionWaitsForTheLastKey() async {
        var seen: [String] = []
        live.whenTyped { seen.append("idle") }
        #expect(seen == ["idle"])
        live.recordingStarted()
        await speak("merhaba")
        await speak("merhaba dünya")
        end(with: "Merhaba dünya.")
        live.whenTyped { seen.append("replaced") }
        live.whenTyped { seen.append(self.text.value) }
        #expect(seen == ["idle"])
        #expect(await eventually { seen == ["idle", "Merhaba dünya. "] })
    }

    @Test func withoutTheConditionsTheTextIsOnlyPasted() async throws {
        let good = conditions
        for change in [{ $0.isTurnedOn = false }, { $0.isModelFree = false }] as [(inout LiveConditions) -> Void] {
            conditions = good
            change(&conditions)
            live.recordingStarted()
            #expect(!live.isActive)
            audio.count = 32_000
            try await Task.sleep(for: .milliseconds(150))
            #expect(asked.isEmpty)
            let count = pasted.count
            end(with: "metin")
            #expect(await eventually { self.pasted.count == count + 1 })
        }
        #expect(pasted == ["metin ", "metin "])
        #expect(text.value.isEmpty)
    }

    @Test func pastesWhileTypingMayNotBegin() async throws {
        conditions.isSecureInput = true
        live.recordingStarted()
        await speak("bir")
        try await Task.sleep(for: .milliseconds(100))
        end(with: "bir")
        #expect(await eventually { self.pasted == ["bir "] })
        #expect(text.value.isEmpty)
    }

    /// It is to be pasted once the keys are up.
    @Test func waitsForTheEarlierText() async throws {
        areKeysUp = false
        inserter.insert("önceki")
        live.recordingStarted()
        await speak("bir")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!inserter.isIdle && text.value.isEmpty)
        areKeysUp = true
        #expect(await eventually { self.inserter.isIdle })
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        _ = live.recordingEnded()
    }

    @Test func interruptedTextIsLeftOnTheClipboardWithAMessage() async {
        inserter.onProblem = { self.problems.append($0) }
        live.recordingStarted()
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        text.click()
        end(with: "bir iki")
        #expect(await eventually { self.problems == [LiveTyping.interrupted] })
        #expect(pasteboard.string(forType: .string) == "bir iki")
        #expect(text.value == "bir" && pasted.isEmpty)
    }

    /// It ended by itself, and the user may be in another app: whether live typing was off or never began.
    @Test(arguments: [true, false])
    func unattendedTextIsNotPasted(isGuessing: Bool) async throws {
        inserter.onProblem = { self.problems.append($0) }
        conditions.isTurnedOn = isGuessing
        conditions.isSecureInput = true
        live.recordingStarted()
        if isGuessing { await speak("bir") }
        end(with: "bir iki", mayPaste: false)
        #expect(await eventually { self.problems == [Text.clipboardPaste()] })
        #expect(pasteboard.string(forType: .string) == "bir iki")
        #expect(pasted.isEmpty && text.value.isEmpty)
        // It says nothing about the next one.
        end(with: "üç")
        #expect(await eventually { self.pasted == ["üç "] })
    }

    @Test func unattendedTextIsCompletedWhereItWasTyped() async {
        live.recordingStarted()
        await speak("bir iki")
        #expect(await eventually { self.text.value == "bir iki" })
        end(with: "Bir iki üç.", mayPaste: false)
        #expect(await eventually { self.text.value == "Bir iki üç. " && !self.live.isActive })
        #expect(pasteboard.string(forType: .string) == "eski")
    }

    @Test func emptyUnattendedTextLeavesTheClipboardAlone() async {
        conditions.isSecureInput = true
        live.recordingStarted()
        await speak("bir")
        end(with: "", mayPaste: false)
        #expect(await eventually { !self.live.isActive })
        #expect(pasteboard.string(forType: .string) == "eski")
    }

    /// The screen was locked: not one more letter, and the text on the clipboard.
    @Test func haltedTextIsLeftOnTheClipboard() async {
        inserter.onProblem = { self.problems.append($0) }
        text.isHeld = true
        live.recordingStarted()
        await speak("merhaba")
        #expect(await eventually { self.text.value == "me" })
        live.halt()
        end(with: "Merhaba.", mayPaste: false)
        #expect(await eventually { self.problems == [LiveTyping.interrupted] })
        text.releaseLetters()
        #expect(text.value == "me" && pasted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "Merhaba.")
    }

    @Test func emptyFinalTextRemovesTheGuess() async {
        live.recordingStarted()
        await speak("you")
        #expect(await eventually { self.text.value == "you" })
        end(with: "")
        #expect(await eventually { self.text.value.isEmpty && !self.live.isActive })
        #expect(pasted.isEmpty)
    }

    /// Nothing was said after all: there is no text to rescue, and the clipboard is not ours.
    @Test func interruptedEmptyTextLeavesTheClipboardAlone() async {
        inserter.onProblem = { self.problems.append($0) }
        live.recordingStarted()
        await speak("you")
        #expect(await eventually { self.text.value == "you" })
        text.refuseKeys()
        end(with: "")
        #expect(await eventually { !self.live.isActive })
        #expect(pasteboard.string(forType: .string) == "eski" && problems.isEmpty)
    }

    @Test func quittingLeavesTheTextOnTheClipboard() async {
        live.recordingStarted()
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        end(with: "bir iki")
        live.quit()
        #expect(pasteboard.string(forType: .string) == "bir iki")
        #expect(!live.isActive)
    }

    @Test func lettersThatWaitComeAtTheReleaseButNotAfterQuitting() async throws {
        text.isHeld = true
        live.recordingStarted()
        await speak("merhaba")
        #expect(await eventually { !self.text.value.isEmpty })
        #expect(text.value == "me")
        _ = live.recordingEnded()
        #expect(await eventually { self.text.value == "merhaba" })

        live.recordingStarted()
        await speak("dünya")
        #expect(await eventually { self.text.value == "merhabad" })
        live.quit()
        text.releaseLetters()
        #expect(text.value == "merhabad")
    }

    /// Quitting while a text is being completed, or while it is still being transcribed.
    @Test(arguments: [true, false])
    func quittingStopsWhatIsStillToBeTyped(isTextKnown: Bool) async {
        text.isHeld = true
        live.recordingStarted()
        await speak("merhaba")
        #expect(await eventually { self.text.value == "me" })
        // The typing stands still, as if the app were busy.
        let isFree = DispatchSemaphore(value: 0)
        LiveTyper.queue.async { isFree.wait() }
        live.expectText(of: wav, for: live.recordingEnded())
        if isTextKnown { live.textArrived("Merhaba.", of: wav) { live.insert("Merhaba.") } }
        live.quit()
        #expect(!live.isActive)
        isFree.signal()
        text.releaseLetters()
        #expect(text.value == "me")
        #expect(pasteboard.string(forType: .string) == (isTextKnown ? "Merhaba." : "eski"))
    }

    @Test func quittingWithoutAFinalTextLeavesTheClipboardAlone() async {
        live.recordingStarted()
        await speak("bir")
        live.quit()
        #expect(pasteboard.string(forType: .string) == "eski")
    }
}

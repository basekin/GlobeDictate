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
            return (start..<recorded).map { silence.contains($0) ? 0 : 0.1 }
        }
    }

    /// Nobody speaks there.
    var silence = 0..<0
}

/// A terminal that collects what is typed.
private final class TypedText: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var clicks: UInt32 = 0
    var value: String { lock.withLock { text } }

    func click() { lock.withLock { clicks += 1 } }

    var isScreenReadable = false

    /// The event tap's view of the keys.
    private var filter = ShortcutFilter(code: 46, modifiers: .fn)
    func press(_ kind: ShortcutFilter.Kind, _ code: UInt32, _ flags: CGEventFlags, isRepeat: Bool = false) -> ShortcutFilter.Event? {
        lock.withLock { filter.handle(kind, code: code, flags: flags, isRepeat: isRepeat).event }
    }

    /// Keeps all letters but the first of each text waiting.
    var isHeld = false
    private var held: [() -> Void] = []
    func releaseLetters() { LiveTyper.queue.sync { held.forEach { $0() }; held = [] } }
    private var isRefusing = false
    func refuseKeys() { lock.withLock { isRefusing = true } }

    func press(_ key: TypedKey) {
        lock.withLock { if case .text(let new) = key { text += new } else { text.removeLast() } }
    }

    func makeTyper() -> LiveTyper {
        LiveTyper(system: .init(
            mayType: { true }, frontApp: { 1 }, focus: { Focus(app: 1) }, target: { _ in .terminal },
            input: { _ in
                self.lock.withLock {
                    InputSnapshot(
                        keyDowns: 0, keyUps: 0, clicks: self.clicks, hotkeyPresses: 0, isHotkeyDown: false,
                        otherKeyPresses: self.filter.otherKeyPresses, hiddenKeyPresses: self.filter.hiddenKeyPresses
                    )
                }
            },
            caret: { _, _ in nil }, screen: { _ in self.isScreenReadable ? .text("% " + self.value) : .untold }, post: { key in
                if self.lock.withLock({ self.isRefusing }) { return false }
                self.press(key)
                return true
            }, bundleIdentifier: { _ in "com.example.terminal" }, pause: { _ in }, later: { if self.isHeld { self.held.append($1) } else { $1() } }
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
    private var prepared: [(wav: URL, position: Int, answer: (Result<PreparedText, Error>) -> Void)] = []

    private func makeDictation() -> LiveDictation {
        LiveDictation(audio: audio, typer: text.makeTyper(), surroundings: .init(
            canGuess: { self.canGuess },
            guess: { self.asked.append(($0, $1, $2)) },
            prepare: { self.prepared.append(($0, $1, $2)) },
            canBegin: { self.canBegin },
            correctsWhileSpeaking: { self.correctsWhileSpeaking }
        ))
    }

    private var correctsWhileSpeaking = true

    private let text = TypedText()

    deinit {
        // The last guess may be left without an answer.
        asked.forEach { try? FileManager.default.removeItem(at: $0.wav) }
        prepared.forEach { try? FileManager.default.removeItem(at: $0.wav) }
    }

    private func answer(_ guess: String) async {
        let count = asked.count
        recorded += 8_000
        #expect(await eventually { self.asked.count == count + 1 })
        asked.last?.answer(.success(Guess(text: guess, language: "tr")))
    }

    /// The final text of what is long over is worked out while the user still speaks.
    @Test func finalTextIsPreparedWhileTheRecordingGoesOn() async throws {
        let dictation = makeDictation()
        var answered = 0
        // Without a pause a segment ends after 24 s.
        func speak(until condition: @escaping () -> Bool) async throws {
            // What follows looks at what was waited for.
            try #require(await eventually(timeout: 15) {
                if condition() { return true }
                if self.asked.count > answered {
                    answered = self.asked.count
                    self.asked.last?.answer(.success(Guess(text: "bir", language: "tr")))
                }
                self.recorded += 8_000
                return false
            })
        }
        recorded = 10 * 16_000
        try await speak { self.prepared.count == 1 }
        #expect(prepared[0].position == 0)
        #expect(try Data(contentsOf: prepared[0].wav).count > 28 * 32_000)
        // The guesses do not wait for it, and there is only one preparation at a time.
        let count = asked.count
        try await speak { self.asked.count > count + 3 }
        #expect(prepared.count == 1)
        prepared[0].answer(.success(PreparedText(end: 20 * 16_000)))
        #expect(!FileManager.default.fileExists(atPath: prepared[0].wav.path))
        // The next one begins where the first one ended, once there is enough again.
        try await speak { self.prepared.count == 2 }
        #expect(prepared[1].position == 20 * 16_000)
        // Nothing was ready: again a little later.
        let before = recorded
        prepared[1].answer(.success(PreparedText(end: 20 * 16_000)))
        try await speak { self.prepared.count == 3 }
        #expect(prepared[2].position == 20 * 16_000 && recorded >= before + 5 * 16_000)
        // The server was started again and knows nothing of it: all over again.
        prepared[2].answer(.success(PreparedText(end: 0)))
        try await speak { self.prepared.count == 4 }
        #expect(prepared[3].position == 0)
        #expect(try Data(contentsOf: prepared[3].wav).count > 58 * 32_000)
        dictation.stopGuessing()
    }

    /// The text that is settled while the user speaks replaces the guesses at it, if that is chosen.
    @Test(arguments: [true, false])
    func settledTextCorrectsTheGuessesWhileSpeaking(isChosen: Bool) async {
        correctsWhileSpeaking = isChosen
        let dictation = makeDictation()
        var answered = 0
        func speak(until condition: @escaping () -> Bool) async {
            #expect(await eventually {
                if condition() { return true }
                if self.asked.count > answered {
                    answered = self.asked.count
                    self.asked.last?.answer(.success(Guess(text: "bir iki üç", language: "tr")))
                }
                self.recorded += 8_000
                return false
            })
        }
        recorded = 10 * 16_000
        // By then the first segment has ended, somewhere in the second half of 24 s.
        await speak { self.prepared.count == 1 }
        prepared[0].answer(.success(PreparedText(end: 10 * 16_000, text: "Dört iki üç")))
        let count = asked.count
        await speak { self.asked.count > count + 3 }
        LiveTyper.queue.sync {}
        #expect(text.value.hasPrefix(isChosen ? "Dört iki üç bir" : "bir iki üç bir"))
        dictation.stopGuessing()
    }

    /// After a change of language no word of the guesses is in the settled text. The segment that ended
    /// in the silence before the end of the piece tells where it belongs.
    @Test func settledTextWithOtherWordsIsPlacedByTheSilence() async {
        audio.silence = 11 * 16_000..<12 * 16_000
        let dictation = makeDictation()
        var answered = 0
        func speak(until condition: @escaping () -> Bool) async {
            #expect(await eventually {
                if condition() { return true }
                if self.asked.count > answered {
                    answered = self.asked.count
                    self.asked.last?.answer(.success(Guess(text: "bir iki üç", language: "tr")))
                }
                self.recorded += 1_600
                return false
            })
        }
        recorded = 16_000
        await speak { self.prepared.count == 1 }
        prepared[0].answer(.success(PreparedText(end: 12 * 16_000 + 800, text: "One two three four")))
        let count = asked.count
        await speak { self.asked.count > count + 3 }
        LiveTyper.queue.sync {}
        #expect(text.value.hasPrefix("One two three four bir"))
        dictation.stopGuessing()
    }

    @Test func languageIsGivenOnOnlyIfItIsClear() async {
        let dictation = makeDictation()
        for (isClear, expected) in [(false, nil), (true, "en"), (false, "en")] as [(Bool, String?)] {
            let count = asked.count
            recorded += 8_000
            #expect(await eventually { self.asked.count == count + 1 })
            asked.last?.answer(.success(Guess(text: "a", language: "en", isClear: isClear)))
            recorded += 8_000
            #expect(await eventually { self.asked.count == count + 2 })
            #expect(asked.last?.language == expected)
            asked.last?.answer(.success(Guess(text: "a", language: "tr", isClear: false)))
        }
        dictation.stopGuessing()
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
    private var wavs: [URL] = []
    private var conditions = LiveConditions(
        isTurnedOn: true, isModelFree: true, hasAccess: true, isSecureInput: false, isOwnAppActive: false, isEarlierTextDone: false
    )
    private var unfinished = UnfinishedText.clipboard
    private let handover = WaitingText.Handover(name: .init("local.test.waiting.\(UUID().uuidString)"))
    private lazy var inserter = TextInserter(pasteboard: pasteboard, waitingText: WaitingText(handover: handover), system: .init(
        isTrusted: { true }, isOwnAppActive: { false }, areHotkeyKeysUp: { self.areKeysUp },
        paste: { self.pasted.append(self.pasteboard.string(forType: .string) ?? ""); return true },
        unfinished: { self.unfinished }
    ))
    private lazy var live = LiveTyping(inserter: inserter, surroundings: .init(
        conditions: { self.conditions }, audio: { self.audio }, makeTyper: { self.text.makeTyper() },
        guess: { wav, _, answer in self.wavs.append(wav); self.asked.append(answer) }
    ))
    private let wav = URL(filePath: "/nonexistent/a.wav")

    init() {
        pasteboard.clearContents()
        pasteboard.setString("eski", forType: .string)
    }

    deinit {
        wavs.forEach { try? FileManager.default.removeItem(at: $0) }
        pasteboard.releaseGlobally()
        NSPasteboard(name: handover.name).releaseGlobally()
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
        for change in [{ $0.isTurnedOn = false }] as [(inout LiveConditions) -> Void] {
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
        #expect(pasted == ["metin "])
        #expect(text.value.isEmpty)
    }

    /// The recording before is still being transcribed: this one is typed live as soon as that is over.
    @Test func recordingThatBeginsWhileTheModelIsBusyIsTypedLiveAfterwards() async throws {
        conditions.isModelFree = false
        live.recordingStarted()
        audio.count = 32_000
        try await Task.sleep(for: .milliseconds(150))
        #expect(asked.isEmpty)
        conditions.isModelFree = true
        await speak("bir iki")
        #expect(await eventually { self.text.value == "bir iki" })
        end(with: "Bir iki.")
        #expect(await eventually { self.text.value == "Bir iki. " })
        #expect(pasted.isEmpty)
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
        #expect(await eventually { self.problems == [Text.typingInterrupted()] })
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

    // MARK: For the journal

    private func events(_ journal: DictationJournal) throws -> [[String: Any]] {
        try journal.lines().map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
    }

    /// Everything of the dictation, and nothing else that is on the screen.
    @Test func journalTellsTheDictationButNotTheScreen() async throws {
        text.isScreenReadable = true
        text.press(.text("SECRET of the user "))
        var closed: DictationJournal?
        let journal = DictationJournal(date: .now, details: [:]) { closed = $0 }
        live.recordingStarted(journal: journal)
        await speak("bir iki")
        #expect(await eventually { self.text.value.hasSuffix("bir iki") })
        live.expectText(of: wav, for: live.recordingEnded(), journal: journal)
        live.textArrived("Bir iki üç.", of: wav) { live.insert("Bir iki üç.") }
        #expect(await eventually { closed != nil })
        let events = try events(journal), names = events.compactMap { $0["event"] as? String }
        #expect(names.first == "start" && names.last == "result")
        for name in ["target", "guess", "type", "delete", "final", "typing-ended"] { #expect(names.contains(name), "\(name)") }
        #expect(events.last?["result"] as? String == "completed")
        let target = try #require(events.first { $0["event"] as? String == "target" })
        #expect(target["kind"] as? String == "terminal" && target["app"] as? String == "com.example.terminal")
        let guess = try #require(events.first { $0["event"] as? String == "guess" })
        #expect(guess["text"] as? String == "bir iki" && guess["from"] as? Double == 0 && (guess["to"] as? Double ?? 0) > 0)
        let all = try journal.lines().map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(!all.contains("SECRET") && !all.contains("user"))
        // What was typed and deleted gives the text again.
        var typed = ""
        for event in events {
            if event["event"] as? String == "type" { typed += event["text"] as? String ?? "" }
            if event["event"] as? String == "delete" { typed.removeLast(event["count"] as? Int ?? 0) }
        }
        #expect(typed == "Bir iki üç. ")
    }

    @Test func journalIsClosedInEveryCase() async throws {
        let cases: [(final: String?, isTurnedOn: Bool, mayPaste: Bool, result: String)] = [
            ("metin", false, true, "pasted"), ("metin", false, false, "clipboard"), ("", false, true, "empty"), (nil, false, true, "not-transcribed"),
        ]
        for one in cases {
            conditions.isTurnedOn = one.isTurnedOn
            var closed: [DictationJournal] = []
            let journal = DictationJournal(date: .now, details: [:]) { closed.append($0) }
            live.recordingStarted(journal: journal)
            live.expectText(of: wav, for: live.recordingEnded(), mayPaste: one.mayPaste, journal: journal)
            if let final = one.final {
                live.textArrived(final, of: wav) { if !final.isEmpty { live.insert(final) } }
            } else {
                live.forget(wav)
            }
            #expect(closed.count == 1)
            #expect(try events(journal).last?["result"] as? String == one.result)
        }
    }

    @Test func interruptedDictationTellsWhy() async throws {
        var closed: DictationJournal?
        let journal = DictationJournal(date: .now, details: [:]) { closed = $0 }
        live.recordingStarted(journal: journal)
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        text.click()
        live.expectText(of: wav, for: live.recordingEnded(), journal: journal)
        live.textArrived("bir iki", of: wav) { live.insert("bir iki") }
        #expect(await eventually { closed != nil })
        let ended = try #require(try events(journal).last { $0["event"] as? String == "typing-ended" })
        #expect(ended["word"] as? String == "click")
        #expect(try events(journal).last?["result"] as? String == "clipboard")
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
        #expect(await eventually { self.problems == [Text.typingInterrupted()] })
        text.releaseLetters()
        #expect(text.value == "me" && pasted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "Merhaba.")
    }

    /// The user's Mac, 2026-12-25: a short press, a dictation 0.8 s later and another one 0.3 s after
    /// it. In both the final text has another word more than 80 characters back.
    /// With `isMisleading`, it has another text altogether: the guesses were in the wrong language.
    @Test(arguments: [false, true], [false, true])
    func dictationsInARowAreCompletedInPlace(isHandsFree: Bool, isMisleading: Bool) async {
        text.isScreenReadable = true
        inserter.onProblem = { self.problems.append($0) }
        var machine = HotkeyStateMachine(), final = "", actions: [HotkeyAction] = []
        func send(_ kind: ShortcutFilter.Kind, fn: Bool = true, isRepeat: Bool = false, at time: Double) {
            let event: HotkeyEvent? = switch text.press(kind, 46, fn ? .maskSecondaryFn : [], isRepeat: isRepeat) {
            case .pressed: .pressed(at: time)
            case .released: .released(at: time)
            case .modifierReleased: .modifierReleased(at: time)
            default: nil
            }
            perform(event.map { machine.handle($0) } ?? [])
        }
        func perform(_ new: [HotkeyAction]) {
            for action in new {
                actions.append(action)
                switch action {
                case .start:
                    audio.count = 0
                    live.recordingStarted()
                case .cancel: _ = live.recordingEnded()
                case .finish: end(with: final)
                default: break
                }
            }
        }
        send(.keyDown, at: 0)
        send(.keyUp, at: 0.1)
        perform(machine.handle(.tick(at: 0.46)))
        #expect(actions == [.start, .cancel])

        let rest = (10..<22).map { "sözcük\($0)" }.joined(separator: " ")
        var expected = ""
        for start in [1.2, 15.0] {
            send(.keyDown, at: start)
            if isHandsFree {
                send(.modifiers, fn: false, at: start + 0.1)
                send(.keyUp, fn: false, at: start + 0.12)
                send(.modifiers, at: start + 0.2)
                send(.keyDown, at: start + 0.25)
                send(.keyUp, at: start + 0.35)
            } else {
                for index in 0..<20 { send(.keyDown, isRepeat: true, at: start + 0.5 + Double(index) / 30) }
            }
            let old = isMisleading ? "Now this video is done by the test and then the journal of the document, the document and the changes, sözcük21" : "Neko'nun " + rest
            await speak(old)
            #expect(await eventually { self.text.value.hasSuffix("sözcük21") })
            final = "Reponun " + rest + " bitti."
            if isHandsFree {
                send(.keyDown, at: start + 10)
                send(.keyUp, at: start + 10.1)
            } else {
                // fn first, as it often goes.
                send(.modifiers, fn: false, at: start + 10)
                send(.keyDown, fn: false, isRepeat: true, at: start + 10.03)
                send(.keyUp, fn: false, at: start + 10.1)
            }
            expected += (isMisleading ? "Reponun " : "Neko'nun ") + rest + " bitti. "
            #expect(await eventually { self.text.value == expected && !self.live.isActive })
        }
        #expect(actions.filter { $0 == .finish }.count == 2)
        #expect(problems.isEmpty && pasted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "eski")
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

    /// With the other setting, the clipboard stays as it is in each of these cases.
    @Test func textThatIsNotCompletedWaitsInTheApp() async throws {
        unfinished = .waits
        inserter.onProblem = { self.problems.append($0) }
        inserter.onWaiting = { self.problems.append($0) }
        var closed: DictationJournal?
        let journal = DictationJournal(date: .now, details: [:]) { closed = $0 }
        #expect(live.phase == .none)
        live.recordingStarted(journal: journal)
        #expect(live.phase == .speaking)
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        text.click()
        live.expectText(of: wav, for: live.recordingEnded(), journal: journal)
        #expect(live.phase == .ending)
        live.textArrived("bir iki", of: wav) { live.insert("bir iki") }
        #expect(await eventually { self.problems == [TextInserter.Reason.interrupted.whileWaiting(for: "fn+V")] })
        #expect(await eventually { closed != nil })
        #expect(live.phase == .none)
        #expect(try events(journal).last?["result"] as? String == "waiting")
        #expect(inserter.waitingText.text == "bir iki")
        // Nobody ended this one.
        conditions.isTurnedOn = false
        end(with: "üç", mayPaste: false)
        #expect(await eventually { self.problems.last == TextInserter.Reason.notInserted.whileWaiting(for: "fn+V") })
        #expect(inserter.waitingText.text == "bir iki üç")
        #expect(pasted.isEmpty && pasteboard.string(forType: .string) == "eski")
    }

    @Test func quittingHandsTheTextToTheNextRun() async {
        unfinished = .waits
        live.recordingStarted()
        await speak("bir")
        #expect(await eventually { self.text.value == "bir" })
        end(with: "bir iki")
        live.quit()
        #expect(pasteboard.string(forType: .string) == "eski")
        let next = WaitingText(handover: handover)
        #expect(next.takeOver() && next.text == "bir iki")
    }

    @Test func quittingWithoutAFinalTextLeavesTheClipboardAlone() async {
        live.recordingStarted()
        await speak("bir")
        live.quit()
        #expect(pasteboard.string(forType: .string) == "eski")
    }
}

import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

private final class FakeCapture: MicrophoneCapturing {
    let device: InputDevice
    var isRunning = false
    var onSamples: ([Float]) -> Void = { _ in }

    init(_ device: InputDevice) { self.device = device }

    func start() { isRunning = true }
    func stop() { isRunning = false }
}

private final class FakeOverlay: OverlayPresenting {
    var onStartup: (StartupPhase) -> Void = { _ in }
    var landingSite: () -> LandingSite? = { nil }
    var calls: [String] = []
    func playStartup() {}
    func finishStartup() {}
    func show() { calls.append("show") }
    func think() { calls.append("think") }
    func shakeEmpty() { calls.append("shake") }
    func give(_ sign: GlobeSign) { calls.append("\(sign)") }
    func hide() { calls.append("hide") }
    func tellWaiting(shortcut: String?) {}
    func stopTelling() {}
    func update(_ features: AudioFeatures) {}
}

/// Preferences in memory; those of this Mac are neither read nor changed.
private final class Preferences {
    var values: [String: CFTypeRef] = [:]
    var store: TrialMode.Store {
        .init(read: { self.values[$0 as String] }, write: { self.values[$0 as String] = $1 })
    }
}

@Suite struct TrialModeTests {
    private let preferences = Preferences()
    private var mode: TrialMode { TrialMode(store: preferences.store, ask: { _ in Issue.record("asked") }) }

    @Test func needsTheAgreementOnce() {
        #expect(!mode.isOn && mode.needsAgreement)
        #expect(!mode.turnOn() && preferences.values.isEmpty)
        mode.agree()
        #expect(!mode.isOn && !mode.needsAgreement)
        #expect(mode.turnOn() && mode.isOn)
        #expect(KeepRecordingsSetting.isOn(preferences.values["KeepRecordings"]))
        // Removed, as `defaults delete` does.
        #expect(mode.turnOff() && preferences.values["KeepRecordings"] == nil)
        #expect(!mode.needsAgreement && mode.turnOn())
    }

    @Test func switchedOnByHandIsTheSameSwitch() {
        preferences.values["KeepRecordings"] = kCFBooleanTrue
        #expect(mode.isOn && !mode.needsAgreement && mode.turnOn())
        #expect(mode.turnOff() && !mode.isOn)
        #expect(mode.needsAgreement)
    }

    @Test func onlyARealTrueCounts() {
        preferences.values = ["KeepRecordings": "YES" as CFString, "TrialModeAgreed": 1 as NSNumber]
        #expect(!mode.isOn && mode.needsAgreement && !mode.turnOn())
    }

    @MainActor @Test func theQuestionHasTwoAnswers() {
        _ = NSApplication.shared
        let alert = TrialQuestion.makeAlert()
        #expect(alert.buttons.map(\.title) == [Text.trialAgree(), Text.trialCancel()])
        #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
        #expect(alert.informativeText.contains("500 MB"))
    }
}

/// With fake captures: the microphone is never opened.
@MainActor
@Suite(.serialized)
final class TrialListenerTests {
    private var captures: [FakeCapture] = []
    private let overlay = FakeOverlay()
    private let preferences = Preferences()
    private var isAllowed = true
    private var isReady = true
    private var hasMicrophone = true
    private var wakeUps: [() -> Void] = []
    private var files: [URL] = []
    private var languages: [String?] = []
    private var answers: [(Result<String, Error>) -> Void] = []
    private var questions: [(Bool) -> Void] = []

    private let speech = (0..<16_000).map { $0 % 2 == 0 ? Float(0.1) : -0.1 }
    private let pause = [Float](repeating: 0, count: 18_000)

    private func makeListener(_ limits: TrialListener.Limits = .init()) -> TrialListener {
        TrialListener(
            mode: TrialMode(store: preferences.store, ask: { self.questions.append($0) }), limits: limits,
            surroundings: .init(
                isAllowed: { self.isAllowed },
                makeRecorder: {
                    AudioRecorder(system: .init(
                        currentDevice: { self.hasMicrophone ? InputDevice(id: 1, sampleRate: 48_000) : nil },
                        makeCapture: {
                            let capture = FakeCapture($0)
                            self.captures.append(capture)
                            return capture
                        }
                    ))
                },
                isReady: { self.isReady }, whenReady: { self.wakeUps.append($0) },
                transcribe: {
                    self.files.append($0)
                    self.languages.append($1)
                    self.answers.append($2)
                },
                overlay: { self.overlay }
            )
        )
    }

    private var filesLeft: Bool { files.contains { FileManager.default.fileExists(atPath: $0.path) } }
    private var isOn: Bool { KeepRecordingsSetting.isOn(preferences.values["KeepRecordings"]) }

    /// Speaks into a new listening and waits for the request.
    private func say(to listener: TrialListener) async {
        let before = answers.count
        listener.press()
        captures.last?.onSamples(speech + pause)
        #expect(await eventually { answers.count > before })
    }

    @Test func thePhraseSwitchesOnAndOff() async {
        preferences.values["TrialModeAgreed"] = kCFBooleanTrue
        let listener = makeListener()
        await say(to: listener)
        #expect(captures.allSatisfy { !$0.isRunning } && filesLeft)
        answers[0](.success("Open sesame."))
        #expect(isOn && !filesLeft && !listener.isActive)
        #expect(overlay.calls == ["show", "think", "opened", "hide"])
        overlay.calls = []
        await say(to: listener)
        answers[1](.success("Kapan susam kapan"))
        #expect(!isOn && !filesLeft && questions.isEmpty)
        #expect(overlay.calls == ["show", "think", "closed", "hide"])
    }

    @Test func anythingElseShakes() async {
        let listener = makeListener()
        for answer in ["Open the door", ""] {
            overlay.calls = []
            languages = []
            await say(to: listener)
            for _ in 0..<3 {
                #expect(filesLeft && listener.isActive)
                answers.last?(.success(answer))
            }
            #expect(languages == [nil, "tr", "en"] && Set(files.suffix(3)).count == 1)
            #expect(overlay.calls == ["show", "think", "shake", "hide"])
            #expect(preferences.values.isEmpty && !filesLeft && !listener.isActive)
        }
    }

    /// A Turkish phrase that was taken for English, and the other way round.
    @Test(arguments: [("Kapan susam kapan", 2), ("Close sesame", 3)])
    func asksAgainInEachLanguage(phrase: String, questions: Int) async {
        preferences.values["KeepRecordings"] = kCFBooleanTrue
        let listener = makeListener()
        await say(to: listener)
        for _ in 1..<questions { answers.last?(.success("How are you?")) }
        #expect(isOn && answers.count == questions)
        answers.last?(.success(phrase))
        // No question more than needed.
        #expect(!isOn && !filesLeft && !listener.isActive && answers.count == questions)
        #expect(overlay.calls == ["show", "think", "closed", "hide"])
    }

    /// The model has gone to rest or has crashed, before the first answer or between two questions.
    @Test(arguments: [0, 1, 2]) func endsIfTheModelIsGone(after questions: Int) async {
        let listener = makeListener()
        await say(to: listener)
        for _ in 0..<questions { answers.last?(.success("How are you?")) }
        answers.last?(.failure(TranscriptionError.interrupted))
        #expect(answers.count == questions + 1 && !filesLeft && !listener.isActive && preferences.values.isEmpty)
        #expect(overlay.calls == ["show", "think", "shake", "hide"])
    }

    @Test func aDictationEndsTheQuestions() async {
        preferences.values["TrialModeAgreed"] = kCFBooleanTrue
        let listener = makeListener()
        await say(to: listener)
        answers[0](.success("How are you?"))
        listener.cancel()
        overlay.calls = []
        answers[1](.success("Kapan"))
        #expect(answers.count == 2 && !filesLeft && overlay.calls.isEmpty && !isOn)
    }

    @Test func theFirstTimeAsks() async {
        let listener = makeListener()
        await say(to: listener)
        answers[0](.success("Açıl susam açıl"))
        #expect(questions.count == 1 && !isOn && !listener.isActive)
        #expect(overlay.calls == ["show", "think", "hide"])
        // Not a second question meanwhile.
        listener.press()
        #expect(captures.count == 1)
        questions[0](false)
        #expect(preferences.values.isEmpty)
        #expect(overlay.calls == ["show", "think", "hide"])

        overlay.calls = []
        await say(to: listener)
        answers[1](.success("Açıl susam açıl"))
        questions[1](true)
        #expect(isOn)
        #expect(overlay.calls == ["show", "think", "hide", "show", "opened", "hide"])
    }

    /// The globe of a dictation that goes on during the question is left alone.
    @Test func agreeingDuringADictationShowsNothing() async {
        let listener = makeListener()
        await say(to: listener)
        answers[0](.success("Open sesame"))
        isAllowed = false
        overlay.calls = []
        questions[0](true)
        #expect(isOn && overlay.calls.isEmpty)
    }

    @Test func aSecondPressEndsItEarly() {
        let listener = makeListener()
        listener.press()
        captures[0].onSamples(speech)
        listener.press()
        #expect(!captures[0].isRunning && answers.count == 1)
        // A third one does nothing.
        listener.press()
        #expect(captures.count == 1 && answers.count == 1)
        answers[0](.failure(TranscriptionError.failed))
    }

    @Test func silenceIsNotTranscribed() async {
        let listener = makeListener(.init(recording: 0.3))
        listener.press()
        #expect(await eventually { !listener.isActive })
        #expect(answers.isEmpty && overlay.calls == ["show", "think", "shake", "hide"])
        #expect(!captures[0].isRunning)
    }

    @Test func endlessSpeechIsCutOff() async {
        let listener = makeListener()
        listener.press()
        captures[0].onSamples((0..<6).flatMap { _ in speech })
        #expect(await eventually(timeout: 2) { answers.count == 1 })
        answers[0](.failure(TranscriptionError.failed))
    }

    @Test func doesNotStartWhenNotAllowed() {
        isAllowed = false
        let listener = makeListener()
        listener.press()
        #expect(!listener.isActive && captures.isEmpty && overlay.calls.isEmpty)
    }

    @Test func withoutAMicrophoneTheGlobeShakes() {
        hasMicrophone = false
        let listener = makeListener()
        listener.press()
        #expect(!listener.isActive && overlay.calls == ["show", "think", "shake", "hide"])
    }

    @Test func aDictationCancelsTheListening() async {
        let listener = makeListener()
        listener.press()
        captures[0].onSamples(speech + pause)
        listener.cancel()
        #expect(!captures[0].isRunning && !listener.isActive && overlay.calls == ["show", "hide"])
        try? await Task.sleep(for: .milliseconds(300))
        #expect(answers.isEmpty && overlay.calls == ["show", "hide"])
        listener.cancel()
        #expect(overlay.calls == ["show", "hide"])
    }

    /// The answer that comes after the dictation has begun changes nothing, but its file goes.
    @Test func aLateAnswerDoesNothing() async {
        preferences.values["TrialModeAgreed"] = kCFBooleanTrue
        let listener = makeListener()
        await say(to: listener)
        listener.cancel()
        overlay.calls = []
        answers[0](.success("Open sesame"))
        #expect(!isOn && !filesLeft && overlay.calls.isEmpty)
    }

    @Test func aRestingModelIsWokenAndWaitedFor() async {
        preferences.values["TrialModeAgreed"] = kCFBooleanTrue
        isReady = false
        let listener = makeListener()
        listener.press()
        #expect(wakeUps.count == 1)
        captures[0].onSamples(speech + pause)
        #expect(await eventually { wakeUps.count == 2 })
        #expect(answers.isEmpty && listener.isActive)
        isReady = true
        wakeUps.forEach { $0() }
        wakeUps.forEach { $0() }
        #expect(answers.count == 1)
        answers[0](.success("Open sesame"))
        #expect(isOn)
    }

    @Test func aModelThatNeverWakesIsGivenUp() async {
        isReady = false
        let listener = makeListener(.init(answer: 0.2))
        listener.press()
        captures[0].onSamples(speech)
        listener.press()
        #expect(await eventually { !listener.isActive })
        #expect(overlay.calls == ["show", "think", "shake", "hide"])
        wakeUps.forEach { $0() }
        #expect(answers.isEmpty)
    }
}

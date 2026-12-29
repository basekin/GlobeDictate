import Foundation
import GlobeDictateCore

/// Listens once for the magic phrase that switches the trial mode. This is no dictation: what is said
/// is not typed, copied, kept or logged. Main thread only.
final class TrialListener {
    /// What it needs from the rest of the app. Called on the main thread.
    struct Surroundings {
        /// The app is ready, the microphone may be used, and there is no dictation.
        var isAllowed: () -> Bool
        /// A recorder of its own, so that nothing takes this for a dictation.
        var makeRecorder: () -> AudioRecorder = { AudioRecorder() }
        /// The model can be used right now.
        var isReady: () -> Bool
        /// Wakes the model if it rests, and calls back once it can be used. May be called again before that.
        var whenReady: (@escaping () -> Void) -> Void
        /// Calls back exactly once. A dictation that comes in between must not have to wait for it.
        /// `language` is a hint, nil if there is none.
        var transcribe: (URL, _ language: String?, @escaping (Result<String, Error>) -> Void) -> Void
        var overlay: () -> OverlayPresenting
    }

    struct Limits {
        /// Of sound, in seconds.
        var listening = 5.0
        /// The same with the time a microphone takes to start, or if it delivers nothing.
        var recording = 6.5
        /// For the model to wake up and answer.
        var answer = 30.0
    }

    private enum Phase {
        case idle, listening
        /// For the model, with the sound still in memory.
        case waiting
        case transcribing
        /// The user is asked for the agreement.
        case asking
    }

    private static let checkInterval = 0.1
    /// A phrase is so short that its language is often mistaken, and then it becomes something else.
    /// So the same sound is asked about once more in each language, until it is a phrase.
    private static let languages = [nil, "tr", "en"]

    private let surroundings: Surroundings
    private let mode: TrialMode
    private let limits: Limits
    private var recorder: AudioRecorder?
    private var phase = Phase.idle
    /// Changes with every listening and when one is cancelled, so that a late answer does nothing.
    private var run = 0

    /// From the press until the phrase is known. The microphone may be on.
    var isActive: Bool { phase != .idle && phase != .asking }
    var isListening: Bool { phase == .listening }

    init(mode: TrialMode = TrialMode(), limits: Limits = Limits(), surroundings: Surroundings) {
        self.mode = mode
        self.limits = limits
        self.surroundings = surroundings
    }

    /// The hidden shortcut: begins to listen, or ends it early.
    func press() {
        switch phase {
        case .idle: listen()
        case .listening: finish()
        case .waiting, .transcribing, .asking: break
        }
    }

    /// Ends it without a result, for a dictation or because the user has left.
    func cancel() {
        guard isActive else { return }
        recorder?.discard()
        recorder = nil
        end()
        surroundings.overlay().hide()
    }

    // MARK: - Steps

    private func listen() {
        guard surroundings.isAllowed() else { return }
        run += 1
        let recorder = surroundings.makeRecorder()
        recorder.onFeatures = { [weak self] in self?.surroundings.overlay().update($0) }
        recorder.onLost = { [weak self] _ in self?.finish() }
        do {
            try recorder.start()
        } catch {
            surroundings.overlay().show()
            surroundings.overlay().think()
            refuse()
            return
        }
        self.recorder = recorder
        phase = .listening
        surroundings.overlay().show()
        // It wakes up while the user speaks.
        if !surroundings.isReady() { surroundings.whenReady {} }
        watch(until: .now() + limits.recording)
    }

    private func watch(until deadline: DispatchTime) {
        after(Self.checkInterval) { [weak self] in
            guard let self, phase == .listening else { return }
            let samples = recorder?.audio?.samples(from: 0) ?? []
            let isOver = Double(samples.count) >= limits.listening * 16_000 || .now() >= deadline
            if isOver || PhraseEnd.isReached(in: samples) { finish() } else { watch(until: deadline) }
        }
    }

    private func finish() {
        guard phase == .listening, let recorder else { return }
        phase = .waiting
        let samples = recorder.stop()
        self.recorder = nil
        surroundings.overlay().think()
        guard !isSilentThroughout(samples) else {
            refuse()
            return
        }
        after(limits.answer) { [weak self] in
            if self?.isActive == true { self?.refuse() }
        }
        if surroundings.isReady() {
            transcribe(samples)
        } else {
            surroundings.whenReady(ifCurrent { $0.transcribe(samples) })
        }
    }

    private func transcribe(_ samples: [Float]) {
        guard phase == .waiting else { return }
        phase = .transcribing
        guard let wav = try? TemporaryRecordings.write(samples) else {
            refuse()
            return
        }
        ask(about: wav, in: Self.languages[...])
    }

    /// Deletes the file after the last question.
    private func ask(about wav: URL, in languages: ArraySlice<String?>) {
        let asked = run
        surroundings.transcribe(wav, languages.first ?? nil) { [weak self] result in
            guard let self, run == asked, phase == .transcribing else { return TemporaryRecordings.delete(wav) }
            let text = try? result.get()
            let phrase = text.flatMap(MagicPhrase.init), left = languages.dropFirst()
            // Without an answer the model is gone, and another question would be no better.
            if phrase == nil, text != nil, !left.isEmpty { return ask(about: wav, in: left) }
            TemporaryRecordings.delete(wav)
            heard(phrase)
        }
    }

    private func heard(_ phrase: MagicPhrase?) {
        switch phrase {
        case .open where mode.needsAgreement: askForAgreement()
        case .open: answer(mode.turnOn(), with: .opened)
        case .close: answer(mode.turnOff(), with: .closed)
        case nil: refuse()
        }
    }

    private func askForAgreement() {
        phase = .asking
        surroundings.overlay().hide()
        mode.ask { [weak self] isAgreed in
            guard let self else { return }
            end()
            guard isAgreed else { return }
            mode.agree()
            let isOn = mode.turnOn()
            // Dictation goes on during the question, and its globe is left alone.
            guard surroundings.isAllowed() else { return }
            surroundings.overlay().show()
            answer(isOn, with: .opened)
        }
    }

    private func answer(_ hasChanged: Bool, with sign: GlobeSign) {
        guard hasChanged else {
            surroundings.overlay().think()
            refuse()
            return
        }
        end()
        surroundings.overlay().give(sign)
        surroundings.overlay().hide()
    }

    private func refuse() {
        end()
        surroundings.overlay().shakeEmpty()
        surroundings.overlay().hide()
    }

    private func end() {
        phase = .idle
        run += 1
    }

    // MARK: - Later

    private func after(_ delay: TimeInterval, _ step: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: ifCurrent { _ in step() })
    }

    /// `step`, unless this listening is over by then.
    private func ifCurrent(_ step: @escaping (TrialListener) -> Void) -> () -> Void {
        let current = run
        return { [weak self] in
            if let self, run == current { step(self) }
        }
    }
}

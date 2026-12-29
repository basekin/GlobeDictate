import Foundation
import GlobeDictateCore
import os

/// Shows the text of one recording while it is still going on: asks for guesses at the audio so
/// far and has their text typed along with the speech. Used on the main thread; the audio is handled elsewhere.
final class LiveDictation {
    /// What it needs from the rest of the app. Called on the main thread.
    struct Surroundings {
        /// The model is free for this recording.
        var canGuess: () -> Bool
        var guess: (URL, _ language: String?, @escaping (Result<Guess, Error>) -> Void) -> Void
        /// Works ahead for the final text; see `SidecarTranscriber.prepare`.
        var prepare: (URL, _ position: Int, @escaping (Result<PreparedText, Error>) -> Void) -> Void = { $2(.success(PreparedText(end: $1))) }
        /// Typing may begin now. Not asked again once it has.
        var canBegin: () -> Bool
        /// Mistakes far back are corrected in the pauses, with the text that `prepare` settles. Asked once.
        var correctsWhileSpeaking: () -> Bool = { CorrectionTime.selected == .whileSpeaking }
    }

    /// The audio of the current segment. On its queue only.
    private struct Hearing {
        var schedule = PartialSchedule()
        var segment: [Float] = []
        var segmentStart = 0
        var isAsking = false
        /// Up to where the final text is prepared, and what has to be heard before the next try.
        var isPreparing = false
        var prepared = 0
        var nextPreparation = LiveDictation.preparation

        mutating func hear(_ samples: [Float]) {
            schedule.hear(samples)
            segment += samples
        }

        mutating func forgetTheSettled() {
            segment.removeFirst(schedule.start - segmentStart)
            segmentStart = schedule.start
        }
    }

    private static let checkInterval = 0.05
    /// Letters are spread over at least this time, however quick the guesses are.
    private static let shortestFlow = 0.1

    /// A piece of the final text has some 20 s, and ends for certain once some more was heard. Asking
    /// later leaves more of the end of a dictation uncorrected; asking earlier only costs the model time.
    private static let preparation = 28 * 16_000
    private static let preparationRetry = 5 * 16_000

    /// For the silence before the end of a settled piece: blocks of 50 ms, measured against the last 10 s.
    private static let block = 800
    private static let loudnessSpan = 10 * 16_000
    private static let silence: Float = 0.004
    private static let quietPart: Float = 0.15
    private static let onsetBlocks = 2
    private static let fewestQuietBlocks = 4
    private static let longestSilence = 2 * 16_000

    private let surroundings: Surroundings
    private let typer: LiveTyper
    private let audio: RecordedAudio
    private let journal: DictationJournal?
    private let queue = DispatchQueue(label: "local.globedictate.guesses", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let isOver = OSAllocatedUnfairLock(initialState: false)
    private var hearing = Hearing()

    private var transcript = LiveTranscript()
    private var language = SteadyLanguage()
    private var hasBegun = false
    private let correctsWhileSpeaking: Bool
    /// As the last guess had it.
    private var isInPause = false

    init(audio: RecordedAudio, typer: LiveTyper, journal: DictationJournal? = nil, surroundings: Surroundings) {
        self.journal = journal
        typer.journal = journal
        correctsWhileSpeaking = surroundings.correctsWhileSpeaking()
        typer.correctsWhileSpeaking = correctsWhileSpeaking
        self.audio = audio
        self.typer = typer
        self.surroundings = surroundings
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.checkInterval, repeating: Self.checkInterval)
        timer.setEventHandler { [weak self] in self?.askIfDue() }
        timer.activate()
    }

    deinit {
        timer.cancel()
    }

    /// The recording is over or lost: no more guesses. Letters on their way are typed at once.
    func stopGuessing() {
        let wasOver = isOver.withLock { isOver in
            defer { isOver = true }
            return isOver
        }
        timer.cancel()
        if !wasOver { typer.hurry() }
    }

    /// Replaces the guesses with the text of the whole recording.
    func finish(with text: String, completion: @escaping (LiveTyper.Result) -> Void) {
        stopGuessing()
        typer.finish(with: text, completion: completion)
    }

    /// Not one more key. For quitting.
    func halt() {
        typer.halt()
        stopGuessing()
    }

    /// On the queue.
    private func askIfDue() {
        guard !isOver.withLock({ $0 }), !hearing.isAsking else { return }
        hearing.hear(audio.samples(from: hearing.schedule.heard))
        let request = hearing.schedule.next()
        hearing.forgetTheSettled()
        guard let request else { return }
        hearing.isAsking = true
        let wav = try? TemporaryRecordings.write(Array(hearing.segment[..<request.samples.count]))
        DispatchQueue.main.async { [weak self] in
            guard let self, let wav, !isOver.withLock({ $0 }), surroundings.canGuess() else {
                // If the recording is over, the final text must not wait for this.
                wav.map(TemporaryRecordings.delete)
                self?.answered(request, nil, cost: 0)
                return
            }
            let sent = ContinuousClock.now
            surroundings.guess(wav, language.hint) { [weak self] result in
                TemporaryRecordings.delete(wav)
                // A failed guess is no lost dictation: the final text covers all of the audio.
                self?.answered(request, try? result.get(), cost: (ContinuousClock.now - sent) / .seconds(1))
            }
        }
    }

    private func answered(_ request: PartialSchedule.Request, _ guess: Guess?, cost: TimeInterval) {
        queue.async { [self] in
            hearing.schedule.answered(request, text: guess?.text ?? "", cost: cost)
            hearing.isAsking = false
            let isSettled = hearing.schedule.start == request.samples.upperBound
            hearing.forgetTheSettled()
            DispatchQueue.main.async { self.show(request, guess, isSettled: isSettled, next: cost) }
            prepareIfDue()
            // Speech that came in the meantime need not wait for the timer.
            askIfDue()
        }
    }

    /// On the queue. The guesses go on meanwhile, and the server answers them first.
    private func prepareIfDue() {
        guard !hearing.isPreparing, hearing.schedule.heard >= hearing.nextPreparation else { return }
        let position = hearing.prepared
        let samples = audio.samples(from: position)
        hearing.isPreparing = true
        let wav = try? TemporaryRecordings.write(samples)
        DispatchQueue.main.async { [weak self] in
            guard let self, let wav, !isOver.withLock({ $0 }), surroundings.canGuess() else {
                wav.map(TemporaryRecordings.delete)
                self?.prepared(upTo: position)
                return
            }
            let sent = ContinuousClock.now
            surroundings.prepare(wav, position) { [weak self] result in
                TemporaryRecordings.delete(wav)
                // Without it the final text only takes longer.
                let answer = (try? result.get()) ?? PreparedText(end: position)
                self?.journal?.add("preparation", [
                    "from": Double(position) / 16_000, "to": Double(position + samples.count) / 16_000,
                    "end": Double(answer.end) / 16_000, "cost": (ContinuousClock.now - sent) / .seconds(1),
                    "settled-letters": answer.text?.count ?? -1,
                ])
                self?.prepared(answer, from: position)
            }
        }
    }

    /// 0 after a restart of the server, which then needs the recording from its beginning.
    private func prepared(upTo position: Int) {
        queue.async { [self] in
            let isLater = position > hearing.prepared
            hearing.prepared = position
            hearing.nextPreparation = isLater ? position + Self.preparation : hearing.schedule.heard + Self.preparationRetry
            hearing.isPreparing = false
        }
    }

    private func prepared(_ answer: PreparedText, from position: Int) {
        prepared(upTo: answer.end)
        guard correctsWhileSpeaking else { return }
        queue.async { [self] in
            let quietFrom = answer.end > position && answer.text != nil ? silence(before: answer.end) : nil
            DispatchQueue.main.async { self.correct(with: answer, from: position, quietFrom: quietFrom) }
        }
    }

    /// On the queue. Where the silence begins that lasts until `end`, or nearly; nil if somebody speaks there.
    private func silence(before end: Int) -> Int? {
        let start = max(0, end - Self.loudnessSpan)
        let samples = audio.samples(from: start).prefix(end - start)
        let powers = stride(from: 0, to: samples.count - Self.block + 1, by: Self.block).map { first in
            samples[first..<first + Self.block].reduce(0) { $0 + $1 * $1 } / Float(Self.block)
        }
        // As in `PartialSchedule`: quiet compared with the loudest moment. The piece that follows begins
        // with its first sound, which the last blocks may hold.
        let level = max(Self.silence, (powers.max() ?? 0).squareRoot() * Self.quietPart)
        let last = powers.count - Self.onsetBlocks
        guard last > 0 else { return nil }
        let quiet = powers[..<last].reversed().prefix(Self.longestSilence / Self.block).prefix { $0 < level * level }.count
        return quiet >= Self.fewestQuietBlocks ? start + (last - quiet) * Self.block : nil
    }

    /// On the main thread: the text that is settled takes the place of the guesses at it.
    private func correct(with answer: PreparedText, from position: Int, quietFrom: Int?) {
        guard correctsWhileSpeaking, !isOver.withLock({ $0 }) else { return }
        guard answer.end > position, let text = answer.text else {
            // A new server knows nothing of the texts before, and its final text need not begin with them.
            if answer.end < position { transcript.doubt() }
            return
        }
        let before = transcript.text
        transcript.fix(text, upTo: answer.end, quietFrom: quietFrom)
        journal?.add("settled", [
            "end": Double(answer.end) / 16_000, "quiet-from": quietFrom.map { Double($0) / 16_000 } ?? -1,
            "corrects": transcript.text != before,
        ])
        // A pause may be over before the next guess comes.
        guard hasBegun, isInPause, transcript.text != before else { return }
        typer.update(to: transcript.text, within: Self.shortestFlow, inPause: true, quiet: Self.shortestFlow)
    }

    /// `next`: when the next guess is expected.
    private func show(_ request: PartialSchedule.Request, _ guess: Guess?, isSettled: Bool, next: TimeInterval) {
        note(request, guess, isSettled: isSettled, cost: next)
        guard !isOver.withLock({ $0 }) else { return }
        if let guess, !guess.text.isEmpty, let spoken = guess.language {
            language.heard(spoken, isClear: guess.isClear)
        }
        switch request.purpose {
        case .guess(let inPause):
            isInPause = inPause
            transcript.add(guess?.text ?? "", inPause: inPause)
            if let journal, let held = transcript.held { journal.held(held.reason.rawValue, behind: held.behind) }
        case .settle(let atPause):
            if isSettled { transcript.settle(guess?.text ?? "", atPause: atPause, at: request.samples.upperBound) }
        }
        guard hasBegun || surroundings.canBegin(), !transcript.text.isEmpty else { return }
        hasBegun = true
        typer.update(
            to: transcript.text, within: max(next, Self.shortestFlow), inPause: isInPause && request.isGuess,
            quiet: Double(request.quiet) / 16_000
        )
    }

    /// `to`, `from` and `cost` in seconds. A cut ends a segment there; without `accepted` it is asked again.
    private func note(_ request: PartialSchedule.Request, _ guess: Guess?, isSettled: Bool, cost: TimeInterval) {
        guard let journal else { return }
        let from = Double(request.samples.lowerBound) / 16_000, to = Double(request.samples.upperBound) / 16_000
        guard guess?.text != PartialSchedule.nobodySpeaks else { return journal.nobodySpoke(from: from, to: to) }
        var fields: [String: Any] = ["from": from, "to": to, "cost": cost]
        if let guess { fields["text"] = guess.text }
        if let language = guess?.language { fields["language"] = language }
        switch request.purpose {
        case .guess(let inPause):
            fields["in-pause"] = inPause
            journal.add("guess", fields)
        case .settle(let atPause):
            fields["at-pause"] = atPause
            fields["accepted"] = isSettled
            journal.add("cut", fields)
        }
    }
}

/// The user's choice in the menu.
enum LiveTypingSetting {
    private static let defaultsKey = "liveTyping"

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

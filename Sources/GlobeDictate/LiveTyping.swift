import Foundation
import GlobeDictateCore

/// Decides for each recording whether its text is typed live, completed or pasted. Main thread only.
final class LiveTyping {
    /// What it needs from the rest of the app; replaced in tests.
    struct Surroundings {
        /// `isEarlierTextDone` is filled in here.
        var conditions: () -> LiveConditions?
        var audio: () -> RecordedAudio?
        var makeTyper: () -> LiveTyper
        var guess: (URL, _ language: String?, @escaping (Result<Guess, Error>) -> Void) -> Void
        var prepare: (URL, _ position: Int, @escaping (Result<Int, Error>) -> Void) -> Void = { $2(.success($1)) }
        /// The bundle identifier of the app in front, for the journal.
        var frontApp: () -> String? = { nil }
    }

    static var interrupted: String { Text.typingInterrupted() }

    private struct Finishing {
        let live: LiveDictation
        let text: String
        let journal: DictationJournal?
    }

    private let inserter: TextInserter
    private let surroundings: Surroundings
    private var current: LiveDictation?
    /// Recordings that are over and wait for their final text.
    private var waiting: [URL: LiveDictation] = [:]
    /// Recordings whose text must not be pasted.
    private var clipboardOnly: Set<URL> = []
    private var isNextClipboardOnly = false
    /// Only of dictations that are kept.
    private var journals: [URL: DictationJournal] = [:]
    private var nextJournal: DictationJournal?
    /// The one that the next `insert` belongs to.
    private var next: LiveDictation?
    /// Oldest first.
    private var finishing: [Finishing] = []
    private var afterTyping: (() -> Void)?

    init(inserter: TextInserter, surroundings: Surroundings) {
        self.inserter = inserter
        self.surroundings = surroundings
    }

    /// Keys may be sent at any moment.
    var isActive: Bool { current != nil || !waiting.isEmpty || !finishing.isEmpty }

    /// The same, but not in the first moment of a recording, which is too short for a guess.
    func isActive(_ sinceStart: TimeInterval) -> Bool {
        !waiting.isEmpty || !finishing.isEmpty || current != nil && sinceStart > 0.3
    }

    func recordingStarted(journal: DictationJournal? = nil) {
        // The model may still be busy with the recording before.
        guard conditions?.isTurnedOn == true, let audio = surroundings.audio() else { return }
        current = LiveDictation(audio: audio, typer: surroundings.makeTyper(), journal: journal, surroundings: .init(
            canGuess: { [weak self] in self?.conditions?.allowGuessing == true },
            guess: surroundings.guess,
            prepare: surroundings.prepare,
            canBegin: { [weak self] in self?.conditions?.allowTyping == true }
        ))
    }

    /// Ends the guessing at once; the recorder still has the end of the audio to wait for.
    /// Without a following `expectText` the recording is lost, and what is typed stays.
    func recordingEnded() -> LiveDictation? {
        defer { current = nil }
        current?.stopGuessing()
        return current
    }

    /// `mayPaste`: otherwise a text that was not typed along with the speech is left on the clipboard.
    func expectText(of recording: URL, for live: LiveDictation?, mayPaste: Bool = true, journal: DictationJournal? = nil) {
        waiting[recording] = live
        journals[recording] = journal
        if !mayPaste { clipboardOnly.insert(recording) }
    }

    /// Not one more key for the recordings so far; their texts are left on the clipboard unless they
    /// are complete.
    func halt() {
        current?.halt()
        waiting.values.forEach { $0.halt() }
        finishing.forEach { $0.live.halt() }
    }

    /// No text will come.
    func forget(_ recording: URL) {
        waiting[recording] = nil
        clipboardOnly.remove(recording)
        journals.removeValue(forKey: recording)?.close("not-transcribed")
    }

    /// The final text of a recording is known; `insert` follows, unless it is empty.
    func textArrived(_ text: String, of recording: URL, insert: () -> Void) {
        next = waiting.removeValue(forKey: recording)
        isNextClipboardOnly = clipboardOnly.remove(recording) != nil
        nextJournal = journals.removeValue(forKey: recording)
        nextJournal?.add("final", ["text": text])
        insert()
        // Words that were typed on a guess are taken back.
        if text.isEmpty { if next != nil { self.insert("") } else { nextJournal?.close("empty") } }
        next = nil
        isNextClipboardOnly = false
        nextJournal = nil
    }

    /// Completes the text that was typed so far, or pastes it if there is none.
    func insert(_ text: String) {
        let mayPaste = !isNextClipboardOnly, journal = nextJournal
        guard let live = next else {
            // An earlier text may still be on its way into the app.
            if finishing.isEmpty {
                deliver(text, mayPaste: mayPaste, journal)
            } else {
                LiveTyper.afterCurrentWork { [self] in deliver(text, mayPaste: mayPaste, journal) }
            }
            return
        }
        next = nil
        finishing.append(Finishing(live: live, text: text, journal: journal))
        live.finish(with: text) { [weak self] result in
            guard let self, let index = finishing.firstIndex(where: { $0.live === live }) else { return }
            finishing.remove(at: index)
            switch result {
            case .completed: journal?.close("completed")
            case .neverStarted: deliver(text, mayPaste: mayPaste, journal)
            // Without a text there is nothing to rescue, and the clipboard is the user's.
            case .interrupted:
                if !text.isEmpty { inserter.leaveOnClipboard(text, problem: Self.interrupted) }
                journal?.close(text.isEmpty ? "live-text-kept" : "clipboard")
            }
            if finishing.isEmpty { runAfterTyping() }
        }
    }

    /// "pasted" in the journal means handed over; what the inserter meets is in the log.
    private func deliver(_ text: String, mayPaste: Bool, _ journal: DictationJournal?) {
        journal?.add("target", ["kind": "paste", "app": surroundings.frontApp() ?? "unknown"])
        defer { journal?.close(text.isEmpty ? "empty" : mayPaste ? "pasted" : "clipboard") }
        if mayPaste {
            inserter.insert(text)
        } else if !text.isEmpty {
            Log.insert.notice("not pasted: not-finished-by-user")
            inserter.leaveOnClipboard(text, problem: Text.clipboardPaste())
        }
    }

    /// Runs `action` once the last text is complete in the app, or now if nothing is being typed.
    /// A later call, also with nil, replaces an action that has not run.
    func whenTyped(_ action: (() -> Void)?) {
        afterTyping = action
        if finishing.isEmpty { runAfterTyping() }
    }

    private func runAfterTyping() {
        let action = afterTyping
        afterTyping = nil
        action?()
    }

    /// Stops in the middle of a word if need be. Texts that were not completed are left on the clipboard.
    func quit() {
        current?.halt()
        current = nil
        let texts = finishing.map(\.text).filter { !$0.isEmpty }
        finishing.forEach { $0.live.halt() }
        (finishing.compactMap(\.journal) + journals.values).forEach { $0.close("quit") }
        journals = [:]
        // Their letters may still be on the way, although the final text is not known yet.
        waiting.values.forEach { $0.halt() }
        waiting = [:]
        clipboardOnly = []
        finishing = []
        if !texts.isEmpty { inserter.leaveNow(texts.joined(separator: " ")) }
    }

    private var conditions: LiveConditions? {
        guard var conditions = surroundings.conditions() else { return nil }
        conditions.isEarlierTextDone = inserter.isIdle && finishing.isEmpty
        return conditions
    }
}

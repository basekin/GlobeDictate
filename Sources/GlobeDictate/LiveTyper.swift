import Foundation
import GlobeDictateCore
import os

/// Types the text of one recording into the focused app and corrects it, off the main thread.
///
/// It begins only in an editable text element or in a known terminal (`LiveTarget`). In a text
/// element it deletes only what it has just read there as its own text. A terminal shows nothing
/// that could be checked; there it deletes no more than it typed. Everywhere it stops for good, and
/// deletes nothing, once the user typed or clicked, or another app or element has the focus.
///
/// While the user speaks, letters come one after another (`LetterPace`), each with its own checks,
/// and the queue is free between them. Everything else is typed as fast as the app takes it.
final class LiveTyper {
    enum Result: Equatable {
        /// Nothing was ever typed; the text can be inserted in the usual way.
        case neverStarted
        case completed
        /// The text could not be completed in place, or the app changed it.
        case interrupted
    }

    /// What the typer needs from the system; replaced in tests. Called on the typing queue.
    struct System {
        /// Access is granted and no password is being entered.
        var mayType: () -> Bool
        /// The app in front, without asking it anything.
        var frontApp: () -> pid_t?
        /// nil if there is no answer in time.
        var focus: () -> Focus?
        var target: (Focus) -> LiveTarget?
        var input: (_ earlier: InputSnapshot?) -> InputSnapshot
        /// nil if there is no answer in time.
        var caret: (Focus, _ length: Int) -> CaretReading?
        var post: (TypedKey) -> Bool
        var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        /// Runs the action on the typing queue after a while.
        var later: (TimeInterval, @escaping () -> Void) -> Void = { LiveTyper.queue.asyncAfter(deadline: .now() + $0, execute: $1) }
    }

    private struct Place {
        var focus: Focus
        var target: LiveTarget
        var input: InputSnapshot
        /// The caret before the first key; only in a text element.
        var start: Int
    }

    private enum StopReason: String {
        case placeChanged = "the place changed"
        case textChanged = "the app shows another text"
        case noAnswer = "the app does not answer"
        case keyFailed = "a key could not be sent"
    }

    /// Time between keys, so that they arrive in order.
    private static let keyInterval = 0.003
    /// Terminal programs that read a backspace and text in one go may drop one of them.
    private static let gapAfterDeleting = 0.03
    /// An event holds no more than 20 UTF-16 units.
    private static let chunkLength = 16
    /// After so many backspaces the text is checked again; the focus is before each of them.
    private static let deletionRun = 8
    /// The text is compared at least this far back.
    private static let checkedTail = 20
    /// The app may still be working on the last keys.
    private static let textAttempts = 9
    private static let retryInterval = 0.025
    private static let answerAttempts = 3
    /// While letters flow, the text is compared this often.
    private static let textCheckInterval = 0.1
    /// And the selection this often: before every letter, unless they come at the quickest pace.
    private static let selectionCheckInterval = 0.03
    /// How long letters wait for an app that is too busy to answer before the full check follows,
    /// and how long the backspaces of one correction may be held up by the questions between them.
    private static let patience = 0.25

    /// Shared by all typers, so that one dictation is finished before the next is begun.
    static let queue = DispatchQueue(label: "local.globedictate.typing", qos: .userInteractive)

    private let system: System
    private let isHalted = OSAllocatedUnfairLock(initialState: false)
    // On the queue only.
    private var plan = LiveTypingPlan()
    private var place: Place?
    private var stopReason: StopReason?
    /// The text that was asked for last.
    private var target = ""
    private var pace = LetterPace()
    /// Differs for letters that have been called off.
    private var flow = 0
    private var textCheckedAt = -Double.infinity
    private var selectionCheckedAt = -Double.infinity
    private var silentSince: TimeInterval?

    init(system: System) {
        self.system = system
    }

    /// Makes the text in the app equal to `target`: corrects it at once, and spreads the letters to
    /// add over `time`, when the next text is expected.
    func update(to target: String, within time: TimeInterval) {
        Self.queue.async { [self] in
            guard !target.isEmpty, begin() else { return }
            flow += 1
            let waiting = self.target.count - TextEdit(from: self.target, to: target).deletions - plan.count
            self.target = target
            onceAnswered(flow) { [self] in
                guard let edit = plan.edit(toward: target) else { return }
                if edit.deletions > 0 {
                    guard delete(edit.deletions) else { return }
                    pace = LetterPace()
                    if edit.insertion.isEmpty { return }
                    system.pause(Self.gapAfterDeleting)
                }
                guard check(tail: 0) else { return }
                pace.expect(edit.insertion.count, waiting: max(0, waiting), within: time, now: system.now())
                typeLetters(of: flow)
            }
        }
    }

    /// The recording is over: letters that still wait are typed at once.
    func hurry() {
        Self.queue.async { [self] in
            flow += 1
            guard place != nil, let edit = plan.edit(toward: target) else { return }
            _ = perform(edit)
        }
    }

    /// Completes the text. `completion` is called on the main thread, after which nothing is typed.
    func finish(with text: String, completion: @escaping (Result) -> Void) {
        Self.queue.async { [self] in
            flow += 1
            // With nothing of ours in the app, pasting is as safe as ever.
            let result = plan.typed.isEmpty && stopReason != .textChanged
                ? .neverStarted : complete(TypableText.clean(text))
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// No further key is sent. For quitting.
    func halt() {
        isHalted.withLock { $0 = true }
    }

    /// Runs `action` on the main thread once all typing requested so far is done.
    static func afterCurrentWork(_ action: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: action) }
    }

    // MARK: - On the queue

    private func begin() -> Bool {
        if place != nil { return true }
        // The input first: whatever the user does from here on counts.
        let input = system.input(nil)
        guard system.mayType(), let focus = system.focus(), let target = system.target(focus) else { return false }
        var start = 0
        if target == .textField {
            guard let caret = system.caret(focus, 0), caret.selectedLength == 0 else { return false }
            start = caret.position
        }
        place = Place(focus: focus, target: target, input: input, start: start)
        return true
    }

    private func complete(_ text: String) -> Result {
        // Again after an edit that was stopped, to see what is left to do.
        for _ in 0..<2 {
            switch plan.ending(with: text, placeIsUnchanged: isPlaceUnchanged()) {
            case .done: return isTextAsTyped() ? .completed : .interrupted
            case .leaveOnClipboard: return .interrupted
            case .edit(let edit): if perform(edit) { return isTextAsTyped() ? .completed : .interrupted }
            }
        }
        // `plan` knows what was sent, not what the app made of it.
        return plan.typed == text && stopReason == .placeChanged ? .completed : .interrupted
    }

    /// The next letters, and later the ones after them. `isChecked`: the place was looked at just now.
    private func typeLetters(of flow: Int, isChecked: Bool = false) {
        let left = target.dropFirst(plan.count)
        guard !left.isEmpty else { return }
        let step = pace.step(left: left.count, now: system.now())
        guard insert(String(left.prefix(step.letters)), isChecked: isChecked), step.letters < left.count else { return }
        system.later(step.pause) { [self] in
            onceAnswered(flow) { [self] in typeLetters(of: flow, isChecked: true) }
        }
    }

    /// Runs the action after a glance at the place. A busy app gets some time to answer, and no key
    /// meanwhile; after that, the full check decides whether to stop.
    private func onceAnswered(_ flow: Int, _ action: @escaping () -> Void) {
        guard flow == self.flow, !plan.isStopped else { return }
        switch glance() {
        case true?:
            silentSince = nil
            action()
        case false?:
            _ = stop(.placeChanged)
        case nil:
            let since = silentSince ?? system.now()
            silentSince = since
            // A lot may happen while the letters wait.
            selectionCheckedAt = -.infinity
            if system.now() - since < Self.patience {
                system.later(Self.retryInterval) { [self] in onceAnswered(flow, action) }
            } else if check(tail: 0) {
                silentSince = nil
                action()
            }
        }
    }

    /// False if it was stopped on the way.
    private func perform(_ edit: TextEdit) -> Bool {
        guard delete(edit.deletions) else { return false }
        if edit.insertion.isEmpty { return true }
        if edit.deletions > 0 { system.pause(Self.gapAfterDeleting) }
        // What was typed before must have arrived, or more would only add to the mess.
        return check(tail: 0) && insert(edit.insertion)
    }

    private func delete(_ count: Int) -> Bool {
        var patience = Self.patience
        for deleted in 0..<count {
            if deleted % Self.deletionRun == 0 {
                guard check(tail: count - deleted) else { return false }
            } else {
                guard isStillFocused(patience: &patience) else { return stop(.placeChanged) }
            }
            guard press(.backspace) else { return false }
            plan.didDelete()
        }
        return true
    }

    private func insert(_ text: String, isChecked: Bool = false) -> Bool {
        for (index, chunk) in Self.chunks(of: text).enumerated() {
            guard isChecked && index == 0 || isPlaceUnchanged() else { return stop(.placeChanged) }
            guard press(.text(chunk)) else { return false }
            plan.didType(chunk)
        }
        return true
    }

    private func press(_ key: TypedKey) -> Bool {
        guard isUndisturbed() else { return stop(.placeChanged) }
        guard system.post(key) else { return stop(.keyFailed) }
        system.pause(Self.keyInterval)
        return true
    }

    private func stop(_ reason: StopReason) -> Bool {
        Log.insert.notice("live typing stopped: \(reason.rawValue, privacy: .public)")
        plan.stop()
        stopReason = reason
        return false
    }

    // MARK: - Checks

    /// The quick part, before every key.
    private func isUndisturbed() -> Bool {
        guard let place, !isHalted.withLock({ $0 }), system.mayType() else { return false }
        return system.frontApp() == place.focus.app
            && !system.input(place.input).showsUserInput(since: place.input)
    }

    private func isPlaceUnchanged() -> Bool {
        guard let place, isUndisturbed() else { return false }
        for attempt in 0..<Self.answerAttempts {
            if attempt > 0 { system.pause(Self.retryInterval) }
            if let focus = system.focus() { return focus.isSame(as: place.focus) }
        }
        return false
    }

    /// Whether the focus is the same, asked between two backspaces. False also if there is no answer
    /// before `patience` is used up; the time that the questions take is taken from it.
    private func isStillFocused(patience: inout TimeInterval) -> Bool {
        while patience > 0 {
            let start = system.now()
            let focus = system.focus()
            if focus == nil { system.pause(Self.retryInterval) }
            patience -= system.now() - start
            if let focus, let place { return focus.isSame(as: place.focus) }
        }
        return false
    }

    /// The check before each flowing letter and each correction, without waiting for an app that is busy: nil if it
    /// does not answer or shows another text, which may be about to change.
    private func glance() -> Bool? {
        guard let place, isUndisturbed() else { return false }
        if place.target == .textField {
            if system.now() - textCheckedAt >= Self.textCheckInterval {
                let tail = String(plan.typed.suffix(Self.checkedTail))
                guard let reading = system.caret(place.focus, tail.utf16.count), isOurs(reading, tail) else { return nil }
                textCheckedAt = system.now()
                selectionCheckedAt = textCheckedAt
            } else if system.now() - selectionCheckedAt >= Self.selectionCheckInterval {
                // The next letter would replace a selection. The caret may still be on its way.
                guard let reading = system.caret(place.focus, 0), reading.selectedLength == 0,
                      (place.start...place.start + plan.typed.utf16.count).contains(reading.position)
                else { return nil }
                selectionCheckedAt = system.now()
            }
        }
        return system.focus().map { $0.isSame(as: place.focus) }
    }

    /// The place is the same and, in a text element, holds our text, of which `tail` characters
    /// are to be deleted.
    private func check(tail: Int) -> Bool {
        guard isPlaceUnchanged() else { return stop(.placeChanged) }
        guard let isOurs = textBeforeCaret(is: String(plan.typed.suffix(max(tail, Self.checkedTail)))) else {
            return stop(.noAnswer)
        }
        return isOurs || stop(isPlaceUnchanged() ? .textChanged : .placeChanged)
    }

    /// At the end. Keys were sent in order, so what the user does after them is no reason to doubt.
    private func isTextAsTyped() -> Bool {
        guard isPlaceUnchanged() else { return stopReason != .textChanged }
        return textBeforeCaret(is: plan.typed) ?? false || !isUndisturbed()
    }

    /// nil if the app does not answer. True in a terminal.
    private func textBeforeCaret(is tail: String) -> Bool? {
        guard let place, place.target == .textField else { return true }
        var silences = 0
        for attempt in 0..<Self.textAttempts {
            if attempt > 0 { system.pause(Self.retryInterval) }
            guard let reading = system.caret(place.focus, tail.utf16.count) else {
                silences += 1
                if silences == Self.answerAttempts { return nil }
                continue
            }
            if isOurs(reading, tail) {
                textCheckedAt = system.now()
                selectionCheckedAt = textCheckedAt
                return true
            }
        }
        return false
    }

    /// Whether the caret is right behind our text, which ends in `tail`.
    private func isOurs(_ reading: CaretReading, _ tail: String) -> Bool {
        guard let place else { return false }
        return reading.selectedLength == 0 && reading.position == place.start + plan.typed.utf16.count
            && Self.withoutTypography(reading.textBefore) == Self.withoutTypography(tail)
    }

    /// Text views may curl quotes and web pages keep spaces as U+00A0, one character for one. That
    /// is still our text; any other difference is not.
    private static func withoutTypography(_ text: String) -> String {
        String(text.map { character -> Character in
            switch character {
            case "‘", "’": "'"
            case "“", "”": "\""
            case "\u{a0}": " "
            default: character
            }
        })
    }

    private static func chunks(of text: String) -> [String] {
        var chunks: [String] = []
        for character in text {
            if let last = chunks.last, last.utf16.count + character.utf16.count <= chunkLength {
                chunks[chunks.count - 1].append(character)
            } else {
                chunks.append(String(character))
            }
        }
        return chunks
    }
}

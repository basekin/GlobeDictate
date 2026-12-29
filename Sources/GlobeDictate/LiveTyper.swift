import Foundation
import GlobeDictateCore
import os

/// Types the text of one recording into the focused app and corrects it, off the main thread.
///
/// It begins only in an editable text element or in a known terminal (`LiveTarget`). In a text
/// element it deletes only what it has just read there as its own text. A terminal shows nothing
/// that could be checked before every key; there it deletes no more than it typed, and at the end
/// nothing that its screen does not show, if it tells what is on it. Everywhere it stops for good, and deletes nothing,
/// once the user typed or clicked, or another app or element has the focus.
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

    /// What a terminal says is on its screen.
    enum Screen: Equatable {
        case text(String)
        /// It does not have an answer to that.
        case untold
        /// Not in time.
        case noAnswer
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
        var screen: (Focus) -> Screen = { _ in .untold }
        /// Whether the screens of this app have ever shown a text of ours, and that they just did.
        var hasShownText: (pid_t) -> Bool = { _ in false }
        var didShowText: (pid_t) -> Void = { _ in }
        var post: (TypedKey) -> Bool
        /// For the journal.
        var bundleIdentifier: (pid_t) -> String? = { _ in nil }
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

    /// Why a text was not completed in place. The words are for the log, which must not say more.
    enum StopReason: String {
        // The place is not, or may not be, the same.
        case halted
        case notAllowed = "no-access-or-secure-input"
        case otherApp = "other-app"
        case otherFocus = "other-focus"
        case focusUnanswered = "focus-unanswered"
        case click
        case key
        case hiddenKey = "key-maybe-missed"
        // The place is the same.
        case textChanged = "text-changed"
        case caretUnanswered = "caret-unanswered"
        case keyFailed = "key-not-sent"
        /// Nothing shows that a terminal got every letter that has to be deleted.
        case screenUnproven = "screen-unproven"
        /// A terminal shows something else than was sent.
        case screenDiffers = "screen-differs"
        /// Nothing of the text is on a screen that has shown such texts before.
        case nothingOnScreen = "nothing-on-screen"
        /// The wheel was turned, and the caret is not where it was.
        case scroll
        case finalMuchShorter = "final-much-shorter"

        var isPlace: Bool {
            switch self {
            case .halted, .notAllowed, .otherApp, .otherFocus, .focusUnanswered, .click, .key, .hiddenKey: true
            case .textChanged, .caretUnanswered, .keyFailed, .screenUnproven, .screenDiffers, .nothingOnScreen, .scroll, .finalMuchShorter: false
            }
        }

        /// The app may only have been busy.
        var mayPass: Bool { [.focusUnanswered, .caretUnanswered, .textChanged].contains(self) }
    }

    private enum Glance {
        case same, unanswered
        case changed(StopReason)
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
    /// At the end there is nothing left to wait for, so the app gets more time for each so many backspaces.
    private static let finalPatience = 1.0
    /// How long the end waits for an app that does not answer or still shows another text.
    private static let settleTime = 1.0
    private static let settleInterval = 0.1
    /// A long correction that was held up goes on so many times.
    private static let mostAttempts = 4
    /// A terminal may tell its screen only twice a second.
    private static let screenTime = 1.5
    private static let screenInterval = 0.05
    /// A screen that shows nothing of the text is not looked at for longer at the end.
    private static let unseenTime = 0.5
    /// The wheel rests after so long; a swipe runs out for a while.
    private static let scrollRest = 0.3
    private static let longestScroll = 4.0
    /// After that, letters are on the screen of any terminal that is not stuck.
    private static let longestLag = 1.0
    /// If a terminal never tells its screen: with this much of our own text before a deletion, letters
    /// that it has lost hardly cost any of the user's.
    private static let safeMargin = 40
    /// Fewer letters on the screen do not prove that a stop is over.
    private static let fewestToResume = 12
    private static let mostLooks = 20
    /// A correction far back that could not be proven while the user spoke is not tried more often in a
    /// row; the end decides. Each try has waited for the screen, and they are a while apart, so it is
    /// not the same late screen that refuses them all.
    private static let mostRefusals = 3
    private static let restAfterRefusal = 1.0
    /// More is not deleted while the user speaks: it would take longer than about 6 s, in which a return
    /// sends half a text. A mistake further back waits for the end, and what is behind it is corrected
    /// without it. So that it does not come to that, a shorter silence is a pause once this much waits.
    static let mostDeletionsWhileSpeaking = 800
    private static let pressingDeletions = 300
    private static let shortPause = 0.1

    /// Shared by all typers, so that one dictation is finished before the next is begun.
    static let queue = DispatchQueue(label: "local.globedictate.typing", qos: .userInteractive)

    /// Set before the first use; nil unless dictations are kept.
    var journal: DictationJournal?
    /// Set before the first use: a mistake further back than `LiveTypingPlan.maxDeletions` is corrected
    /// in a pause of the speech, not only at the end.
    var correctsWhileSpeaking = false

    private let system: System
    private let isHalted = OSAllocatedUnfairLock(initialState: false)
    // On the queue only.
    private var plan = LiveTypingPlan()
    private var place: Place?
    private(set) var stopReason: StopReason?
    /// The text that was asked for last.
    private var target = ""
    private var pace = LetterPace()
    /// Differs for letters that have been called off.
    private var flow = 0
    private var textCheckedAt = -Double.infinity
    private var selectionCheckedAt = -Double.infinity
    private var silentSince: TimeInterval?
    /// The terminal told its screen at least once, so later silence is not its nature.
    private var hasToldScreen = false
    /// What stood around our text when it was last seen on the screen.
    private var surroundings: ScreenText.Surroundings?
    /// The text that a correction at the end has replaced from its beginning on.
    private var replaced: String?
    private var looks = 0
    /// The terminal tells its screen, but the text was not recognised there at the end.
    private var isUnseen = false
    private var isMissing = false
    /// The wheel at the time of the last letter.
    private var scrollsAtLastLetter: UInt32?
    /// How much was typed when; the last second or so.
    private var progress: [(time: TimeInterval, count: Int)] = []
    private var refusals = 0
    private var refusedAt = -Double.infinity
    /// What corrections of the last moments replaced: a terminal may still show it.
    private var replacedLately: [(time: TimeInterval, text: String)] = []

    init(system: System) {
        self.system = system
    }

    /// Makes the text in the app equal to `target`: corrects it at once, and spreads the letters to
    /// add over `time`, when the next text is expected. `inPause`: nobody speaks right now. `quiet`: for
    /// how long it has been quiet, which may be shorter than a pause.
    func update(to target: String, within time: TimeInterval, inPause: Bool = false, quiet: TimeInterval = 0) {
        Self.queue.async { [self] in
            guard !target.isEmpty else { return }
            guard begin() else { return noteHeld("not-begun", target) }
            if plan.isStopped { noteHeld("stopped", target) }
            noteScreen()
            // The letters that wait go on, and the next guess or the end corrects.
            var target = target
            if correctsWhileSpeaking, plan.isFarBehind(target) {
                if correct(toward: target, inPause: inPause, quiet: quiet) { return }
                // Until there is a pause, or for good if it is too far back, the text goes on behind it.
                guard let longer = plan.appended(toward: target) else { return noteHeld("correction-waits", target) }
                target = longer
            }
            if plan.edit(toward: target).map({ $0.deletions > 0 }) ?? false {
                if hasLostLetters() { return noteHeld("letters-lost", target) }
                if isWheelTurned {
                    // The new words come at once, and show where the caret is; then the next guess corrects.
                    guard let longer = plan.continued(toward: target) else { return noteHeld("wheel", target) }
                    target = longer
                }
            }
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
            guard place != nil, let edit = plan.edit(toward: target), edit.deletions == 0 || !hasLostLetters() && !isWheelTurned else { return }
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
        journal?.add("target", [
            "kind": target == .terminal ? "terminal" : "text-field", "app": system.bundleIdentifier(focus.app) ?? "unknown",
        ])
        return true
    }

    private func complete(_ text: String) -> Result {
        let end = system.now() + Self.settleTime
        var attempts = 0, isRewritten = false
        // Again after an edit that was stopped, to see what is left to do.
        while attempts < Self.mostAttempts {
            var change = placeChange()
            if change == nil, plan.isStopped, stopReason != .screenDiffers, stopReason != .scroll { resumeIfOurs() }
            // An app that was only busy gets a moment to come back.
            if let reason = change ?? (plan.isStopped ? stopReason : nil), reason.mayPass, system.now() < end {
                system.pause(Self.settleInterval)
                continue
            }
            change = placeChange()
            // The caret or the text is not where it should be, so nothing may be added either.
            if let stopReason, [.screenDiffers, .scroll].contains(stopReason) { return interrupted(stopReason) }
            let edit: TextEdit
            switch plan.ending(with: text, placeIsUnchanged: change == nil) {
            case .done: return checked(text, isRewritten)
            case .leaveOnClipboard: return interrupted(change ?? .textChanged)
            case .keepLonger: return interrupted(.finalMuchShorter)
            case .edit(let small): edit = small
            case .rewrite(let large):
                edit = large
                isRewritten = true
            }
            if let reason = obstacle(to: edit) { return interrupted(disturbance() ?? reason) }
            if perform(edit, isFinal: true) { return checked(text, isRewritten) }
            attempts += 1
        }
        // `plan` knows what was sent, not what the app made of it.
        return plan.typed == text && stopReason?.isPlace == true ? completed(text, isRewritten) : interrupted(.textChanged)
    }

    private func checked(_ text: String, _ isRewritten: Bool) -> Result {
        isTextAsTyped() ? completed(text, isRewritten)
            : interrupted(place?.target != .terminal ? .textChanged : isMissing ? .nothingOnScreen : .screenDiffers)
    }

    /// Whatever stopped the typing is over: nobody typed or clicked since it began, the place is the
    /// same, and it holds our text and nothing else.
    private func resumeIfOurs() {
        guard let place else { return }
        let isOurs = place.target == .textField ? textBeforeCaret(is: plan.typed) == true
            : ScreenText.length(plan.typed) >= Self.fewestToResume && isWhole(look { self.isWhole($0) })
        guard isOurs else { return }
        Log.insert.notice("live typing resumed")
        journal?.add("resumed")
        plan.resume()
        stopReason = nil
    }

    // MARK: - The screen of a terminal

    private func view(_ screen: String) -> ScreenText.View { ScreenText.view(of: plan.typed, on: screen) }

    private func isWhole(_ screen: String?) -> Bool {
        if let screen, case .whole = view(screen) { true } else { false }
    }

    /// Looks until the screen is as expected or the time is up, and returns the last look. nil if the
    /// terminal said nothing. It may tell its screen only twice a second, or be busy for a moment.
    private func look(until isAsExpected: (String) -> Bool) -> String? {
        guard let place else { return nil }
        let end = system.now() + Self.screenTime
        var last: String?
        while true {
            switch system.screen(place.focus) {
            case .text(let screen):
                hasToldScreen = true
                last = screen
                if isAsExpected(screen) { return screen }
            case .untold: if !hasToldScreen { return nil }
            case .noAnswer: break
            }
            // What the user does now is seen before the next key.
            guard system.now() < end, disturbance() == nil else { return last }
            system.pause(Self.screenInterval)
        }
    }

    /// Why a correction at the end may not be made. A text element is read again on the way, so this is
    /// about terminals.
    private func obstacle(to edit: TextEdit) -> StopReason? {
        guard place?.target == .terminal, edit.deletions > 0 else { return nil }
        let isLong = edit.deletions > LiveTypingPlan.maxDeletions
        if isLong, !ScreenText.isDeletableBlindly(plan.typed.suffix(edit.deletions)) { return .screenUnproven }
        guard isNextInSight(of: edit.deletions) ?? (!isLong || plan.count - edit.deletions >= Self.safeMargin) else {
            return .screenUnproven
        }
        if edit.deletions == plan.count {
            // The whole of it, if a correction is taken up again.
            replaced = replaced ?? plan.typed
        }
        if isWheelTurned, !isCaretBehindText() { return .scroll }
        return nil
    }

    /// Whether the letters to delete next are on the screen, right behind the ones before them. nil if
    /// the terminal never tells.
    private func isNextInSight(of deletions: Int) -> Bool? {
        let next = ScreenText.length(plan.typed.suffix(min(deletions, LiveTypingPlan.maxDeletions)))
        var found: ScreenText.Surroundings?
        let screen = look { screen in
            switch view(screen) {
            case .whole(let place): found = place
            case .end(let count, let place) where count >= next: found = place
            case .end, .otherwise: break
            }
            return found != nil
        }
        guard screen != nil else { return hasToldScreen ? false : nil }
        // Where the text begins is worth more than where the visible part does.
        if let found, surroundings == nil || !isOnlyEnd(screen) { surroundings = found }
        if found != nil { remember() }
        return found != nil
    }

    private func isOnlyEnd(_ screen: String?) -> Bool {
        if let screen, case .end = view(screen) { true } else { false }
    }

    /// In the middle and at the end of a long deletion: whether the letters in front of the caret are
    /// the ones that went, and the next ones are in sight. If the caret moved, or the program took no
    /// keys for a while, others went.
    private func isDeleted(from whole: String, left: Int) -> Bool {
        guard place?.target == .terminal, hasToldScreen else { return true }
        let kept = plan.typed, gone = String(whole.dropFirst(plan.count))
        var isCut = false
        _ = look {
            isCut = ScreenText.isCut(to: kept, from: gone, on: $0, earlier: surroundings)
            return isCut
        }
        // The last few letters are behind ones that were seen before.
        return isCut && (left == 0 || ScreenText.length(kept) < Self.fewestToResume || isNextInSight(of: left) == true)
    }

    /// Since the last letter, in a terminal: some programs move the caret with it.
    private var isWheelTurned: Bool {
        guard place?.target == .terminal, let scrollsAtLastLetter else { return false }
        return system.input(nil).scrolls != scrollsAtLastLetter
    }

    /// After the wheel was turned: whether the caret is still behind our text. The screen does not tell,
    /// so once the wheel rests, a dot is typed there and taken back. In a line of input it means nothing
    /// to a shell or to Claude Code, and the backspace takes it back wherever it went.
    private func isCaretBehindText() -> Bool {
        guard hasToldScreen else { return false }
        let end = system.now() + Self.longestScroll
        var scrolls = system.input(nil).scrolls, restsSince = system.now()
        while system.now() - restsSince < Self.scrollRest {
            guard system.now() < end, disturbance() == nil else { return false }
            system.pause(Self.screenInterval)
            let now = system.input(nil).scrolls
            if now != scrolls {
                scrolls = now
                restsSince = system.now()
            }
        }
        // The focus may have moved without a key or click, while the wheel was waited for or now.
        if let change = placeChange() { return stop(change) }
        guard press(.text(".")) else { return false }
        didType(".")
        var isBehind = false
        _ = look { screen in
            if case .otherwise = view(screen) { return false }
            isBehind = true
            return true
        }
        // Turned again: where a backspace would go is not known, and the dot is ours.
        guard system.input(nil).scrolls == scrolls else { return false }
        if let change = placeChange() { return stop(change) }
        guard press(.backspace) else { return false }
        didDelete()
        scrollsAtLastLetter = scrolls
        return isBehind
    }

    private enum End {
        case seen, unseen, contradicted
    }

    /// Whether a terminal shows the text as it was sent. Only what speaks against it is a failure.
    private func endOnScreen() -> End {
        var end = End.unseen
        let start = system.now(), hasShownText = place.map { system.hasShownText($0.focus.app) } ?? false
        let screen = look { screen in
            if ScreenText.contradiction(of: plan.typed, on: screen, earlier: surroundings, replaced: replaced) != nil {
                end = .contradicted
                return false
            }
            // Not if the user scrolled back: then the input is out of sight.
            isMissing = hasShownText && !isWheelTurned && ScreenText.isAbsent(plan.typed, on: screen)
            if isMissing {
                end = .contradicted
                return false
            }
            if case .otherwise = view(screen) {
                end = .unseen
                return system.now() - start >= Self.unseenTime
            }
            end = .seen
            remember()
            return true
        }
        return screen == nil ? .unseen : end
    }

    /// Short texts could be on any screen.
    private func remember() {
        if let place, ScreenText.length(plan.typed) >= Self.fewestToResume { system.didShowText(place.focus.app) }
    }

    /// One look with each of the first guesses, until the text was seen: where it stands, and that this
    /// terminal shows it in a way that is understood.
    private func noteScreen() {
        guard let place, place.target == .terminal, surroundings == nil, looks < Self.mostLooks,
              ScreenText.length(plan.typed) >= Self.fewestToResume else { return }
        looks += 1
        guard case .text(let screen) = system.screen(place.focus) else { return }
        hasToldScreen = true
        surroundings = ScreenText.surroundings(of: plan.typed, on: screen)
        if surroundings != nil { remember() }
    }

    /// Before a correction while speaking: whether a program has swallowed letters, so that the
    /// backspaces would take others. One look, and only if this terminal has shown the text before.
    private func hasLostLetters() -> Bool {
        guard let place, place.target == .terminal, case .text(let screen) = system.screen(place.focus) else { return false }
        guard let earlier = surroundings else { return false }
        let typed = plan.typed
        let old = progress.last { $0.time <= system.now() - Self.longestLag }?.count ?? 0
        if ScreenText.hasLost(typed, on: screen, earlier: earlier, arrived: ScreenText.length(typed.prefix(old))) {
            // A screen that is only late shows what a correction has just replaced, or a part of it.
            let since = system.now() - Self.longestLag
            return !replacedLately.contains {
                $0.time >= since && !ScreenText.hasLost($0.text, on: screen, earlier: earlier, arrived: ScreenText.length($0.text.prefix(old)))
            }
        }
        if case .whole(let found) = view(screen) { surroundings = found }
        return false
    }

    private func completed(_ text: String, _ isRewritten: Bool) -> Result {
        let detail = (isRewritten ? ", rewritten" : plan.hasWords(of: text) ? "" : ", earlier-words-kept")
            + (isUnseen ? ", not-seen" : "")
        Log.insert.notice("live text completed\(detail, privacy: .public)")
        journal?.add("typing-ended", ["word": "completed" + detail])
        return .completed
    }

    /// `reason`: if nothing has stopped the typing before.
    private func interrupted(_ reason: StopReason) -> Result {
        let reason = stopReason ?? reason
        stopReason = reason
        Log.insert.notice("live text not completed: \(reason.rawValue, privacy: .public)")
        journal?.add("typing-ended", ["word": reason.rawValue])
        return .interrupted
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
        case .same:
            silentSince = nil
            action()
        case .changed(let reason):
            _ = stop(reason)
        case .unanswered:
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

    /// In a pause of the speech: writes everything anew from a mistake far back on, if all that has to
    /// be deleted for it is certainly ours. False if nothing was done, so that the new words can go on.
    private func correct(toward whole: String, inPause: Bool, quiet: TimeInterval) -> Bool {
        guard inPause || quiet >= Self.shortPause else { return false }
        var target = whole, edit = TextEdit(from: plan.typed, to: whole)
        if edit.deletions > Self.mostDeletionsWhileSpeaking {
            // The oldest part waits for the end. What is behind it does not, or ever more would wait.
            noteHeld("correction-too-long", whole)
            guard let part = plan.appended(toward: whole, limit: Self.mostDeletionsWhileSpeaking) else { return false }
            target = part
            edit = TextEdit(from: plan.typed, to: part)
            guard edit.deletions > LiveTypingPlan.maxDeletions else { return false }
        }
        guard inPause || edit.deletions >= Self.pressingDeletions else { return false }
        guard refusals < Self.mostRefusals, system.now() - refusedAt >= Self.restAfterRefusal else { return false }
        guard isProven(edit) else {
            refusals += 1
            refusedAt = system.now()
            journal?.add("correction", ["word": "unproven", "deleted": edit.deletions, "typed": edit.insertion.count])
            return false
        }
        refusals = 0
        // The letters under way are part of what is written now.
        flow += 1
        self.target = target
        journal?.add("correction", [
            "word": "begun", "deleted": edit.deletions, "typed": edit.insertion.count, "whole": target == whole,
        ])
        // If it is held up, the next guess or the end goes on from there.
        if !perform(edit) { journal?.add("correction", ["word": "held-up", "left": TextEdit(from: plan.typed, to: target).insertion.count]) }
        pace = LetterPace()
        return true
    }

    /// The proof that a long correction at the end needs, without its exceptions and without waiting
    /// for the wheel: the text element holds every letter to delete before the caret, or the screen of
    /// the terminal shows the next ones behind those before them. Nothing is stopped if not.
    private func isProven(_ edit: TextEdit) -> Bool {
        guard let place, disturbance() == nil else { return false }
        let gone = plan.typed.suffix(edit.deletions)
        if place.target == .textField { return textBeforeCaret(is: String(gone)) == true }
        // The look waits for a screen that is late, and one that shows all of it has lost nothing.
        guard ScreenText.isDeletableBlindly(gone), !isWheelTurned, isNextInSight(of: edit.deletions) == true else { return false }
        // The whole of it, as at the end.
        if edit.deletions == plan.count { replaced = replaced ?? plan.typed }
        return true
    }

    /// False if it was stopped on the way.
    private func perform(_ edit: TextEdit, isFinal: Bool = false) -> Bool {
        guard delete(edit.deletions, isFinal: isFinal) else { return false }
        if edit.insertion.isEmpty { return true }
        if edit.deletions > 0 { system.pause(Self.gapAfterDeleting) }
        // What was typed before must have arrived, or more would only add to the mess.
        return check(tail: 0) && insert(edit.insertion)
    }

    /// `isFinal`: the user has finished, so there is time to wait for the app and to look closely.
    private func delete(_ count: Int, isFinal: Bool = false) -> Bool {
        let limit = isFinal ? Self.finalPatience : Self.patience
        var patience = limit
        let whole = plan.typed, isLong = count > LiveTypingPlan.maxDeletions, isInTerminal = place?.target == .terminal
        if count > 0, isInTerminal, !isFinal {
            replacedLately.removeAll { $0.time < system.now() - Self.longestLag }
            replacedLately.append((system.now(), whole))
        }
        var scrolls = system.input(nil).scrolls
        for deleted in 0..<count {
            if deleted % LiveTypingPlan.maxDeletions == 0 {
                patience = limit
                if deleted > 0, isLong, !isDeleted(from: whole, left: count - deleted) { return stop(.screenDiffers) }
            }
            if isInTerminal, system.input(nil).scrolls != scrolls {
                // While speaking, the next guess goes on from here.
                guard isFinal else { return false }
                guard isCaretBehindText() else { return plan.isStopped ? false : stop(.scroll) }
                scrolls = system.input(nil).scrolls
            }
            if deleted % Self.deletionRun == 0 {
                guard check(tail: count - deleted) else { return false }
            } else {
                if let change = focusChange(patience: &patience) { return stop(change) }
            }
            guard press(.backspace) else { return false }
            didDelete()
        }
        return !isLong || isDeleted(from: whole, left: 0) || stop(.screenDiffers)
    }

    private func insert(_ text: String, isChecked: Bool = false) -> Bool {
        for (index, chunk) in Self.chunks(of: text).enumerated() {
            if !isChecked || index > 0, let change = placeChange() { return stop(change) }
            let scrolls = system.input(nil).scrolls
            guard press(.text(chunk)) else { return false }
            didType(chunk)
            scrollsAtLastLetter = scrolls
            noteProgress()
        }
        return true
    }

    private func didType(_ text: String) {
        plan.didType(text)
        journal?.typed(text)
    }

    private func noteHeld(_ reason: String, _ target: String) {
        journal?.held(reason, behind: target.count - plan.count)
    }

    private func didDelete() {
        if let journal, let letter = plan.last { journal.deleted(String(letter)) }
        plan.didDelete()
        // What is typed in its place is new, and a terminal may not show it yet.
        for index in progress.indices where progress[index].count > plan.count { progress[index].count = plan.count }
    }

    private func noteProgress() {
        let now = system.now()
        progress.append((now, plan.count))
        if progress.count > 1, progress[1].time < now - 2 * Self.longestLag { progress.removeFirst() }
    }

    private func press(_ key: TypedKey) -> Bool {
        if let disturbance = disturbance() { return stop(disturbance) }
        guard system.post(key) else { return stop(.keyFailed) }
        system.pause(Self.keyInterval)
        return true
    }

    private func stop(_ reason: StopReason) -> Bool {
        Log.insert.notice("live typing stopped: \(reason.rawValue, privacy: .public)")
        journal?.add("stopped", ["word": reason.rawValue])
        plan.stop()
        stopReason = reason
        return false
    }

    // MARK: - Checks

    /// The quick part, before every key.
    private func disturbance() -> StopReason? {
        guard let place, !isHalted.withLock({ $0 }) else { return .halted }
        guard system.mayType() else { return .notAllowed }
        guard system.frontApp() == place.focus.app else { return .otherApp }
        return switch system.input(place.input).userInput(since: place.input) {
        case nil: nil
        case .click: .click
        case .key: .key
        case .hiddenKey: .hiddenKey
        }
    }

    /// nil if the place is the same for sure.
    private func placeChange() -> StopReason? {
        if let disturbance = disturbance() { return disturbance }
        for attempt in 0..<Self.answerAttempts {
            if attempt > 0 { system.pause(Self.retryInterval) }
            if let focus = system.focus() { return change(of: focus) }
        }
        return .focusUnanswered
    }

    private func change(of focus: Focus) -> StopReason? {
        guard let place else { return .halted }
        if focus.app != place.focus.app { return .otherApp }
        return focus.isSame(as: place.focus) ? nil : .otherFocus
    }

    /// Whether the focus is another one, asked between two backspaces. Not nil either if there is no
    /// answer before `patience` is used up; the time that the questions take is taken from it.
    private func focusChange(patience: inout TimeInterval) -> StopReason? {
        while patience > 0 {
            let start = system.now()
            let focus = system.focus()
            if focus == nil { system.pause(Self.retryInterval) }
            patience -= system.now() - start
            if let focus { return change(of: focus) }
        }
        return .focusUnanswered
    }

    /// The check before each flowing letter and each correction, without waiting for an app that is busy: `.unanswered` if it
    /// does not answer or shows another text, which may be about to change.
    private func glance() -> Glance {
        if let disturbance = disturbance() { return .changed(disturbance) }
        guard let place else { return .changed(.halted) }
        if place.target == .textField {
            if system.now() - textCheckedAt >= Self.textCheckInterval {
                let tail = String(plan.typed.suffix(Self.checkedTail))
                guard let reading = system.caret(place.focus, tail.utf16.count), isOurs(reading, tail) else { return .unanswered }
                textCheckedAt = system.now()
                selectionCheckedAt = textCheckedAt
            } else if system.now() - selectionCheckedAt >= Self.selectionCheckInterval {
                // The next letter would replace a selection. The caret may still be on its way.
                guard let reading = system.caret(place.focus, 0), reading.selectedLength == 0,
                      (place.start...place.start + plan.typed.utf16.count).contains(reading.position)
                else { return .unanswered }
                selectionCheckedAt = system.now()
            }
        }
        guard let focus = system.focus() else { return .unanswered }
        return change(of: focus).map(Glance.changed) ?? .same
    }

    /// The place is the same and, in a text element, holds our text, of which `tail` characters
    /// are to be deleted.
    private func check(tail: Int) -> Bool {
        if let change = placeChange() { return stop(change) }
        guard let isOurs = textBeforeCaret(is: String(plan.typed.suffix(max(tail, Self.checkedTail)))) else {
            return stop(.caretUnanswered)
        }
        return isOurs || stop(placeChange() ?? .textChanged)
    }

    /// At the end. Keys were sent in order, so what the user does after them is no reason to doubt.
    private func isTextAsTyped() -> Bool {
        guard placeChange() == nil else { return stopReason != .textChanged }
        // The user may have sent the text while the terminal still showed the last state.
        if place?.target == .terminal {
            let end = endOnScreen()
            isUnseen = hasToldScreen && end == .unseen
            return end != .contradicted || disturbance() != nil
        }
        return textBeforeCaret(is: plan.typed) ?? false || disturbance() != nil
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

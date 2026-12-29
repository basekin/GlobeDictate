import Foundation

/// Tells when the speech model has not been used for the time the user has chosen, so that it can leave
/// the memory.
///
/// The time counts on while the Mac sleeps.
@MainActor
final class ModelRestTimer {
    /// What it needs from the rest of the app; replaced in tests.
    struct Surroundings {
        /// The user's choice, read whenever it matters; nil for never.
        var seconds: () -> TimeInterval? = { ModelRest.selected.seconds }
        /// Something still goes on that the model's own state does not show, such as the typing of a text.
        var isBusy: () -> Bool = { false }
        var rest: () -> Void
        var now: () -> ContinuousClock.Instant = { .now }
    }

    /// The model stays for so long after it was loaded or a short tap, however long ago the last
    /// dictation was: the next press is often close.
    private static let shortestStay: TimeInterval = 60

    private let surroundings: Surroundings
    private var lastUse: ContinuousClock.Instant
    /// Since when the model is loaded and has nothing to do; nil if it is not so.
    private var idleSince: ContinuousClock.Instant?
    private var nextCheck: DispatchWorkItem?

    init(_ surroundings: Surroundings) {
        self.surroundings = surroundings
        lastUse = surroundings.now()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil
        )
    }

    /// A dictation is transcribed, or the user wants the model for another reason. A short tap is no use.
    func used() {
        lastUse = surroundings.now()
        check()
    }

    /// `isIdle`: the model is in memory and has nothing to do. May be called with the same value again.
    func update(isIdle: Bool) {
        guard isIdle != (idleSince != nil) else { return }
        idleSince = isIdle ? surroundings.now() : nil
        check()
    }

    /// Lets the model rest if it is time, and otherwise comes back when it may be.
    func check() {
        nextCheck?.cancel()
        nextCheck = nil
        guard let idleSince, let seconds = surroundings.seconds() else { return }
        let due = max(lastUse + .seconds(seconds), idleSince + .seconds(Self.shortestStay))
        let left = (due - surroundings.now()) / .seconds(1)
        if left > 0 {
            check(after: left)
        } else if surroundings.isBusy() {
            check(after: Self.shortestStay)
        } else {
            self.idleSince = nil
            surroundings.rest()
        }
    }

    private func check(after seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.check() } }
        nextCheck = work
        // Unlike `.now()`, the wall clock goes on during sleep. If somebody sets it, `check` still knows better.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: work)
    }

    /// Any setting, on any thread. Later, as the one who changes it is still in the middle of it.
    @objc private nonisolated func settingsChanged() {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.check() } }
    }
}

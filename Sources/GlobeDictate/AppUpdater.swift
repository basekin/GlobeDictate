import Foundation

/// Looks for newer versions of the app and installs them when the user wants it. nil wherever it is
/// used: this build cannot be updated. Replaced in tests, which never go online.
@MainActor
protocol AppUpdater: AnyObject {
    /// A newer version that the user has not decided about yet.
    var availableVersion: String? { get }
    /// Whether it looks once a day by itself. Kept across launches.
    var checksAutomatically: Bool { get set }
    /// What the updater is waiting for after a click, for the menu.
    var notice: String? { get }
    /// `availableVersion`, `checksAutomatically` or `notice` is different now.
    var onChange: () -> Void { get set }

    /// Looks now and shows the result in a window, or brings the open window to the front.
    func check()
}

/// Holds back the restart into a new version while a dictation or a model download is under way.
@MainActor
final class RestartGate {
    private static let checkInterval = 0.25

    /// Speech is being recorded, its text is not where it belongs yet, or the model is on its way.
    var isBusy: () -> Bool = { false }
    /// How long nothing must have happened, so that no restart comes between two dictations.
    private let calm: TimeInterval
    /// The restart is on its way: the next request to quit is part of it.
    private(set) var isReleased = false
    private var restart: (() -> Void)?
    private var timer: Timer?
    private var idleSince: Date?

    init(calm: TimeInterval = 2) {
        self.calm = calm
    }

    /// The user wants the restart. True if it has to wait; `restart` is then called later.
    func postpones(_ restart: @escaping () -> Void) -> Bool {
        guard isBusy() else {
            isReleased = true
            return false
        }
        wait(for: restart)
        return true
    }

    /// Asked before the app quits, as a dictation may have started since the restart was released.
    /// If this says no, `quit` is called later. When the user quits, that counts at once.
    func allowsQuitting(_ quit: @escaping () -> Void) -> Bool {
        guard isReleased, isBusy() else { return true }
        wait(for: quit)
        return false
    }

    /// The update is over, for example because it failed.
    func reset() {
        isReleased = false
        restart = nil
        timer?.invalidate()
        timer = nil
    }

    private func wait(for action: @escaping () -> Void) {
        Log.app.notice("restart waits")
        isReleased = false
        restart = action
        idleSince = nil
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        guard !isBusy() else {
            idleSince = nil
            return
        }
        let since = idleSince ?? .now
        idleSince = since
        guard Date.now.timeIntervalSince(since) >= calm else { return }
        timer?.invalidate()
        timer = nil
        let action = restart
        restart = nil
        isReleased = true
        action?()
    }
}

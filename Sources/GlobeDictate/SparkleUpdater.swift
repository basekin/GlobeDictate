import AppKit
import GlobeDictateCore
import Sparkle

/// Updates with Sparkle and its windows. What it may do is set in the Info.plist by
/// scripts/package_release.sh: where the feed is, whose signature counts, nothing without a click.
@MainActor
final class SparkleUpdater: NSObject, AppUpdater {
    private(set) var availableVersion: String? {
        didSet { if availableVersion != oldValue { onChange() } }
    }
    var checksAutomatically: Bool {
        get { updater.automaticallyChecksForUpdates }
        set {
            updater.automaticallyChecksForUpdates = newValue
            onChange()
        }
    }
    var notice: String? {
        isRestartWaiting ? Text.updateWaiting() : isCheckWanted ? Text.updateChecking() : nil
    }
    var onChange: () -> Void = {}
    /// Tells the user that there can be no updates; replaced in tests.
    var showFailure: () -> Void = SparkleUpdater.alertFailure
    /// Looks, with Sparkle's windows; replaced in tests.
    lazy var checkInWindow: () -> Void = { [updater] in updater.checkForUpdates() }

    private let bundle: Bundle
    private let gate: RestartGate
    private lazy var driver = SPUStandardUserDriver(hostBundle: bundle, delegate: self)
    private(set) lazy var updater = SPUUpdater(
        hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self
    )
    private var isStarted = false
    /// The user wants a check, but another one is still running.
    private var isCheckWanted = false {
        didSet { if isCheckWanted != oldValue { onChange() } }
    }
    private var isRestartWaiting = false {
        didSet { if isRestartWaiting != oldValue { onChange() } }
    }
    private var canCheck: NSKeyValueObservation?
    private var focus = FocusLoan()

    /// nil for a build without a feed, such as one from scripts/build_app.sh.
    init?(gate: RestartGate, bundle: Bundle = .main) {
        guard bundle.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return nil }
        self.bundle = bundle
        self.gate = gate
    }

    /// From now on it goes online once a day, unless the user has switched that off. False if there
    /// can be no updates.
    @discardableResult
    func start() -> Bool {
        guard !isStarted else { return true }
        leaveNoTraces()
        do {
            try updater.start()
        } catch {
            Log.app.error("no updates: \(error.localizedDescription, privacy: .public)")
            return false
        }
        isStarted = true
        canCheck = updater.observe(\.canCheckForUpdates) { [weak self] _, _ in
            // Later: Sparkle is still in the middle of its change.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.checkIfWanted() } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        return true
    }

    func check() {
        // Sparkle brings its window to the front itself.
        focus.remember()
        guard start() else {
            showFailure()
            focus.giveBack()
            return
        }
        isCheckWanted = true
        checkIfWanted()
    }

    /// While a check runs Sparkle ignores another one, so that has to wait for the end of the first.
    private func checkIfWanted() {
        guard isCheckWanted, updater.canCheckForUpdates else { return }
        isCheckWanted = false
        checkInWindow()
    }

    /// GitHub sets cookies that would tell one Mac's daily checks from those of others. Sparkle uses
    /// the app's shared cookies and cache, which nothing else needs: the model download has its own.
    private func leaveNoTraces() {
        HTTPCookieStorage.shared.cookieAcceptPolicy = .never
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        URLCache.shared.removeAllCachedResponses()
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        // Instead of the user's languages and the versions of the app and of Sparkle.
        updater.httpHeaders = ["Accept-Language": "en"]
        updater.userAgentString = "GlobeDictate"
    }

    /// The user may go on in another app than the one the update was started from.
    @objc private func appActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if let app, app != .current { focus.follow(app) }
    }

    private static func alertFailure() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = Text.updateFailedTitle()
        alert.informativeText = Text.updateFailedBody()
        alert.window.level = .floating
        alert.runModal()
    }
}

extension SparkleUpdater: SPUUpdaterDelegate {
    /// The daily check only notes the version and ends there. Otherwise Sparkle would hold on to it
    /// and not look again until the user has answered, while a newer one may be out. The click on
    /// the menu item looks afresh.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        found(item.displayVersionString)
        guard updateCheck == .updates else {
            // This one is not logged as an error.
            throw NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
        }
    }

    func found(_ version: String) {
        availableVersion = version
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        availableVersion = nil
    }

    func updater(
        _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        userChose(choice)
    }

    /// "Later" lasts until the next daily check. An update that is being installed may still fail.
    func userChose(_ choice: SPUUserUpdateChoice) {
        if choice != .install { availableVersion = nil }
    }

    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock restart: @escaping () -> Void
    ) -> Bool {
        guard gate.postpones(restart) else { return false }
        isRestartWaiting = true
        // Sparkle's window stays, with a button that has done its work.
        // If a new Sparkle names it differently, only the menu tells that the app waits.
        NSApp.windows.first { $0.identifier?.rawValue == "SUStatus" }?.title = Text.updateWaiting()
        // The click took the focus from the app that the dictation is meant for.
        focus.giveBack()
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: (any Error)?) {
        gate.reset()
        isRestartWaiting = false
    }
}

extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Only for an update that is half installed; all others end in `shouldProceedWithUpdate`.
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    /// Required together with the above.
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        found(update.displayVersionString)
    }

    /// The app is not in the Dock, where a minimized window would go.
    func standardUserDriverAllowsMinimizableStatusWindow() -> Bool { false }

    func standardUserDriverWillFinishUpdateSession() {
        focus.giveBack()
    }
}

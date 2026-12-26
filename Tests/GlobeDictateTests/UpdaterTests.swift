import AppKit
import GlobeDictateCore
import Sparkle
import Testing
@testable import GlobeDictate

/// Never goes online.
@MainActor
private final class FakeUpdater: AppUpdater {
    var availableVersion: String? { didSet { onChange() } }
    var checksAutomatically = true { didSet { onChange() } }
    var notice: String? { didSet { onChange() } }
    var onChange: () -> Void = {}
    var checks = 0

    func check() { checks += 1 }
}

@MainActor
@Suite struct UpdateMenuTests {
    private let controller: StatusItemController
    private let updater = FakeUpdater()

    init() {
        _ = NSApplication.shared
        controller = StatusItemController(mask: nil)
    }

    private var titles: [String] {
        controller.menuNeedsUpdate(controller.menu)
        return controller.menu.items.map(\.title)
    }

    private func click(_ title: String) throws {
        controller.menu.performActionForItem(at: try #require(titles.firstIndex(of: title)))
    }

    @Test func buildWithoutFeedSaysNothingAboutUpdates() {
        #expect(!titles.contains(Text.menuCheckForUpdates()))
        #expect(!titles.contains(Text.menuCheckAutomatically()))
    }

    @Test func newVersionIsTheFirstItemAndOpensTheUpdate() throws {
        controller.updater = updater
        #expect(titles.first == Text.stateLoading())
        updater.availableVersion = "0.0.6"
        #expect(titles.first == "Update available: 0.0.6…")
        #expect(updater.checks == 0)
        try click("Update available: 0.0.6…")
        #expect(updater.checks == 1)
        updater.availableVersion = nil
        #expect(titles.first == Text.stateLoading())
    }

    /// Whatever the updater waits for takes the place of the offer, and there is nothing to click.
    @Test func menuSaysWhatTheUpdaterWaitsFor() throws {
        controller.updater = updater
        updater.availableVersion = "0.0.6"
        updater.notice = Text.updateWaiting()
        #expect(titles.first == Text.updateWaiting())
        #expect(controller.menu.items.first?.isEnabled == false)
        #expect(!titles.contains(Text.menuUpdateAvailable("0.0.6")))
        updater.notice = nil
        #expect(titles.first == Text.menuUpdateAvailable("0.0.6"))
    }

    @Test func checksCanBeStartedAndSwitchedOff() throws {
        controller.updater = updater
        try click(Text.menuCheckForUpdates())
        #expect(updater.checks == 1)
        func automatic() -> NSMenuItem? {
            controller.menuNeedsUpdate(controller.menu)
            return controller.menu.items.first { $0.title == Text.menuCheckAutomatically() }
        }
        #expect(automatic()?.state == .on)
        try click(Text.menuCheckAutomatically())
        #expect(!updater.checksAutomatically)
        #expect(automatic()?.state == .off)
    }
}

@MainActor
@Suite struct RestartGateTests {
    private let gate = RestartGate(calm: 0.4)

    @Test func restartsAtOnceWhenNothingIsGoingOn() {
        #expect(!gate.postpones { Issue.record("the caller restarts itself") })
        #expect(gate.allowsQuitting {})
    }

    @Test func waitsUntilTheDictationIsOver() async throws {
        var isBusy = true, restarts = 0
        gate.isBusy = { isBusy }
        #expect(gate.postpones { restarts += 1 })
        try await Task.sleep(for: .seconds(0.8))
        #expect(restarts == 0)
        isBusy = false
        #expect(await eventually { restarts == 1 })
        try await Task.sleep(for: .seconds(0.6))
        #expect(restarts == 1)
    }

    @Test func shortPauseBetweenDictationsIsNotTheEnd() async throws {
        var pauseUntil = Date.distantFuture, restarts = 0
        let start = Date.now
        // Busy, free for less than `calm`, busy again, then free.
        gate.isBusy = {
            let time = Date.now.timeIntervalSince(start)
            return time < 0.3 || (0.6..<1.5).contains(time)
        }
        #expect(gate.postpones { restarts += 1; pauseUntil = .now })
        #expect(await eventually { restarts == 1 })
        #expect(pauseUntil.timeIntervalSince(start) >= 1.5)
    }

    /// The new recording began after the restart had been released.
    @Test func quitThatBelongsToTheRestartWaitsToo() async {
        var isBusy = false, quits = 0
        gate.isBusy = { isBusy }
        #expect(!gate.postpones {})
        isBusy = true
        #expect(!gate.allowsQuitting { quits += 1 })
        isBusy = false
        #expect(await eventually { quits == 1 })
        #expect(gate.allowsQuitting {})
    }

    @Test func usersOwnQuitNeverWaits() {
        gate.isBusy = { true }
        #expect(gate.allowsQuitting {})
        #expect(gate.postpones {})
        // Still waiting: whoever quits now is the user.
        #expect(gate.allowsQuitting {})
    }

    @Test func failedUpdateIsForgotten() async throws {
        var isBusy = true
        gate.isBusy = { isBusy }
        #expect(gate.postpones { Issue.record("there is no update any more") })
        gate.reset()
        isBusy = false
        try await Task.sleep(for: .seconds(0.8))
        isBusy = true
        #expect(gate.allowsQuitting {})
    }
}

/// The part that talks to Sparkle, without ever starting it.
@MainActor
@Suite final class SparkleUpdaterTests {
    private static let noFeed = Bundle.main
    /// Nobody answers there, should a test go online by mistake.
    private let bundle = SparkleUpdaterTests.makeBundle(feed: "http://127.0.0.1:9/appcast.xml")

    deinit { try? FileManager.default.removeItem(at: bundle.bundleURL) }

    private static func makeBundle(feed: String) -> Bundle {
        let folder = FileManager.default.temporaryDirectory.appending(path: "updater-\(UUID().uuidString).app")
        let contents = folder.appending(path: "Contents")
        try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "local.globedictate.unit-test", "CFBundleVersion": "0.0.1",
            "CFBundlePackageType": "APPL", "SUFeedURL": feed, "SUEnableAutomaticChecks": true,
        ]
        (plist as NSDictionary).write(to: contents.appending(path: "Info.plist"), atomically: true)
        return Bundle(url: folder)!
    }

    @Test func buildWithoutFeedHasNoUpdater() {
        #expect(SparkleUpdater(gate: RestartGate(), bundle: Self.noFeed) == nil)
    }

    @Test func versionIsShownUntilTheUserDecides() throws {
        let updater = try #require(SparkleUpdater(gate: RestartGate(), bundle: bundle))
        let sparkle = SPUUpdater(
            hostBundle: bundle, applicationBundle: bundle,
            userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: nil
        )
        var changes = 0
        updater.onChange = { changes += 1 }
        updater.found("0.0.6")
        #expect(updater.availableVersion == "0.0.6")
        #expect(changes == 1)
        updater.userChose(.install)
        #expect(updater.availableVersion == "0.0.6")
        for choice in [SPUUserUpdateChoice.dismiss, .skip] {
            updater.found("0.0.6")
            updater.userChose(choice)
            #expect(updater.availableVersion == nil)
        }
        updater.found("0.0.6")
        updater.updaterDidNotFindUpdate(sparkle)
        #expect(updater.availableVersion == nil)
        // The daily check opens no window.
        #expect(!updater.standardUserDriverShouldHandleShowingScheduledUpdate(SUAppcastItem.empty(), andInImmediateFocus: true))
    }

    @Test func sparkleAsksBeforeItRestarts() throws {
        let gate = RestartGate()
        gate.isBusy = { true }
        let updater = try #require(SparkleUpdater(gate: gate, bundle: bundle))
        let sparkle = SPUUpdater(
            hostBundle: bundle, applicationBundle: bundle,
            userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: updater
        )
        // Through Objective-C, as Sparkle does it: a misspelt method would never be called.
        #expect(updater.responds(to: NSSelectorFromString("updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:")))
        #expect(updater.responds(to: NSSelectorFromString("updater:userDidMakeChoice:forUpdate:state:")))
        #expect(updater.responds(to: NSSelectorFromString("updater:didFinishUpdateCycleForUpdateCheck:error:")))
        #expect(updater.updater(sparkle, shouldPostponeRelaunchForUpdate: SUAppcastItem.empty()) {})
        #expect(updater.notice == Text.updateWaiting())
        updater.updater(sparkle, didFinishUpdateCycleFor: .updates, error: nil)
        #expect(updater.notice == nil)
    }

    @Test func checkSaysSoIfTheUpdaterCannotStart() throws {
        // Without a public key Sparkle refuses.
        let updater = try #require(SparkleUpdater(gate: RestartGate(), bundle: bundle))
        var failures = 0
        updater.showFailure = { failures += 1 }
        updater.check()
        #expect(failures == 1)
        #expect(updater.notice == nil)
    }
}

/// Sparkle's real daily check, against a server in this process.
@MainActor
@Suite(.serialized) final class SparkleCheckTests {
    private nonisolated static let id = "local.globedictate.unit-test-check"
    private let folder = FileManager.default.temporaryDirectory.appending(path: "updater-\(UUID().uuidString).app")
    /// Sparkle's preferences, for this test alone. Sparkle notes the time of a check when it is over,
    /// which can be after its test; in shared preferences the next test's check would not be due.
    private var preferences: String { folder.path + "/preferences" }
    private let cookies = HTTPCookieStorage.shared
    private let policy = HTTPCookieStorage.shared.cookieAcceptPolicy

    init() {
        _ = NSApplication.shared
    }

    deinit {
        cookies.cookieAcceptPolicy = policy
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeUpdater(feed: URL) throws -> SparkleUpdater {
        let contents = folder.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": Self.id, "CFBundleVersion": "0.0.1", "CFBundleShortVersionString": "0.0.1",
            "CFBundlePackageType": "APPL", "SUFeedURL": feed.appending(path: "appcast.xml").absoluteString,
            "SUEnableAutomaticChecks": true, "SUAllowsAutomaticUpdates": false, "SUDefaultsDomain": preferences,
            "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
        ]
        (plist as NSDictionary).write(to: contents.appending(path: "Info.plist"), atomically: true)
        let bundle = try #require(Bundle(url: folder))
        return try #require(SparkleUpdater(gate: RestartGate(), bundle: bundle))
    }

    private func feed(_ version: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <title>\(version)</title><sparkle:version>\(version)</sparkle:version>
        <enclosure url="http://127.0.0.1:9/a.dmg" length="1" type="application/octet-stream" sparkle:edSignature="AA=="/>
        </item></channel></rss>
        """.utf8)
    }

    /// The next daily check, now.
    private func checkAgain(_ updater: SparkleUpdater) async {
        #expect(await eventually { !updater.updater.sessionInProgress })
        updater.updater.checkForUpdatesInBackground()
    }

    @Test func dailyChecksCannotBeToldApart() async throws {
        let server = try LocalFileServer(files: ["appcast.xml": feed("0.0.1")])
        server.add(headers: "Set-Cookie: _octo=GH1.1.12345; Max-Age=31536000; Path=/\r\nETag: \"one-mac\"\r\n")
        let url = await server.start()
        defer { server.stop() }
        // Left by an earlier run.
        cookies.cookieAcceptPolicy = .always
        let old = HTTPCookie(properties: [
            .name: "old", .value: "1", .domain: "127.0.0.1", .path: "/", .expires: Date.now + 3_600,
        ])
        cookies.setCookie(try #require(old))
        #expect(cookies.cookies(for: url)?.isEmpty == false)

        let updater = try makeUpdater(feed: url)
        #expect(updater.start())
        #expect(await eventually { server.requestHeads.count == 1 })
        await checkAgain(updater)
        #expect(await eventually { server.requestHeads.count == 2 })
        #expect(await eventually { !updater.updater.sessionInProgress })
        #expect(cookies.cookies(for: url)?.isEmpty != false)

        let heads = server.requestHeads
        #expect(heads.first == heads.last)
        let names = Set(heads.flatMap { $0.components(separatedBy: "\r\n").dropFirst().compactMap { $0.split(separator: ":").first?.lowercased() } })
        #expect(names.isSubset(of: ["host", "accept", "accept-language", "accept-encoding", "connection", "user-agent"]), "\(names)")
        #expect(heads[0].contains("Accept-Language: en\r\n"))
        #expect(heads[0].contains("User-Agent: GlobeDictate\r\n"))
    }

    /// Unless the user has answered, which here never happens.
    @Test func laterCheckReplacesOrWithdrawsTheVersion() async throws {
        let server = try LocalFileServer(files: ["appcast.xml": feed("0.0.6")])
        let updater = try makeUpdater(feed: await server.start())
        defer { server.stop() }
        updater.start()
        #expect(await eventually { updater.availableVersion == "0.0.6" })
        server.replace("appcast.xml", with: feed("0.0.7"))
        await checkAgain(updater)
        #expect(await eventually { updater.availableVersion == "0.0.7" })
        // Offline is no reason to forget it.
        server.behave(.status(500))
        await checkAgain(updater)
        #expect(await eventually { server.requestHeads.count == 3 })
        #expect(await eventually { !updater.updater.sessionInProgress })
        #expect(updater.availableVersion == "0.0.7")
        server.replace("appcast.xml", with: feed("0.0.1"))
        await checkAgain(updater)
        #expect(await eventually { updater.availableVersion == nil })
    }

    /// Counts the checks for the user. At any other moment Sparkle would ignore them.
    private func countChecks(of updater: SparkleUpdater) -> () -> Int {
        var shown = 0
        updater.checkInWindow = { [unowned updater] in
            #expect(updater.updater.canCheckForUpdates && !updater.updater.sessionInProgress)
            shown += 1
        }
        return { shown }
    }

    /// The click comes while the daily check still runs.
    @Test func clickDuringACheckIsNotLost() async throws {
        let server = try LocalFileServer(files: ["appcast.xml": feed("0.0.6")])
        let updater = try makeUpdater(feed: await server.start())
        defer { server.stop() }
        server.behave(.held)
        let shown = countChecks(of: updater)
        updater.start()
        #expect(await eventually { server.requestHeads.count == 1 })
        #expect(!updater.updater.canCheckForUpdates)
        updater.check()
        #expect(updater.notice == Text.updateChecking())
        #expect(shown() == 0)
        server.release()
        #expect(await eventually { shown() == 1 })
        #expect(updater.availableVersion == "0.0.6")
        #expect(updater.notice == nil)
        #expect(await eventually { !updater.updater.sessionInProgress })
        #expect(shown() == 1)
        #expect(server.requestHeads.count == 1)
    }

    /// The click comes just when Sparkle closes itself to it, to find out whether a check is due.
    @Test(arguments: [true, false]) func clickWhileSparkleGetsReadyIsNotLost(isCheckDue: Bool) async throws {
        let server = try LocalFileServer(files: ["appcast.xml": feed("0.0.6")])
        let updater = try makeUpdater(feed: await server.start())
        defer { server.stop() }
        if !isCheckDue { UserDefaults(suiteName: preferences)?.set(Date.now, forKey: "SULastCheckTime") }
        let shown = countChecks(of: updater)
        updater.start()
        var clicks = 0
        let click = updater.updater.observe(\.canCheckForUpdates) { _, _ in
            MainActor.assumeIsolated {
                guard clicks == 0, !updater.updater.canCheckForUpdates else { return }
                clicks += 1
                updater.check()
                #expect(updater.notice == Text.updateChecking())
            }
        }
        #expect(await eventually { shown() == 1 })
        click.invalidate()
        #expect(clicks == 1)
        #expect(updater.notice == nil)
        #expect(server.requestHeads.count == (isCheckDue ? 1 : 0))
        #expect(await eventually { !updater.updater.sessionInProgress })
        #expect(shown() == 1)
    }
}

struct MessageAfterRestartTests {
    @Test func isShownOnce() {
        // Those of the test program.
        let defaults = UserDefaults.standard
        #expect(MessageAfterRestart.take(from: defaults) == nil)
        MessageAfterRestart.leave("on the clipboard", in: defaults)
        MessageAfterRestart.leave(nil, in: defaults)
        #expect(MessageAfterRestart.take(from: defaults) == "on the clipboard")
        #expect(MessageAfterRestart.take(from: defaults) == nil)
    }
}

struct SparkleTextTests {
    /// A newer Sparkle may word a text differently, or have it in Turkish by itself.
    @Test func ourTurkishFillsRealGaps() throws {
        let resources = try #require(Bundle(for: SPUUpdater.self).resourceURL)
        func strings(_ url: URL) throws -> [String: String] {
            try #require(NSDictionary(contentsOf: url) as? [String: String])
        }
        let english = try strings(resources.appending(path: "Base.lproj/Sparkle.strings"))
        let turkish = try strings(resources.appending(path: "tr.lproj/Sparkle.strings"))
        let ours = try strings(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/sparkle/tr.strings").standardizedFileURL)
        #expect(!ours.isEmpty)
        for (key, text) in ours {
            #expect(english[key] != nil, "unknown: \(key)")
            #expect(turkish[key] == nil, "not needed: \(key)")
            #expect(text.contains("%") == key.contains("%"), "\(key)")
        }
    }
}

struct AppFolderTests {
    /// Tests and other programs without the app's identifier must not touch the app's files.
    @Test func onlyTheAppHasTheAppsFolder() {
        #expect(AppFolder.name(of: "local.globedictate") == "GlobeDictate")
        #expect(AppFolder.name(of: nil) == "GlobeDictate-unbundled")
        #expect(AppFolder.name(of: "com.apple.dt.xctest.tool") == "GlobeDictate-unbundled")
        #expect(AppFolder.name == "GlobeDictate-unbundled")
        #expect(!TemporaryRecordings.folder.path.hasSuffix("/GlobeDictate"))
        #expect(AppFolder.name(of: "local.globedictate.test") == "local.globedictate.test")
    }
}

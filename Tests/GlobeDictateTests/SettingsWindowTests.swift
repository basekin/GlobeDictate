import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Puts the real window on the screen for a moment. The user's settings are not touched.
@MainActor
@Suite(.serialized)
final class SettingsWindowTests {
    private var choices = SettingsWindow.Choices()
    private var changes = 0
    private var shortcut = "fn+M"
    private var model = WhisperModel.turbo
    private var downloaded: Set<WhisperModel> = [.turbo, .large]
    private var launchesAtLogin = false
    private var granted: Set<Permission> = [.microphone, .accessibility]
    private lazy var window = SettingsWindow(.init(
        waitingTextShortcut: { "fn+V" }, shortcut: { self.shortcut }, choices: { self.choices },
        keep: { self.choices = $0 }, model: { self.model }, isDownloaded: { self.downloaded.contains($0) },
        launchesAtLogin: { self.launchesAtLogin }, isGranted: { self.granted.contains($0) }
    ))

    init() {
        _ = NSApplication.shared
        window.onChange = { [weak self] in self?.changes += 1 }
    }

    private func select(_ index: Int, in button: NSPopUpButton) {
        button.selectItem(at: index)
        button.sendAction(button.action, to: button.target)
    }

    @Test func showsWhatIsKept() {
        choices = .init(unfinishedText: .clipboard, correctionTime: .atTheEnd, modelRest: .never)
        window.show()
        defer { window.close() }
        #expect(window.unfinishedText.titleOfSelectedItem == Text.settingsUnfinishedClipboard())
        #expect(window.correctionTime.titleOfSelectedItem == Text.settingsCorrectionsEnd())
        #expect(window.modelRest.titleOfSelectedItem == Text.settingsRestNever())
        #expect(window.modelRest.numberOfItems == ModelRest.allCases.count)
        #expect(changes == 0)
    }

    @Test func eachChangeIsKeptAtOnce() {
        window.show()
        defer { window.close() }
        select(1, in: window.unfinishedText)
        #expect(choices == .init(unfinishedText: .clipboard) && changes == 1)
        select(1, in: window.correctionTime)
        #expect(choices == .init(unfinishedText: .clipboard, correctionTime: .atTheEnd) && changes == 2)
        select(2, in: window.modelRest)
        #expect(choices.modelRest == .hour && changes == 3)
        // The same again is no change.
        select(2, in: window.modelRest)
        #expect(changes == 3)
    }

    @Test func lookCanBeChosen() {
        window.show()
        defer { window.close() }
        #expect(window.look.titleOfSelectedItem == Text.settingsLookSystem() && window.look.superview != nil)
        select(2, in: window.look)
        #expect(choices == .init(look: .dark) && changes == 1)
        select(1, in: window.look)
        #expect(choices == .init(look: .light) && changes == 2)
        select(0, in: window.look)
        #expect(choices == .init() && changes == 3)
    }

    @Test func lookGivesTheAppearance() {
        // nil: as the Mac is.
        #expect(Look.system.appearance == nil)
        #expect(Look.light.appearance?.name == .aqua)
        #expect(Look.dark.appearance?.name == .darkAqua)
    }

    @Test func opensAgainWithTheLatestChoices() {
        window.show()
        window.close()
        choices.modelRest = .hours3
        window.show()
        defer { window.close() }
        #expect(window.modelRest.titleOfSelectedItem == Text.settingsRestHours3())
    }

    private func click(_ button: NSButton) {
        // `performClick` waits in a loop of its own, which can end the test run.
        button.setNextState()
        button.sendAction(button.action, to: button.target)
    }

    @Test func checkboxesAreKeptAtOnce() {
        let updater = FakeUpdater()
        window.updater = updater
        window.onToggleLaunchAtLogin = { self.launchesAtLogin.toggle() }
        window.show()
        defer { window.close() }
        #expect(window.liveTyping.state == .on && window.correctionTime.isEnabled)
        click(window.liveTyping)
        #expect(!choices.typesLive && changes == 1 && !window.correctionTime.isEnabled)
        click(window.launchAtLogin)
        #expect(launchesAtLogin && window.launchAtLogin.state == .on)
        // macOS refuses: the box shows how it is.
        window.onToggleLaunchAtLogin = {}
        click(window.launchAtLogin)
        #expect(window.launchAtLogin.state == .on)
        #expect(window.checkAutomatically.state == .on && window.checkAutomatically.superview != nil)
        click(window.checkAutomatically)
        #expect(!updater.checksAutomatically)
    }

    @Test func buildWithoutFeedSaysNothingAboutUpdates() {
        window.show()
        defer { window.close() }
        #expect(window.checkAutomatically.superview == nil)
    }

    @Test func onlyDownloadedModelsCanBeChosen() {
        downloaded = [.turbo]
        window.onSelectModel = { self.model = $0 }
        window.show()
        defer { window.close() }
        let turbo = window.models[0], large = window.models[1]
        #expect(turbo.state == .on && large.state == .off && !large.isEnabled)
        #expect(large.title == Text.settingsModelNotDownloaded("large-v3"))
        downloaded = [.turbo, .large]
        window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        click(large)
        #expect(model == .large && large.state == .on && turbo.state == .off)
    }

    @Test func shortcutAndPermissionsAreShownAndLeadToTheirWindows() {
        granted = [.microphone]
        var log: [String] = []
        window.onChooseShortcut = { log.append("shortcut") }
        window.onCheckPermissions = { log.append("permissions") }
        window.show()
        defer { window.close() }
        #expect(window.shortcut.title == "fn+M…")
        #expect(window.missingPermissions.stringValue == Text.settingsPermissionsMissing(Text.permissionsAccessibility()))
        click(window.shortcut)
        click(window.permissions)
        #expect(log == ["shortcut", "permissions"])
        shortcut = "fn+K"
        granted = [.microphone, .accessibility]
        window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(window.shortcut.title == "fn+K…" && window.missingPermissions.stringValue == Text.permissionsGranted())
    }

    @Test func tabsShowTheirPageAndTheTopStaysInPlace() throws {
        window.show()
        defer { window.close() }
        let nsWindow = try #require(window.window)
        #expect(nsWindow.contentView === window.pages[.general])
        let top = nsWindow.frame.maxY, width = nsWindow.frame.width
        for tab in SettingsWindow.Tab.allCases {
            window.select(tab)
            #expect(nsWindow.contentView === window.pages[tab])
            #expect(nsWindow.toolbar?.selectedItemIdentifier?.rawValue == tab.rawValue)
            #expect(nsWindow.frame.maxY == top && nsWindow.frame.width == width)
        }
        // It opens again where the user was.
        window.close()
        window.show()
        #expect(window.tab == .model && nsWindow.contentView === window.pages[.model])
    }

    /// Pages narrower than the window leave the spare room at the right, not between names and controls.
    @Test func controlsStandCloseToTheirNames() throws {
        window.show()
        defer { window.close() }
        let nsWindow = try #require(window.window)
        for (tab, control) in [
            (SettingsWindow.Tab.general, window.look as NSView), (.dictation, window.unfinishedText),
            (.model, window.modelRest),
        ] {
            window.select(tab)
            nsWindow.layoutIfNeeded()
            let page = try #require(window.pages[tab])
            let grid = try #require(page.subviews.compactMap { $0 as? NSGridView }.first)
            let names = (0..<grid.numberOfRows).compactMap { grid.cell(atColumnIndex: 0, rowIndex: $0).contentView }
            let end = names.map { $0.convert(CGPoint(x: $0.intrinsicContentSize.width, y: 0), to: page).x }.max()!
            let gap = control.convert(control.bounds, to: page).minX - end
            #expect(gap > 0 && gap < 20, "\(tab): \(gap)")
        }
    }

    @Test func explanationNamesTheShortcutOfTheWaitingText() {
        window.show()
        defer { window.close() }
        #expect(window.unfinishedTextWhy.text == Text.settingsUnfinishedWhy("fn+V"))
        #expect(window.unfinishedTextWhy.label.stringValue == window.unfinishedTextWhy.text)
    }

    @Test func explanationOpensOnceAndGoesWithItsPage() async {
        window.show()
        defer { window.close() }
        window.select(.dictation)
        let info = window.unfinishedTextWhy
        for _ in 0..<2 { info.sendAction(info.action, to: info.target) }
        #expect(await eventually { info.label.window != nil && info.label.frame.height > 20 })
        window.select(.general)
        #expect(!info.isExplaining)
        // And again, however it went.
        window.select(.dictation)
        info.sendAction(info.action, to: info.target)
        #expect(await eventually { info.isExplaining })
    }
}

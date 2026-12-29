import AppKit
import GlobeDictateCore

/// Everything about the app that the user can choose. A choice is kept at once.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    enum Tab: String, CaseIterable {
        case general, dictation, model
    }

    struct Choices: Equatable {
        var look = Look.system
        var typesLive = true
        var unfinishedText = UnfinishedText.waits
        var correctionTime = CorrectionTime.whileSpeaking
        var modelRest = ModelRest.minutes30
    }

    /// What it needs from the rest of the app; replaced in tests.
    struct Surroundings {
        /// The name of the shortcut that types the waiting text.
        /// nil if there is none, and only the menu types the text.
        var waitingTextShortcut: () -> String?
        /// The name of the shortcut for dictating.
        var shortcut: () -> String
        var choices: () -> Choices = { .kept }
        var keep: (Choices) -> Void = { Choices.kept = $0 }
        var model: () -> WhisperModel = { .selected }
        var isDownloaded: (WhisperModel) -> Bool = { $0.isDownloaded }
        var launchesAtLogin: () -> Bool = { LaunchAtLogin.isEnabled }
        var isGranted: (Permission) -> Bool = { $0.isGranted }
    }

    /// Called after a choice was changed and kept.
    var onChange: () -> Void = {}
    /// These are kept by others.
    var onChooseShortcut: () -> Void = {}
    var onSelectModel: (WhisperModel) -> Void = { _ in }
    var onToggleLaunchAtLogin: () -> Void = {}
    var onCheckPermissions: () -> Void = {}
    /// nil if this build cannot be updated; nothing is said about updates then. Set it before the first `show`.
    var updater: AppUpdater?

    private(set) var window: NSWindow?
    let look = NSPopUpButton()
    let shortcut = NSButton()
    let launchAtLogin = NSButton(checkboxWithTitle: Text.settingsLaunchAtLogin(), target: nil, action: nil)
    let checkAutomatically = NSButton(checkboxWithTitle: Text.settingsCheckAutomatically(), target: nil, action: nil)
    let permissions = NSButton()
    let missingPermissions = NSTextField(labelWithString: "")
    let liveTyping = NSButton(checkboxWithTitle: Text.settingsLiveTyping(), target: nil, action: nil)
    let unfinishedText = NSPopUpButton()
    let correctionTime = NSPopUpButton()
    let models = WhisperModel.allCases.map { NSButton(radioButtonWithTitle: $0.title, target: nil, action: nil) }
    let modelRest = NSPopUpButton()
    let unfinishedTextWhy = InfoButton()
    private(set) var tab = Tab.general
    private(set) var pages: [Tab: NSView] = [:]
    private let surroundings: Surroundings
    private var focus = FocusLoan()

    init(_ surroundings: Surroundings) {
        self.surroundings = surroundings
    }

    func show() {
        unfinishedTextWhy.text = surroundings.waitingTextShortcut().map { Text.settingsUnfinishedWhy($0) }
            ?? Text.settingsUnfinishedWhyMenu()
        if window == nil { window = makeWindow() }
        refresh()
        select(tab)
        if let window { focus.take(for: window) }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        focus.giveBack()
    }

    /// The user may come back from the shortcut, the permissions or System Settings.
    func windowDidBecomeKey(_ notification: Notification) {
        refresh()
    }

    /// The window keeps its place on the screen and only gets as high as the page needs.
    func select(_ tab: Tab) {
        self.tab = tab
        guard let window, let page = pages[tab] else { return }
        window.toolbar?.selectedItemIdentifier = tab.item
        let size = CGSize(width: pages.values.map(\.fittingSize.width).max() ?? 0, height: page.fittingSize.height)
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
        frame.origin = CGPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if window.contentView !== page { window.contentView = page }
        window.setFrame(frame, display: true)
    }

    // MARK: - Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Tab.allCases.map(\.item) }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Tab.allCases.map(\.item) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Tab.allCases.map(\.item) }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = Tab(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(tabClicked)
        return item
    }

    @objc private func tabClicked(_ sender: NSToolbarItem) {
        Tab(rawValue: sender.itemIdentifier.rawValue).map(select)
    }

    // MARK: - Actions

    @objc private func changed() {
        let new = Choices(
            look: Look.allCases[look.indexOfSelectedItem],
            typesLive: liveTyping.state == .on,
            unfinishedText: UnfinishedText.allCases[unfinishedText.indexOfSelectedItem],
            correctionTime: CorrectionTime.allCases[correctionTime.indexOfSelectedItem],
            modelRest: ModelRest.allCases[modelRest.indexOfSelectedItem]
        )
        guard new != surroundings.choices() else { return }
        surroundings.keep(new)
        refresh()
        onChange()
    }

    @objc private func chooseShortcut() { onChooseShortcut() }
    @objc private func checkPermissions() { onCheckPermissions() }

    @objc private func toggleLaunchAtLogin() {
        onToggleLaunchAtLogin()
        // macOS may have refused.
        refresh()
    }

    @objc private func toggleAutomaticChecks() {
        updater?.checksAutomatically = checkAutomatically.state == .on
    }

    @objc private func selectModel(_ sender: NSButton) {
        guard let index = models.firstIndex(of: sender) else { return }
        onSelectModel(WhisperModel.allCases[index])
        refresh()
    }

    // MARK: - View

    private func refresh() {
        let choices = surroundings.choices()
        look.selectItem(at: Look.allCases.firstIndex(of: choices.look)!)
        liveTyping.state = choices.typesLive ? .on : .off
        unfinishedText.selectItem(at: UnfinishedText.allCases.firstIndex(of: choices.unfinishedText)!)
        correctionTime.selectItem(at: CorrectionTime.allCases.firstIndex(of: choices.correctionTime)!)
        // Nothing is typed that could be corrected.
        correctionTime.isEnabled = choices.typesLive
        modelRest.selectItem(at: ModelRest.allCases.firstIndex(of: choices.modelRest)!)

        shortcut.title = surroundings.shortcut() + "…"
        launchAtLogin.state = surroundings.launchesAtLogin() ? .on : .off
        checkAutomatically.state = updater?.checksAutomatically == true ? .on : .off
        let missing = Permission.allCases.filter { !surroundings.isGranted($0) }.map(\.title)
        missingPermissions.stringValue = missing.isEmpty
            ? Text.permissionsGranted() : Text.settingsPermissionsMissing(missing.joined(separator: ", "))
        missingPermissions.textColor = missing.isEmpty ? .secondaryLabelColor : .systemRed
        for (model, button) in zip(WhisperModel.allCases, models) {
            let isDownloaded = surroundings.isDownloaded(model)
            button.title = isDownloaded ? model.title : Text.settingsModelNotDownloaded(model.title)
            button.isEnabled = isDownloaded
            button.state = model == surroundings.model() ? .on : .off
        }
    }

    private func makeWindow() -> NSWindow {
        look.addItems(withTitles: Look.allCases.map(\.title))
        unfinishedText.addItems(withTitles: UnfinishedText.allCases.map(\.title))
        correctionTime.addItems(withTitles: CorrectionTime.allCases.map(\.title))
        modelRest.addItems(withTitles: ModelRest.allCases.map(\.title))
        for button in [look, liveTyping, unfinishedText, correctionTime, modelRest] { connect(button, #selector(changed)) }
        for button in models { connect(button, #selector(selectModel)) }
        connect(launchAtLogin, #selector(toggleLaunchAtLogin))
        connect(checkAutomatically, #selector(toggleAutomaticChecks))
        connect(shortcut, #selector(chooseShortcut))
        connect(permissions, #selector(checkPermissions))
        shortcut.bezelStyle = .rounded
        permissions.bezelStyle = .rounded
        permissions.title = Text.settingsCheckPermissions()

        // Radio buttons of one view belong together.
        let modelList = NSStackView(views: models)
        modelList.orientation = .vertical
        modelList.alignment = .leading
        modelList.spacing = 6
        for button in models { button.setAccessibilityHelp(Text.settingsModel()) }
        pages = [
            .general: makePage(
                [launchAtLogin] + (updater == nil ? [] : [checkAutomatically]),
                [
                    (Text.settingsLook(), [look]), (Text.settingsShortcut(), [shortcut]),
                    (Text.settingsPermissions(), [permissions, missingPermissions]),
                ]
            ),
            .dictation: makePage(
                [makeLine([liveTyping, InfoButton(Text.settingsLiveTypingWhy())])],
                [
                    (Text.settingsCorrections(), [correctionTime, InfoButton(Text.settingsCorrectionsWhy())]),
                    (Text.settingsUnfinished(), [unfinishedText, unfinishedTextWhy]),
                ]
            ),
            .model: makePage([], [
                (Text.settingsModel(), [modelList]),
                (Text.settingsRest(), [modelRest, InfoButton(Text.settingsRestWhy())]),
            ]),
        ]

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = Text.settingsTitle()
        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        select(tab)
        window.center()
        return window
    }

    private func connect(_ button: NSButton, _ action: Selector) {
        button.target = self
        button.action = action
    }

    /// The checkboxes, and below them the names of the other settings with their controls in two columns.
    private func makePage(_ checkboxes: [NSView], _ rows: [(name: String, controls: [NSView])]) -> NSView {
        let names = rows.map { NSTextField(labelWithString: $0.name + ":") }
        let grid = NSGridView(views: zip(names, rows).map { name, row in
            row.controls[0].setAccessibilityLabel(row.name)
            return [name, makeLine(row.controls)]
        })
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.rowAlignment = .firstBaseline
        // Otherwise the spare room of a page may end up between the names and the controls.
        grid.column(at: 0).width = names.map(\.fittingSize.width).max()?.rounded(.up) ?? 0
        let page = NSStackView(views: checkboxes + [grid])
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8
        if let last = checkboxes.last { page.setCustomSpacing(16, after: last) }
        page.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 22, right: 24)
        // The stack only keeps to its right inset if nothing is wider.
        for view in page.arrangedSubviews {
            view.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -24).isActive = true
        }
        return page
    }

    private func makeLine(_ views: [NSView]) -> NSView {
        let line = NSStackView(views: views)
        line.spacing = 6
        return line
    }
}

private extension SettingsWindow.Tab {
    var item: NSToolbarItem.Identifier { .init(rawValue) }

    var title: String {
        switch self {
        case .general: Text.settingsGeneral()
        case .dictation: Text.settingsDictation()
        case .model: Text.settingsModel()
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .dictation: "waveform"
        case .model: "cpu"
        }
    }
}

extension SettingsWindow.Choices {
    /// The ones the app goes by.
    static var kept: Self {
        get {
            .init(
                look: .selected, typesLive: LiveTypingSetting.isOn, unfinishedText: .selected,
                correctionTime: .selected, modelRest: .selected
            )
        }
        set {
            Look.selected = newValue.look
            LiveTypingSetting.isOn = newValue.typesLive
            UnfinishedText.selected = newValue.unfinishedText
            CorrectionTime.selected = newValue.correctionTime
            ModelRest.selected = newValue.modelRest
        }
    }
}

private extension Permission {
    var title: String {
        switch self {
        case .microphone: Text.permissionsMicrophone()
        case .accessibility: Text.permissionsAccessibility()
        }
    }
}

private extension Look {
    var title: String {
        switch self {
        case .system: Text.settingsLookSystem()
        case .light: Text.settingsLookLight()
        case .dark: Text.settingsLookDark()
        }
    }
}

private extension UnfinishedText {
    var title: String {
        switch self {
        case .waits: Text.settingsUnfinishedWaits()
        case .clipboard: Text.settingsUnfinishedClipboard()
        }
    }
}

private extension CorrectionTime {
    var title: String {
        switch self {
        case .whileSpeaking: Text.settingsCorrectionsSpeaking()
        case .atTheEnd: Text.settingsCorrectionsEnd()
        }
    }
}

private extension ModelRest {
    var title: String {
        switch self {
        case .minutes15: Text.settingsRest15()
        case .minutes30: Text.settingsRest30()
        case .hour: Text.settingsRestHour()
        case .hours3: Text.settingsRestHours3()
        case .never: Text.settingsRestNever()
        }
    }
}

import AppKit
import GlobeDictateCore

/// The menu bar icon and its menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    struct Status: Equatable {
        var state: AppState = .loading
        var isRecording = false
        /// The recording goes on without the keys.
        var isHandsFree = false
        var shortcut = Shortcut.standard.name()
        /// Why the shortcut does nothing.
        var shortcutProblem: String?
        /// The model has to be downloaded before anything else can happen.
        var isModelMissing = false
        /// The model could not be loaded, and the app can check and repair its files.
        var isModelRepairable = false
        /// Shown under the state line, one line each.
        var problems: [String] = []
    }

    /// The menu is about to open; `status` may still be changed.
    var onOpen: () -> Void = {}
    var onSelectModel: (WhisperModel) -> Void = { _ in }
    var onFinishDictation: () -> Void = {}
    var onChooseShortcut: () -> Void = {}
    var onToggleLiveTyping: () -> Void = {}
    var onToggleLaunchAtLogin: () -> Void = {}
    var onCheckPermissions: () -> Void = {}
    var onRestart: () -> Void = {}
    /// To download a missing model or repair a damaged one.
    var onDownloadModel: () -> Void = {}
    /// Opens a page in the browser.
    var openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var status = Status() {
        didSet { if status != oldValue { statusChanged() } }
    }

    /// nil if this build cannot be updated; the menu then says nothing about updates.
    var updater: AppUpdater? {
        didSet {
            updater?.onChange = { [weak self] in self?.statusChanged() }
            statusChanged()
        }
    }

    private static let maxTitleLength = 90
    static let supportPage = URL(string: "https://ko-fi.com/basekin")!

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    private var isOpen = false

    private var watcher: IconWatcher?

    /// nil without a map; the icon is then a plain globe symbol.
    private let icon: MenuIconAnimator?

    init(mask: LandMask?) {
        icon = mask.map { MenuIconAnimator(renderer: MenuIconRenderer(mask: $0)) }
        super.init()
        if let icon {
            icon.onImage = { [item] image in item.button?.image = image }
        } else {
            let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: "Globe Dictate")
            symbol?.isTemplate = true
            item.button?.image = symbol
        }
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusChanged()
        if let icon {
            watcher = IconWatcher(button: item.button) { [weak icon] in icon?.isSeen = $0 }
        }
    }

    /// The startup animation on the screen got to this phase.
    func follow(_ phase: StartupPhase) {
        icon?.follow(phase)
    }

    /// nil if the icon cannot be seen, for example behind the notch or while the menu bar is hidden.
    var landingSite: LandingSite? {
        guard icon != nil, let button = item.button, let cell = button.cell, let window = button.window,
              let screen = window.screen, window.occlusionState.contains(.visible)
        else { return nil }
        let frame = window.convertToScreen(button.convert(cell.imageRect(forBounds: button.bounds), to: nil))
        var notch: CGRect?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
        }
        guard OverlayPlacement.isInMenuBar(
            frame, screen: screen.frame, visibleFrame: screen.visibleFrame, notch: notch
        ) else { return nil }
        let isDark = button.effectiveAppearance.bestMatch(
            from: [.vibrantDark, .vibrantLight, .darkAqua, .aqua]
        ).map { $0 == .vibrantDark || $0 == .darkAqua } ?? true
        return LandingSite(
            centre: CGPoint(x: frame.midX, y: frame.midY), radius: MenuIconRenderer.globeRadius,
            spin: MenuIconAnimator.spin, tint: isDark ? .one : .zero, screen: screen
        )
    }

    /// Voice features while recording.
    func update(_ features: AudioFeatures) {
        icon?.update(features)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        onOpen()
        rebuild()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
    }

    private func statusChanged() {
        icon?.update(state: status.state, isRecording: status.isRecording)
        icon?.hasDot = updater?.availableVersion != nil
        item.button?.toolTip = (["Globe Dictate: \(stateText)"] + [updateText].compactMap { $0 }).joined(separator: "\n")
        if isOpen { rebuild() }
    }

    private var updateText: String? {
        updater?.notice ?? updater?.availableVersion.map { Text.menuUpdateAvailable($0) }
    }

    private var stateText: String {
        if status.isRecording {
            return status.isHandsFree ? Text.stateHandsFree(status.shortcut) : Text.stateListening()
        }
        if status.isModelMissing { return Text.stateModelMissing() }
        return switch status.state {
        case .loading: Text.stateLoading()
        // Without the shortcut it is not ready.
        case .ready: status.shortcutProblem ?? Text.stateReady(status.shortcut)
        case .listening: Text.stateListening()
        case .transcribing: Text.stateTranscribing()
        case .error(let reason): Text.stateError(reason)
        }
    }

    // MARK: - Menu

    private func rebuild() {
        menu.removeAllItems()
        if let updateText {
            // While it waits there is nothing to click.
            menu.addItem(updater?.notice == nil ? command(updateText, #selector(checkForUpdates)) : label(updateText))
            menu.addItem(.separator())
        }
        let state = stateText
        let problems = [status.shortcutProblem].compactMap { $0 }.filter { $0 != state } + status.problems
        for text in [state] + problems { menu.addItem(label(text)) }
        // Where the shortcut does not arrive, as in a password field, this is the way out.
        if status.isRecording, status.isHandsFree {
            menu.addItem(command(Text.menuFinishDictation(), #selector(finishDictation)))
        }
        if case .error = status.state { menu.addItem(command(Text.menuRestart(), #selector(restart))) }
        if status.isModelMissing { menu.addItem(command(Text.menuDownloadModel(), #selector(downloadModel))) }
        if status.isModelRepairable { menu.addItem(command(Text.menuRepairModel(), #selector(downloadModel))) }
        menu.addItem(.separator())
        menu.addItem(command(Text.menuShortcut(), #selector(chooseShortcut)))
        menu.addItem(modelItem())
        let live = command(Text.menuLiveTyping(), #selector(toggleLiveTyping))
        live.state = LiveTypingSetting.isOn ? .on : .off
        menu.addItem(live)
        let login = command(Text.menuLaunchAtLogin(), #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(command(Text.menuCheckPermissions(), #selector(checkPermissions)))
        menu.addItem(.separator())
        let support = command(Text.menuSupport(), #selector(openSupportPage))
        support.toolTip = Text.menuSupportWhy()
        menu.addItem(support)
        menu.addItem(.separator())
        if let version = Bundle.main.object(forInfoDictionaryKey: "GlobeDictateFullVersion") as? String {
            menu.addItem(label("Globe Dictate \(version)"))
        }
        if let updater {
            menu.addItem(command(Text.menuCheckForUpdates(), #selector(checkForUpdates)))
            let automatic = command(Text.menuCheckAutomatically(), #selector(toggleAutomaticChecks))
            automatic.state = updater.checksAutomatically ? .on : .off
            menu.addItem(automatic)
        }
        menu.addItem(command(Text.menuQuit(), #selector(quit)))
    }

    private func modelItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let selected = WhisperModel.selected
        for model in WhisperModel.allCases {
            let isDownloaded = model.isDownloaded
            let item = command(
                isDownloaded ? model.title : Text.menuModelNotDownloaded(model.title), #selector(selectModel(_:))
            )
            item.representedObject = model.rawValue
            item.state = model == selected ? .on : .off
            item.isEnabled = isDownloaded
            submenu.addItem(item)
        }
        let item = NSMenuItem(title: Text.menuModel(), action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private func label(_ text: String) -> NSMenuItem {
        let isLong = text.count > Self.maxTitleLength
        let item = NSMenuItem(
            title: isLong ? text.prefix(Self.maxTitleLength) + "…" : text, action: nil, keyEquivalent: ""
        )
        if isLong { item.toolTip = text }
        item.isEnabled = false
        return item
    }

    private func command(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let model = WhisperModel(rawValue: name) else { return }
        onSelectModel(model)
    }

    @objc private func finishDictation() { onFinishDictation() }
    @objc private func chooseShortcut() { onChooseShortcut() }
    @objc private func toggleLiveTyping() { onToggleLiveTyping() }
    @objc private func toggleLaunchAtLogin() { onToggleLaunchAtLogin() }
    @objc private func checkPermissions() { onCheckPermissions() }
    @objc private func restart() { onRestart() }
    @objc private func downloadModel() { onDownloadModel() }
    @objc private func openSupportPage() { openPage(Self.supportPage) }
    @objc private func checkForUpdates() { updater?.check() }
    @objc private func toggleAutomaticChecks() { updater?.checksAutomatically.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
}

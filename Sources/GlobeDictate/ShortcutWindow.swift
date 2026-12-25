import AppKit
import GlobeDictateCore

/// Shows the shortcut and lets the user choose another one.
@MainActor
final class ShortcutWindow: NSObject, NSWindowDelegate {
    /// What it needs from the rest of the app; replaced in tests.
    struct Surroundings {
        var shortcut: () -> Shortcut
        /// Tries to use the shortcut and keep it. The old one stays if this throws.
        var use: (Shortcut) throws -> Void
        /// The present shortcut does nothing until `endCapture` or `use`. The keys pressed with fn come this way.
        var beginCapture: (@escaping (UInt32, Shortcut.Modifiers) -> Void) -> Void
        var endCapture: () -> Void
    }

    private static let width: CGFloat = 380
    private static let escape: UInt32 = 53

    private(set) var isCapturing = false
    private(set) var window: NSWindow?
    let nameLabel = NSTextField(labelWithString: "")
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let changeButton = NSButton(title: "", target: nil, action: nil)
    private let resetButton = NSButton(title: "", target: nil, action: nil)
    private let surroundings: Surroundings
    private var monitor: Any?
    private var focus = FocusLoan()

    init(_ surroundings: Surroundings) {
        self.surroundings = surroundings
    }

    func show() {
        if window == nil { window = makeWindow() }
        if !isCapturing { refresh() }
        if let window { focus.take(for: window) }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        cancelCapture()
        focus.giveBack()
    }

    /// The keys belong to another window now.
    func windowDidResignKey(_ notification: Notification) {
        cancelCapture()
    }

    // MARK: - Choosing

    @objc func toggleCapture() {
        guard !isCapturing else { return cancelCapture() }
        window?.makeKeyAndOrderFront(nil)
        isCapturing = true
        surroundings.beginCapture { [weak self] code, modifiers in self?.pressed(code, modifiers) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        refresh()
    }

    @objc private func reset() {
        use(.standard)
    }

    /// Whether the key was meant for the choice.
    private func handle(_ event: NSEvent) -> Bool {
        guard isCapturing, let flags = event.cgEvent?.flags else { return false }
        // The rest of a key that was pressed before.
        if event.isARepeat { return true }
        let code = UInt32(event.keyCode)
        pressed(code, Shortcut.Modifiers(flags, with: code))
        return true
    }

    func pressed(_ code: UInt32, _ modifiers: Shortcut.Modifiers) {
        guard isCapturing else { return }
        guard code != Self.escape else { return cancelCapture() }
        let new = KeyLayout.shortcut(code: code, modifiers: modifiers)
        if new.isAllowed {
            use(new)
        } else {
            hintLabel.stringValue = modifiers.contains(.command)
                ? Text.shortcutIsCommand(new.name()) : Text.shortcutNotAllowed(new.name())
        }
    }

    private func use(_ new: Shortcut) {
        stopListening()
        do {
            try surroundings.use(new)
            refresh()
        } catch {
            refresh()
            hintLabel.stringValue = error.localizedDescription
        }
    }

    private func cancelCapture() {
        guard isCapturing else { return }
        stopListening()
        surroundings.endCapture()
        refresh()
    }

    private func stopListening() {
        isCapturing = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    // MARK: - View

    private func refresh() {
        nameLabel.stringValue = isCapturing ? Text.shortcutPress() : surroundings.shortcut().name()
        nameLabel.textColor = isCapturing ? .secondaryLabelColor : .labelColor
        hintLabel.stringValue = isCapturing ? Text.shortcutPressHint() : ""
        changeButton.title = isCapturing ? Text.shortcutCancel() : Text.shortcutChange()
        resetButton.isEnabled = !isCapturing && surroundings.shortcut() != .standard
    }

    private func makeWindow() -> NSWindow {
        let inner = Self.width - 40
        nameLabel.font = .systemFont(ofSize: 24, weight: .medium)
        nameLabel.alignment = .center
        hintLabel.textColor = .secondaryLabelColor
        for (button, action) in [(changeButton, #selector(toggleCapture)), (resetButton, #selector(reset))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        resetButton.title = Text.shortcutReset()
        let uses = [Text.shortcutHold(), Text.shortcutDouble()].map { text in
            let label = NSTextField(wrappingLabelWithString: text)
            label.widthAnchor.constraint(equalToConstant: inner).isActive = true
            return label
        }
        let buttons = NSStackView()
        buttons.setViews([resetButton, changeButton], in: .trailing)
        let stack = NSStackView(views: [nameLabel, hintLabel] + uses + [buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: Self.width),
            nameLabel.widthAnchor.constraint(equalToConstant: inner),
            hintLabel.widthAnchor.constraint(equalToConstant: inner),
            // The window keeps its size while the texts change.
            hintLabel.heightAnchor.constraint(equalToConstant: 34),
            buttons.widthAnchor.constraint(equalToConstant: inner),
        ])

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = Text.shortcutTitle()
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
}

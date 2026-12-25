import AppKit
import GlobeDictateCore

/// Explains the missing permissions and leads to the place where they are given.
@MainActor
final class PermissionsWindow: NSObject, NSWindowDelegate {
    /// Called when a permission is granted while the window is open.
    var onGranted: (Permission) -> Void = { _ in }

    var isVisible: Bool { window?.isVisible == true }

    /// The name of the shortcut, for the explanation.
    var shortcut = Shortcut.standard.name()

    private let isGranted: (Permission) -> Bool
    private let intro = NSTextField(wrappingLabelWithString: "")
    private var window: NSWindow?
    private var rows: [PermissionRow] = []
    private var timer: Timer?
    /// The window was opened because something was missing, so it goes away once nothing is.
    private var closesWhenAllGranted = false
    private var focus = FocusLoan()

    init(isGranted: @escaping (Permission) -> Bool = { $0.isGranted }) {
        self.isGranted = isGranted
    }

    func show() {
        intro.stringValue = Text.permissionsIntro(shortcut)
        if window == nil { window = makeWindow() }
        if let window, let content = window.contentView { window.setContentSize(content.fittingSize) }
        refresh()
        if timer == nil {
            // macOS does not announce a change, so look while the window is open.
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookAgain() }
            }
        }
        closesWhenAllGranted = !areAllGranted
        if let window { focus.take(for: window) }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        focus.giveBack()
    }

    private var areAllGranted: Bool { Permission.allCases.allSatisfy(isGranted) }

    private func lookAgain() {
        refresh()
        if closesWhenAllGranted, areAllGranted { close() }
    }

    private func refresh() {
        for row in rows where row.refresh() { onGranted(row.permission) }
    }

    private func makeWindow() -> NSWindow {
        rows = [
            PermissionRow(
                .microphone, isGranted: isGranted, title: Text.permissionsMicrophone(),
                explanation: Text.permissionsMicrophoneWhy()
            ),
            PermissionRow(
                .accessibility, isGranted: isGranted, title: Text.permissionsAccessibility(),
                explanation: Text.permissionsAccessibilityWhy()
            ),
        ]
        let stack = NSStackView(views: [intro] + rows.map(\.view))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.widthAnchor.constraint(equalToConstant: 460).isActive = true

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = Text.permissionsTitle()
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
}

@MainActor
private final class PermissionRow {
    let permission: Permission
    let view: NSView
    private let isGranted: (Permission) -> Bool
    private let button: NSButton
    private var wasGranted: Bool?

    init(
        _ permission: Permission, isGranted: @escaping (Permission) -> Bool, title: String, explanation: String
    ) {
        self.permission = permission
        self.isGranted = isGranted
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let text = NSTextField(wrappingLabelWithString: explanation)
        text.textColor = .secondaryLabelColor
        text.widthAnchor.constraint(equalToConstant: 290).isActive = true
        let labels = NSStackView(views: [heading, text])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        button = NSButton(title: "", target: nil, action: nil)
        let row = NSStackView(views: [labels, button])
        row.spacing = 16
        view = row
        button.target = self
        button.action = #selector(request)
    }

    @objc private func request() {
        permission.request()
    }

    /// Updates the button; true if the permission has just been granted.
    func refresh() -> Bool {
        let isGranted = isGranted(permission)
        defer { wasGranted = isGranted }
        guard isGranted != wasGranted else { return false }
        button.title = isGranted ? Text.permissionsGranted() : Text.permissionsGrant()
        button.isEnabled = !isGranted
        return isGranted && wasGranted == false
    }
}

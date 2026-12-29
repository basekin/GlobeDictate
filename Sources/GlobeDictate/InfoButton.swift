import AppKit
import GlobeDictateCore

/// A small ⓘ that explains the setting next to it, as soon as the pointer is over it or on a click.
@MainActor
final class InfoButton: NSButton {
    private static let textWidth: CGFloat = 240

    var text: String {
        didSet {
            label.stringValue = text
            setAccessibilityHelp(text)
        }
    }

    let label: NSTextField
    private var popover: NSPopover?
    var isExplaining: Bool { popover?.isShown == true }

    init(_ text: String = "") {
        self.text = text
        label = NSTextField(wrappingLabelWithString: text)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.preferredMaxLayoutWidth = Self.textWidth
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
        image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .secondaryLabelColor
        target = self
        action = #selector(show)
        setAccessibilityLabel(Text.settingsExplanation())
        setAccessibilityHelp(text)
        setContentHuggingPriority(.required, for: .horizontal)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func mouseEntered(with event: NSEvent) { show() }
    override func mouseExited(with event: NSEvent) { hide() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { hide() }
    }

    func hide() {
        popover?.close()
        popover = nil
    }

    @objc private func show() {
        guard !isExplaining, let window else { return }
        // A button that has no place yet cannot show anything.
        window.layoutIfNeeded()
        let popover = NSPopover()
        popover.contentViewController = NSViewController()
        let content = makeContent()
        popover.contentViewController?.view = content
        popover.contentSize = content.fittingSize
        // It must not get in the way of the first click elsewhere.
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        self.popover = popover
    }

    private func makeContent() -> NSView {
        let content = NSView()
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
        ])
        return content
    }
}

import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Puts the real window on the screen for a moment. The shortcut is made up and no key is posted.
@MainActor
@Suite(.serialized)
final class ShortcutWindowTests {
    private var shortcut = Shortcut.standard
    private var refusal: Error?
    private var log: [String] = []
    private var capture: ((UInt32, Shortcut.Modifiers) -> Void)?
    private lazy var window = ShortcutWindow(.init(
        shortcut: { self.shortcut },
        use: {
            if let refusal = self.refusal { throw refusal }
            self.shortcut = $0
            self.log.append("use")
        },
        beginCapture: { self.capture = $0; self.log.append("begin") },
        endCapture: { self.log.append("end") }
    ))

    init() {
        _ = NSApplication.shared
    }

    @Test func pressedKeysBecomeTheShortcut() {
        window.show()
        defer { window.close() }
        #expect(window.nameLabel.stringValue == "fn+M")
        window.toggleCapture()
        #expect(window.isCapturing)
        capture?(40, .fn)
        #expect(!window.isCapturing)
        #expect(shortcut == KeyLayout.shortcut(code: 40, modifiers: .fn))
        #expect(window.nameLabel.stringValue == shortcut.name())
        #expect(log == ["begin", "use"])
    }

    @Test func keyAloneIsRefusedAndAnotherMayFollow() {
        window.show()
        defer { window.close() }
        window.toggleCapture()
        window.pressed(40, [])
        #expect(window.isCapturing && window.hintLabel.stringValue == Text.shortcutNotAllowed(KeyLayout.shortcut(code: 40, modifiers: []).name()))
        window.pressed(9, .command)
        #expect(window.isCapturing && window.hintLabel.stringValue.contains("command in other apps"))
        window.pressed(96, [])
        #expect(shortcut.name() == "F5")
    }

    @Test func escapeAndClosingLeaveItAsItIs() {
        window.show()
        window.toggleCapture()
        window.pressed(53, [])
        #expect(!window.isCapturing)
        window.toggleCapture()
        window.close()
        #expect(!window.isCapturing)
        #expect(shortcut == .standard && log == ["begin", "end", "begin", "end"])
    }

    @Test func reasonOfARefusalIsShown() {
        window.show()
        defer { window.close() }
        refusal = HotkeyError.inUse(KeyLayout.shortcut(code: 96, modifiers: []))
        window.toggleCapture()
        window.pressed(96, [])
        #expect(!window.isCapturing)
        #expect(window.nameLabel.stringValue == "fn+M")
        #expect(window.hintLabel.stringValue == refusal?.localizedDescription)
    }
}

import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Builds the menu without opening it.
@MainActor
@Suite struct StatusMenuTests {
    @Test func dictationCanBeFinishedInTheMenuOnlyWhileHandsFree() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: nil)
        var finishes = 0
        controller.onFinishDictation = { finishes += 1 }
        func item(isRecording: Bool, isHandsFree: Bool) -> NSMenuItem? {
            controller.status = .init(state: .listening, isRecording: isRecording, isHandsFree: isHandsFree)
            controller.menuNeedsUpdate(controller.menu)
            return controller.menu.items.first { $0.title == Text.menuFinishDictation() }
        }
        #expect(item(isRecording: true, isHandsFree: false) == nil)
        #expect(item(isRecording: false, isHandsFree: true) == nil)
        let finish = try #require(item(isRecording: true, isHandsFree: true))
        let action = try #require(finish.action)
        _ = (finish.target as? NSObject)?.perform(action)
        #expect(finishes == 1)
    }

    /// Without the shortcut the app is not ready, and the reason is not shown twice.
    @Test func deadShortcutReplacesReady() {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: nil)
        controller.status = .init(state: .ready, shortcutProblem: "reason")
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.first?.title == "reason")
        #expect(controller.menu.items.filter { $0.title == "reason" }.count == 1)
    }

    @Test func supportItemOpensTheDonationPageOnlyWhenClicked() throws {
        let controller = StatusItemController(mask: nil)
        var opened: [URL] = []
        controller.openPage = { opened.append($0) }
        controller.menuNeedsUpdate(controller.menu)
        let index = try #require(controller.menu.items.firstIndex { $0.title == Text.menuSupport() })
        #expect(opened.isEmpty)
        controller.menu.performActionForItem(at: index)
        #expect(opened == [StatusItemController.supportPage])
    }

    private func item(_ title: String, in controller: StatusItemController) -> NSMenuItem? {
        controller.menuNeedsUpdate(controller.menu)
        return controller.menu.items.first { $0.title == title }
    }

    private func click(_ item: NSMenuItem) throws {
        let action = try #require(item.action)
        _ = (item.target as? NSObject)?.perform(action)
    }

    @Test func waitingTextIsOfferedOnlyWhileThereIsOne() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: nil)
        var log: [String] = []
        controller.onTypeWaitingText = { log.append("type") }
        controller.onDiscardWaitingText = { log.append("discard") }
        controller.status = .init(state: .ready)
        #expect(item(Text.menuTypeWaitingText("fn+V"), in: controller) == nil)
        #expect(item(Text.menuDiscardWaitingText(), in: controller) == nil)
        controller.status = .init(state: .ready, waitingText: true)
        #expect(item(Text.menuTypeWaitingText("fn+V"), in: controller) != nil)
        controller.status = .init(state: .ready, waitingText: true, waitingTextShortcut: "fn+K")
        try click(try #require(item(Text.menuTypeWaitingText("fn+K"), in: controller)))
        try click(try #require(item(Text.menuDiscardWaitingText(), in: controller)))
        #expect(log == ["type", "discard"])
    }

    @Test func waitingTextIsTypedOnlyAfterTheMenuHasClosed() async throws {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: nil)
        var count = 0
        controller.onTypeWaitingText = { count += 1 }
        controller.status = .init(state: .ready, waitingText: true)
        let type = try #require(item(Text.menuTypeWaitingText("fn+V"), in: controller))
        controller.menuWillOpen(controller.menu)
        try click(type)
        #expect(count == 0)
        controller.menuDidClose(controller.menu)
        #expect(count == 0)
        #expect(await eventually { count == 1 })
        // Closing it again does not type it again.
        controller.menuWillOpen(controller.menu)
        controller.menuDidClose(controller.menu)
        try await Task.sleep(for: .milliseconds(50))
        #expect(count == 1)
    }

    /// What can be chosen is in the window, not in the menu.
    @Test func settingsHaveOneItem() throws {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: nil)
        var opened = 0
        controller.onOpenSettings = { opened += 1 }
        let settings = try #require(item(Text.menuSettings(), in: controller))
        #expect(settings.keyEquivalent == "," && settings.keyEquivalentModifierMask == .command)
        let titles = controller.menu.items.map(\.title)
        for title in [Text.settingsShortcut(), Text.settingsModel(), Text.settingsLiveTyping(), Text.settingsLaunchAtLogin(),
                      Text.settingsCheckPermissions(), Text.settingsCheckAutomatically()] {
            #expect(!titles.contains(title))
        }
        #expect(controller.menu.items.allSatisfy { $0.submenu == nil && $0.state == .off })
        try click(settings)
        #expect(opened == 1)
    }
}

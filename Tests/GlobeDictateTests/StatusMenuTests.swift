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
}

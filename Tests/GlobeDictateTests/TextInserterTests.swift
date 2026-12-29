import AppKit
import Testing
@testable import GlobeDictate
import GlobeDictateCore

/// With texts left on the clipboard; `WaitingTextTests` has the other setting. Uses private pasteboards
/// only, never the user's.
@MainActor
@Suite(.serialized)
final class TextInserterTests {
    private let pasteboard = NSPasteboard.withUniqueName()
    private var pasted: [String?] = []
    private var isTrusted = true
    private var areKeysUp = true
    private var canPaste = true
    private var canWrite = true
    private var isOwnAppActive = false
    private var isUserAway = false
    private var canRead = true

    deinit {
        pasteboard.releaseGlobally()
    }

    private func makeInserter() -> TextInserter {
        TextInserter(pasteboard: pasteboard, system: .init(
            isTrusted: { self.isTrusted },
            isOwnAppActive: { self.isOwnAppActive },
            isUserAway: { self.isUserAway },
            areHotkeyKeysUp: { self.areKeysUp },
            paste: {
                self.pasted.append(self.pasteboard.string(forType: .string))
                return self.canPaste
            },
            snapshot: { self.canRead ? PasteboardSnapshot(of: $0) : nil },
            write: { self.canWrite && $1.writeObjects([$0]) },
            unfinished: { .clipboard }
        ))
    }

    private func put(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @Test func snapshotKeepsEveryItemAndType() throws {
        let png = NSPasteboard.PasteboardType.png
        let custom = NSPasteboard.PasteboardType("local.test.custom")
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        first.setData(Data([1, 2, 3]), forType: png)
        first.setString("rich", forType: .html)
        first.setData(Data(), forType: custom)
        second.setString("file:///tmp/x", forType: .fileURL)
        pasteboard.clearContents()
        pasteboard.writeObjects([first, second])

        let snapshot = try #require(PasteboardSnapshot(of: pasteboard))
        put("other")
        snapshot.restore(to: pasteboard)

        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items[0].data(forType: png) == Data([1, 2, 3]))
        #expect(items[0].string(forType: .html) == "rich")
        #expect(items[0].types.contains(custom))
        #expect(items[1].string(forType: .fileURL) == "file:///tmp/x")
    }

    @Test func emptyClipboardIsEmptyAgainAfterwards() async {
        pasteboard.clearContents()
        makeInserter().insert("metin")
        #expect(pasted == ["metin "])
        #expect(await eventually { self.pasteboard.string(forType: .string) == nil })
    }

    @Test func pastesMarkedTextThenRestores() async {
        put("eski")
        makeInserter().insert("  yeni \n")
        #expect(pasted == ["yeni "])
        #expect(TextInserter.transientTypes.allSatisfy { pasteboard.types?.contains($0) == true })
        #expect(await eventually { self.pasteboard.string(forType: .string) == "eski" })
        #expect(pasteboard.types?.contains(TextInserter.transientTypes[0]) == false)
    }

    @Test func consecutiveTextsNeverBecomeTheUsersClipboard() async {
        put("eski")
        let inserter = makeInserter()
        inserter.insert("bir")
        inserter.insert("iki")
        #expect(pasted == ["bir "])
        #expect(await eventually { self.pasted == ["bir ", "iki "] })
        #expect(await eventually { self.pasteboard.string(forType: .string) == "eski" })
    }

    @Test func userCopyDuringThePasteIsKept() async throws {
        put("eski")
        makeInserter().insert("yeni")
        put("kullanıcının")
        try await Task.sleep(for: .milliseconds(450))
        #expect(pasteboard.string(forType: .string) == "kullanıcının")
    }

    @Test func waitsForTheKeysButNotForever() async throws {
        areKeysUp = false
        let inserter = makeInserter()
        inserter.insert("bir")
        try await Task.sleep(for: .milliseconds(100))
        #expect(pasted.isEmpty)
        areKeysUp = true
        #expect(await eventually(timeout: 0.5) { self.pasted == ["bir "] })
        areKeysUp = false
        inserter.insert("iki")
        #expect(await eventually(timeout: 3) { self.pasted == ["bir ", "iki "] })
    }

    @Test func withoutAccessTextsStayOnTheClipboard() async throws {
        put("eski")
        isTrusted = false
        let inserter = makeInserter()
        var reports = 0
        inserter.onMissingPermission = { reports += 1 }
        var problems: [String] = []
        inserter.onProblem = { problems.append($0) }
        inserter.insert("bir")
        inserter.insert("iki")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasted.isEmpty)
        #expect(reports == 2)
        #expect(problems == Array(repeating: Text.noAccessibility(), count: 2))
        #expect(pasteboard.string(forType: .string) == "bir iki")
    }

    @Test func whileOurOwnWindowHasFocusTextsStayOnTheClipboard() async throws {
        put("eski")
        isOwnAppActive = true
        let inserter = makeInserter()
        var problems: [String] = []
        inserter.onProblem = { problems.append($0) }
        inserter.insert("bir")
        inserter.insert("iki")
        try await Task.sleep(for: .milliseconds(400))
        #expect(pasted.isEmpty)
        #expect(problems == Array(repeating: Text.clipboardPaste(), count: 2))
        #expect(pasteboard.string(forType: .string) == "bir iki")
    }

    /// Also for a text that was waiting for the keys when the screen was locked.
    @Test func nothingIsPastedAtTheLockScreen() async {
        areKeysUp = false
        let inserter = makeInserter()
        var problems: [String] = []
        inserter.onProblem = { problems.append($0) }
        inserter.insert("bir")
        isUserAway = true
        areKeysUp = true
        #expect(await eventually { problems == [Text.clipboardPaste()] })
        #expect(pasted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "bir")
    }

    /// After live typing was interrupted. The hotkey may still be held, and nothing is pasted.
    @Test func textThatCannotBeCompletedStaysOnTheClipboard() async throws {
        put("eski")
        let inserter = makeInserter()
        var problems: [String] = []
        inserter.onProblem = { problems.append($0) }
        #expect(inserter.isIdle)
        inserter.insert("bir")
        #expect(!inserter.isIdle)
        areKeysUp = false
        inserter.keep("tam metin", because: .interrupted)
        #expect(await eventually { problems == [Text.typingInterrupted()] })
        #expect(pasted == ["bir "])
        #expect(pasteboard.string(forType: .string) == "tam metin")
        #expect(inserter.isIdle)
    }

    @Test func focusIsCheckedOnlyOnceTheKeysAreUp() async {
        areKeysUp = false
        isOwnAppActive = true
        makeInserter().insert("bir")
        isOwnAppActive = false
        areKeysUp = true
        #expect(await eventually { self.pasted == ["bir "] })
    }

    /// What could not be read cannot be given back; clearing the clipboard would only add to it.
    @Test func unreadableClipboardIsNotRestored() async throws {
        put("eski")
        canRead = false
        let inserter = makeInserter()
        inserter.insert("yeni")
        try await Task.sleep(for: .milliseconds(450))
        #expect(pasted == ["yeni "])
        #expect(pasteboard.string(forType: .string) == "yeni ")
        canRead = true
        put("sonraki")
        inserter.insert("iki")
        #expect(await eventually { self.pasteboard.string(forType: .string) == "sonraki" })
        #expect(pasted == ["yeni ", "iki "])
    }

    @Test func failedPasteLeavesTheText() async throws {
        put("eski")
        canPaste = false
        let inserter = makeInserter()
        var problems = 0
        inserter.onProblem = { _ in problems += 1 }
        inserter.insert("yeni")
        try await Task.sleep(for: .milliseconds(450))
        #expect(problems == 1)
        #expect(pasteboard.string(forType: .string) == "yeni ")
    }

    @Test func failedWriteIsReportedAndTheClipboardRestored() async {
        put("eski")
        canWrite = false
        let inserter = makeInserter()
        var problems: [String] = []
        inserter.onProblem = { problems.append($0) }
        inserter.insert("gizli")
        #expect(problems.count == 1 && problems.first?.contains("gizli") == false)
        #expect(pasted.isEmpty)
        #expect(await eventually { self.pasteboard.string(forType: .string) == "eski" })
    }

    @Test func quittingRestoresAtOnce() {
        put("eski")
        let inserter = makeInserter()
        inserter.insert("yeni")
        inserter.restoreNow()
        #expect(pasteboard.string(forType: .string) == "eski")
    }
}

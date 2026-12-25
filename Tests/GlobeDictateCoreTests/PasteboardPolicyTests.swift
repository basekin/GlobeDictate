import Testing
@testable import GlobeDictateCore

@Test func restoreSkippedWhenPasteboardChanged() {
    #expect(PasteboardPolicy.shouldRestore(changeCountAfterOurWrite: 5, currentChangeCount: 5))
    #expect(!PasteboardPolicy.shouldRestore(changeCountAfterOurWrite: 5, currentChangeCount: 6))
}

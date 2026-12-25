public enum PasteboardPolicy {
    /// The user's old pasteboard content is restored only if nobody wrote to the pasteboard after us.
    public static func shouldRestore(changeCountAfterOurWrite: Int, currentChangeCount: Int) -> Bool {
        changeCountAfterOurWrite == currentChangeCount
    }
}

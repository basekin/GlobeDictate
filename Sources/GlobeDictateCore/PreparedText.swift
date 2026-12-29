/// What the model has settled of a recording that is still going on.
public struct PreparedText: Equatable, Sendable {
    /// The position, in samples, at which to begin the next time.
    public var end: Int
    /// The final text of everything before `end`, exactly as the final answer will begin; nil if unknown.
    public var text: String?

    public init(end: Int, text: String? = nil) {
        self.end = end
        self.text = text
    }
}

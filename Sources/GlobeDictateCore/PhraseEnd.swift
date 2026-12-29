/// Tells when a short phrase has been said: enough speech, and then a pause.
public enum PhraseEnd {
    /// 100 ms at 16 kHz.
    private static let window = 1_600
    /// Less may be the click of the keys.
    private static let leastSpeech = 4
    /// Longer than the pause at the comma in the middle of a phrase.
    private static let pause = 9
    private static let quietest: Float = 0.004
    /// Of the loudest window. Steady noise in the room is below that.
    private static let quietShare: Float = 0.25

    /// `samples` is all that was recorded so far, 16 kHz.
    public static func isReached(in samples: [Float]) -> Bool {
        let levels = stride(from: 0, through: samples.count - window, by: window).map {
            loudestWindowRMS(Array(samples[$0..<$0 + window]), windowSize: window)
        }
        let limit = max(quietest, (levels.max() ?? 0) * quietShare)
        return levels.count { $0 >= limit } >= leastSpeech && levels.suffix(pause).allSatisfy { $0 < limit }
    }
}

import Foundation

/// A value moving between 0 (hidden) and 1 (shown) that can turn round at any moment without a
/// jump. Times are seconds on any one clock.
public struct Fade: Equatable {
    private let duration: Double
    private var from = 0.0
    private var target = 0.0
    private var start = 0.0

    /// `duration` is the time for the whole way.
    public init(duration: Double) {
        self.duration = duration
    }

    public mutating func run(to shown: Bool, at now: Double) {
        let next = shown ? 1.0 : 0
        guard next != target else { return }
        from = linear(at: now)
        target = next
        start = now
    }

    /// Eased, for opacity and scale.
    public func value(at now: Double) -> Float {
        let x = linear(at: now)
        return Float(x * x * (3 - 2 * x))
    }

    private func linear(at now: Double) -> Double {
        let way = max(0, now - start) / duration
        return target > from ? min(target, from + way) : max(target, from - way)
    }
}

import Foundation

/// Schedules what the overlay shows after a hotkey press: the two dust balls of the startup
/// animation, already circling, until the microphone is live; then they quickly collide and become
/// the globe. Only a picture: nothing waits for it. Times are seconds on any one clock.
public struct PressTimeline: Equatable, Sendable {
    /// From the first audio until the last dot has landed.
    public static let formingDuration = 0.42
    /// Radians per second while circling. Faster than at startup, as there is less time to see it.
    static let orbitSpeed: Float = 8

    public let start: Double
    private var liveSince: Double?

    public init(start: Double) {
        self.start = start
    }

    /// Time to become the globe. Only the first call counts.
    public mutating func form(at now: Double) {
        if liveSince == nil { liveSince = max(now, start) }
    }

    /// nil once the globe is there.
    public func frame(at now: Double) -> StartupFrame? {
        typealias Path = StartupChoreography
        // Limited to 30 years, which keeps everything below finite.
        let now = now.isFinite ? min(max(now, start), start + 1e9) : start
        let forming = liveSince.map { ($0, (now - $0) / Self.formingDuration) }
        if let forming, forming.1 >= 1 { return nil }

        // Past the gathering.
        var frame = StartupFrame(time: 1)
        let circled = min(now, liveSince ?? now) - start
        frame.orbit = Float((circled * Double(Self.orbitSpeed)).truncatingRemainder(dividingBy: 2 * .pi))
        guard let progress = forming.map({ Float(max(0, $0.1)) }) else { return frame }

        // The same fall, collision and landing as at startup, only much faster.
        frame.fall = progress * (Path.fallDuration + Path.settleDuration)
        // The turning, though, would become a blur: it only speeds up a little before the collision
        // and then slows to rest, where the globe's own spin takes over.
        let turned = Self.turned(progress)
        frame.orbit += turned
        frame.turn = turned - Self.turned(1)
        return frame
    }

    /// Radians turned since the forming began. The derivative is `orbitSpeed` at first and 0 at the
    /// end: (1 - p)² (1 + 4p).
    private static func turned(_ progress: Float) -> Float {
        let p = progress
        return orbitSpeed * Float(formingDuration) * p * (1 + p * (1 + p * (-7.0 / 3 + p)))
    }
}

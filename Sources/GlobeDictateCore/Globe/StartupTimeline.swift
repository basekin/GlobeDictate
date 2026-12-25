import Foundation

/// One moment of the startup animation.
public struct StartupFrame: Equatable, Sendable {
    /// Seconds since the start.
    public var time: Float = 0
    /// Direction from the centre to the first dust ball, radians eastward, wrapped.
    public var orbit: Float = 0
    /// How far the globe still has to turn before it is at rest: 0 at the end, negative before.
    public var turn: Float = 0
    /// Seconds since the balls began to fall towards each other; negative while they only circle.
    public var fall: Float = -StartupTimeline.longestLead
    /// Opacity of the overlay, which fades out at the very end unless the globe flies away.
    public var visibility: Float = 1

    /// 1 while the dust is loose, 0 once it has gathered into two balls.
    public var looseness: Float {
        let left = 1 - (time / Float(StartupTimeline.gatherDuration)).clampedToUnit
        return left * left * (3 - 2 * left)
    }

    /// How much of the globe is there, 0...1.
    public var formed: Float {
        let progress = (fall - StartupChoreography.fallDuration) / StartupChoreography.settleDuration
        return smoothstep(0.42, 1, progress)
    }

    /// The dust is seen more from above, which opens up orbits and tails; the globe is seen
    /// as always.
    public var tilt: Float {
        let progress = (fall - StartupChoreography.fallDuration) / StartupChoreography.settleDuration
        let lowered = smoothstep(0, 1, progress)
        return 0.95 * (1 - lowered) + 0.35 * lowered
    }
}

/// Schedules the startup animation: dust gathers into two balls, which circle until the model is
/// ready, fall into each other and become the globe, which turns for a moment and departs: it flies
/// to the menu bar (`StartupFlight`) or, where that is not possible, fades out in place.
/// Every part has a minimum length, so a fast start still shows them all.
/// Times are seconds on any one clock.
public struct StartupTimeline: Equatable {
    static let gatherDuration = 0.8
    /// The fall cannot begin earlier than this after the start.
    static let earliestFall = 0.95
    /// The finished globe turns this long before it departs.
    static let spinDuration = 0.6
    public static let fadeDuration = 0.35
    /// `StartupFrame.fall` does not go further below zero than this.
    static let longestLead: Float = 1

    /// The last frame: the globe as it is without a startup animation.
    public static let finished: StartupFrame = {
        var timeline = StartupTimeline(start: 0)
        timeline.signalReady(at: 0)
        var frame = timeline.frame(at: timeline.end!)
        frame.visibility = 1
        return frame
    }()

    private let start: Double
    private var fallStart: Double?

    public init(start: Double) {
        self.start = start
    }

    /// The model is ready. Only the first call counts.
    public mutating func signalReady(at now: Double) {
        guard fallStart == nil else { return }
        fallStart = max(now, start + Self.earliestFall)
    }

    /// When the globe leaves its place; nil while waiting for the model.
    public var departure: Double? {
        fallStart.map { $0 + Self.formedAfter + Self.spinDuration }
    }

    /// When a globe that does not fly has faded out.
    public var end: Double? {
        departure.map { $0 + Self.fadeDuration }
    }

    public func isFinished(at now: Double) -> Bool {
        end.map { now >= $0 } ?? false
    }

    /// From the start of the fall until the last dot has landed.
    private static let formedAfter = Double(StartupChoreography.fallDuration + StartupChoreography.settleDuration)

    public func frame(at now: Double) -> StartupFrame {
        typealias Path = StartupChoreography
        let elapsed = now - start
        // Limited to 30 years, which keeps everything below finite.
        let time = elapsed.isFinite ? min(max(0, elapsed), 1e9) : 0
        var frame = StartupFrame(time: Float(time))
        let circled = (time - (fallStart.map { max(0, start + time - $0) } ?? 0)) * Double(Path.orbitSpeed)
        frame.orbit = Float(circled.truncatingRemainder(dividingBy: 2 * .pi))
        guard let fallStart, let end else { return frame }

        let sinceFall = start + time - fallStart
        frame.fall = Float(max(sinceFall, -Double(Self.longestLead)))
        frame.orbit += Path.angle(max(0, frame.fall))
        // Counted back from the end, so that the globe always arrives at 0. It turns as fast as the
        // dust did.
        let left = Float(max(0, end - start - time))
        frame.turn = left == 0 ? 0
            : Path.angle(min(frame.fall, Float(Self.formedAfter))) - Path.angle(Float(Self.formedAfter))
                - Path.spinSpeed * min(left, Float(Self.spinDuration + Self.fadeDuration))
        frame.visibility = smoothstep(0, Float(Self.fadeDuration), left)
        return frame
    }
}

func smoothstep(_ from: Float, _ to: Float, _ value: Float) -> Float {
    let x = ((value - from) / (to - from)).clampedToUnit
    return x * x * (3 - 2 * x)
}

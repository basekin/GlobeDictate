import CoreGraphics
import Foundation
import simd

/// The end of the startup animation: the finished globe flies to the menu bar like a shooting star.
/// It shrinks, speeds up along a slight curve and drags a tail of dust, which catches up after the
/// landing. Places are points on the screen (y grows upwards), times are seconds since the departure.
public struct StartupFlight: Equatable, Sendable {
    /// From the departure to the landing.
    public static let duration = 0.7
    /// The last dust of the tail passes a place this much later than the globe.
    public static let tailDuration = 0.2
    /// How far the path bends, relative to its length.
    static let bend: CGFloat = 0.16

    /// Of the globe at the departure and when it lands: the icon's place and size.
    public let start: CGPoint, end: CGPoint
    public let startRadius: CGFloat, endRadius: CGFloat
    /// Radians per second at which the globe still turns when it lands.
    public let landingSpin: Float

    public init(from start: CGPoint, radius startRadius: CGFloat, to end: CGPoint, radius endRadius: CGFloat, landingSpin: Float) {
        self.start = start
        self.end = end
        self.startRadius = startRadius
        self.endRadius = endRadius
        self.landingSpin = landingSpin
    }

    public func centre(at time: Double) -> CGPoint {
        let p = Self.progress(time)
        // Gathers speed for the larger part of the time and arrives gently.
        let way = pow(p, 2.5) * (3.5 - 2.5 * p)
        let (dx, dy) = (end.x - start.x, end.y - start.y)
        // The curve sags, so the globe sets off sideways and rises into the menu bar.
        let side: CGFloat = dx < 0 ? -1 : 1
        let bent = 2 * way * (1 - way) * Self.bend
        return CGPoint(
            x: start.x + way * dx + side * bent * dy,
            y: start.y + way * dy - side * bent * dx
        )
    }

    public func radius(at time: Double) -> CGFloat {
        let shrunk = CGFloat(smoothstep(0, 1, Float(Self.progress(time))))
        return startRadius * pow(endRadius / startRadius, shrunk)
    }

    /// How far the globe has taken on the look of the menu bar icon, 0...1.
    public static func glyph(at time: Double) -> Float {
        smoothstep(0.3, 0.9, Float(progress(time)))
    }

    /// The globe, turning. It continues `StartupTimeline` and lands exactly at rest position.
    public func frame(at time: Double) -> StartupFrame {
        var frame = StartupTimeline.finished
        let speed = StartupChoreography.spinSpeed, duration = Float(Self.duration)
        let way = speed * Float(StartupTimeline.fadeDuration)
        // Turning speed falls from `speed` to `landingSpin` as (1 - p)^k; k makes the way fit.
        let k = max(0, (speed - landingSpin) / (way / duration - landingSpin) - 1)
        let left = 1 - Float(Self.progress(time))
        frame.turn = -duration * (landingSpin * left + (speed - landingSpin) * pow(left, k + 1) / (k + 1))
        return frame
    }

    /// The part of the screen that the globe and its tail need.
    public var bounds: CGRect {
        let steps = 60
        return (0...steps).reduce(CGRect.null) { bounds, step in
            let time = Self.duration * Double(step) / Double(steps)
            let centre = centre(at: time), reach = radius(at: time) * 1.1 + 8
            return bounds.union(CGRect(x: centre.x - reach, y: centre.y - reach, width: 2 * reach, height: 2 * reach))
        }
    }

    private static func progress(_ time: Double) -> CGFloat {
        time > 0 ? CGFloat(min(time / duration, 1)) : 0
    }
}

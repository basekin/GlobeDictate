import Foundation
import simd

/// The random traits of one point during startup, always the same for the same index.
public struct StartupSeed: Equatable {
    /// Which of the two balls the point belongs to: 1 or -1.
    public let side: Float
    /// Place in the ball, in ball radii from its centre.
    public let offset: SIMD3<Float>
    /// Seconds by which the point trails its ball; 0 for the points of the ball itself.
    public let lag: Float
    /// How far from its ball the point starts, 0..<1.
    public let loose: Float
    /// How hard the collision throws the point, 0..<1.
    public let kick: Float
    /// When the point lands on the globe, as a share of `settleDuration`.
    public let landing: Float

    public init(index: Int) {
        typealias Path = StartupChoreography
        var random = SplitMix64(state: UInt64(bitPattern: Int64(index)))
        func next() -> Float { Float(random.nextUnit()) }
        side = index & 1 == 0 ? 1 : -1
        let height = next() * 2 - 1
        let angle = next() * 2 * .pi
        let ring = (1 - height * height).squareRoot()
        // Denser towards the centre, thin at the edge.
        let distance = pow(next(), 0.85)
        offset = distance * SIMD3(ring * sin(angle), height, ring * cos(angle))
        let share = next()
        lag = share < Path.tailShare ? Path.longestLag * pow(share / Path.tailShare, 1.8) : 0
        loose = next()
        kick = next()
        landing = Path.firstLanding + (1 - Path.firstLanding) * (0.55 * kick + 0.45 * next())
    }
}

/// Where each globe point is during the startup animation.
///
/// Two balls of dust circle a common centre, each trailing dust along its path. They fall into
/// each other, the collision throws the dust outwards while it keeps turning, and it spirals back
/// onto the globe. Everything turns eastward, like the globe. A position depends only on the
/// point and the frame; `GlobeShaders` repeats this maths.
public enum StartupChoreography {
    // Radians per second: circling, at the collision, and as a finished globe.
    public static let orbitSpeed: Float = 5
    public static let impactSpeed: Float = 11
    public static let spinSpeed: Float = 1.5
    /// Seconds from the start of the fall to the collision, until the balls are one, and from the
    /// collision until the last point has landed.
    public static let fallDuration: Float = 0.8
    public static let mergeDuration: Float = 1.25
    public static let settleDuration: Float = 1.85
    /// Of the ball centres from the common centre, and of the balls, in globe radii.
    public static let orbitRadius: Float = 0.98
    public static let ballRadius: Float = 0.42
    static let tailShare: Float = 0.42
    public static let longestLag: Float = 0.38
    static let firstLanding: Float = 0.6
    /// How far the collision throws, and how far the thrown dust falls behind the rotation.
    public static let throwDistance: Float = 1.36
    public static let throwTwist: Float = 4.2

    /// `base` is the point's place on the finished globe. The last frame gives exactly `base`.
    public static func position(base: SIMD3<Float>, index: Int, frame: StartupFrame) -> SIMD3<Float> {
        position(base: base, seed: StartupSeed(index: index), frame: frame)
    }

    public static func position(base: SIMD3<Float>, seed: StartupSeed, frame: StartupFrame) -> SIMD3<Float> {
        let flight = flight(seed: seed, frame: frame)
        let landed = landed(flight)
        guard landed < 1 else { return turnAroundY(base, by: frame.turn) }
        // Up quickly, back slowly, starting and ending at rest.
        let height = 17.54 * pow(flight, 1.5) * (1 - flight) * (1 - flight) * (1 - flight)
        // A quarter of the dust sprays in all directions, the rest goes two ways: along the
        // line between the balls (x here), the way each ball was going and back. The further out,
        // the more it falls behind the rotation, which bends it into two arms, and it catches up
        // again as it comes closer.
        let spray = max(0, seed.loose * 4 - 3)
        let place = turnAroundY(base, by: frame.turn - frame.orbit)
        let push = throwDistance * height * (1 - spray) * (0.3 + 0.7 * seed.kick)
        let reach = push * place.x / (abs(place.x) + 0.1).squareRoot()
        let thrown = landed * place + SIMD3(reach, 0, 0) + (0.36 + 1.1 * spray) * height * seed.offset
        return (1 - landed) * (1 - 0.5 * height) * dust(seed: seed, frame: frame)
            + turnAroundY(thrown, by: frame.orbit - throwTwist * flight * abs(reach))
    }

    /// How far the point has become a dot of the globe, 0...1.
    public static func landed(seed: StartupSeed, frame: StartupFrame) -> Float {
        landed(flight(seed: seed, frame: frame))
    }

    private static func landed(_ flight: Float) -> Float { smoothstep(0.25, 1, flight) }

    /// 0 at the collision, 1 when the point lands.
    private static func flight(seed: StartupSeed, frame: StartupFrame) -> Float {
        ((frame.fall - fallDuration) / (settleDuration * seed.landing)).clampedToUnit
    }

    /// The point as part of a ball or its tail: where the ball was `lag` seconds ago.
    private static func dust(seed: StartupSeed, frame: StartupFrame) -> SIMD3<Float> {
        let then = frame.fall - seed.lag
        let trail = seed.lag / longestLag
        let loose = frame.looseness
        let behind = angle(then) - angle(frame.fall) - loose * (0.3 + 2.8 * seed.loose)
        let centre = SIMD3(seed.side * distance(then) * (1 + 0.12 * trail), 0, 0)
        let width = ballRadius * (1 - 0.6 * trail) * (1 + 0.5 * loose)
        // Whole turns per orbit, so that the wrapped angle does not show.
        let churn: Float = seed.lag > 0 ? 1 : 2
        return turnAroundY(centre, by: frame.orbit + behind)
            + width * turnAroundY(seed.offset, by: churn * frame.orbit)
    }

    /// Of a ball's centre from the common centre, `fall` seconds after the fall began.
    public static func distance(_ fall: Float) -> Float {
        let progress = (fall / mergeDuration).clampedToUnit
        let left = 1 - progress * progress
        return orbitRadius * left * left
    }

    /// Radians turned since the fall began. The speed rises until the collision, then falls
    /// smoothly to that of the globe.
    public static func angle(_ fall: Float) -> Float {
        guard fall > 0 else { return orbitSpeed * fall }
        let falling = min(fall / fallDuration, 1)
        let turned = orbitSpeed * min(fall, fallDuration)
            + (impactSpeed - orbitSpeed) * fallDuration * falling * falling * falling / 3
        let after = max(0, fall - fallDuration)
        let left = 1 - min(after / settleDuration, 1)
        return turned + spinSpeed * after
            + (impactSpeed - spinSpeed) * settleDuration * (1 - left * left * left) / 3
    }

    /// Eastward for positive angles, like `GlobeProjection`'s `rotationY`.
    static func turnAroundY(_ p: SIMD3<Float>, by angle: Float) -> SIMD3<Float> {
        let (s, c) = (sin(angle), cos(angle))
        return SIMD3(p.x * c + p.z * s, p.y, p.z * c - p.x * s)
    }
}

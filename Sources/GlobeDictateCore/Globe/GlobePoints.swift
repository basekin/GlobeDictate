import Foundation
import simd

public struct GlobePoint: Equatable {
    /// On the unit sphere, in the `GlobeCoordinates` convention (y = north).
    public var position: SIMD3<Float>
    public var isLand: Bool

    public init(position: SIMD3<Float>, isLand: Bool) {
        self.position = position
        self.isLand = isLand
    }
}

public enum GlobePoints {
    /// How far a point may move from its lattice site, relative to the lattice
    /// spacing. Enough to hide the Fibonacci spirals, not enough to clump.
    static let jitter = 0.6
    /// Limits the search on masks with (almost) no land or no sea.
    static let maxOversampling = 64

    /// Returns exactly `count` points: `oceanFraction` of them (rounded) at sea
    /// and the rest on land, each group evenly spread over its area. If the mask
    /// lacks one of the two, the other makes up the difference.
    ///
    /// The same arguments always give the same points. The order is shuffled, so
    /// any slice (or the even/odd halves used at startup) covers the whole globe.
    public static func generate(
        count: Int, mask: LandMask, oceanFraction: Float = 0.08, seed: UInt64
    ) -> [GlobePoint] {
        guard count > 0 else { return [] }
        var random = SplitMix64(state: seed)
        let oceanCount = Int((Float(count) * oceanFraction.clampedToUnit).rounded())

        var points = sample(count - oceanCount, land: true, mask: mask, using: &random)
        points += sample(count - points.count, land: false, mask: mask, using: &random)
        points += sample(count - points.count, land: true, mask: mask, using: &random)
        points.shuffle(using: &random)
        return points
    }

    /// Up to `count` points of one kind, from a jittered Fibonacci lattice just
    /// dense enough to supply them, so that few surplus points are dropped.
    private static func sample(
        _ count: Int, land: Bool, mask: LandMask, using random: inout SplitMix64
    ) -> [GlobePoint] {
        guard count > 0 else { return [] }
        let limit = max(4096, count * maxOversampling)
        var latticeSize = min(limit, count * 2)
        while true {
            var found = lattice(latticeSize, land: land, mask: mask, using: &random)
            if found.count >= count || latticeSize == limit {
                found.shuffle(using: &random)
                return Array(found.prefix(count))
            }
            // Aim slightly above the density that the last attempt suggests.
            let needed = Double(count) / Double(max(found.count, 1)) * 1.02
            latticeSize = min(limit, Int(Double(latticeSize) * needed) + 1)
        }
    }

    private static func lattice(
        _ size: Int, land: Bool, mask: LandMask, using random: inout SplitMix64
    ) -> [GlobePoint] {
        let goldenAngle = Double.pi * (3 - 5.0.squareRoot())
        let phase = random.nextUnit() * 2 * .pi
        let maxOffset = jitter * (4 * Double.pi / Double(size)).squareRoot()
        var points: [GlobePoint] = []
        for i in 0..<size {
            let y = 1 - (2 * Double(i) + 1) / Double(size)
            let ring = (1 - y * y).squareRoot()
            let longitude = phase + goldenAngle * Double(i)
            let (s, c) = (sin(longitude), cos(longitude))
            let site = SIMD3(ring * s, y, ring * c)

            // Uniform offset inside a disc on the tangent plane.
            let east = SIMD3(c, 0, -s)
            let north = cross(site, east)
            let distance = maxOffset * random.nextUnit().squareRoot()
            let direction = random.nextUnit() * 2 * .pi
            let p = normalize(site + distance * (cos(direction) * east + sin(direction) * north))

            let isLand = mask.isLand(
                latitude: Float(asin(min(1, max(-1, p.y))) * 180 / .pi),
                longitude: Float(atan2(p.x, p.z) * 180 / .pi)
            )
            if isLand == land {
                points.append(GlobePoint(position: SIMD3<Float>(p), isLand: isLand))
            }
        }
        return points
    }
}

/// Small seeded generator; the system one cannot be seeded.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func nextUnit() -> Double {
        Double(next() >> 11) * 0x1p-53
    }
}

import Foundation
import simd

/// The one latitude/longitude convention for everything on the globe: a
/// right-handed unit sphere with north at +y, longitude 0 at +z (towards the
/// viewer) and 90°E at +x, so east is to the right of an unrotated globe.
public enum GlobeCoordinates {
    /// Degrees, north and east positive.
    public static func position(latitude: Float, longitude: Float) -> SIMD3<Float> {
        let latitude = latitude * .pi / 180
        let longitude = longitude * .pi / 180
        return SIMD3(cos(latitude) * sin(longitude), sin(latitude), cos(latitude) * cos(longitude))
    }
}

public struct ProjectedPoint: Equatable {
    /// Right.
    public var x: Float
    /// Up.
    public var y: Float
    /// -1 at the back, 1 at the front.
    public var depth: Float

    public init(x: Float, y: Float, depth: Float) {
        self.x = x
        self.y = y
        self.depth = depth
    }
}

/// Orthographic projection of the unit sphere onto the unit disc.
public enum GlobeProjection {
    /// Angles in radians. A growing `rotationY` turns the globe eastward, as the
    /// Earth does; `-longitude` puts that meridian at the front. A positive
    /// `tilt` leans the north pole towards the viewer.
    public static func project(_ p: SIMD3<Float>, rotationY: Float, tilt: Float = 0.35) -> ProjectedPoint {
        project(p, rotation: rotation(rotationY: rotationY, tilt: tilt))
    }

    /// For projecting many points per frame: build `rotation` once and reuse it.
    public static func project(_ p: SIMD3<Float>, rotation: simd_float3x3) -> ProjectedPoint {
        let v = rotation * p
        return ProjectedPoint(x: v.x, y: v.y, depth: v.z)
    }

    public static func rotation(rotationY: Float, tilt: Float = 0.35) -> simd_float3x3 {
        let (sr, cr) = (sin(rotationY), cos(rotationY))
        let (st, ct) = (sin(tilt), cos(tilt))
        return simd_float3x3(
            SIMD3(cr, st * sr, -ct * sr),
            SIMD3(0, ct, st),
            SIMD3(sr, -st * cr, ct * cr)
        )
    }
}

import Foundation
import simd

/// What the globe does in response to the voice.
public struct VoiceVisuals: Equatable, Sendable {
    static let idleSpinSpeed: Float = 0.15
    static let rateSpinSpeed: Float = 0.6

    /// How strongly the region of each band reacts, 0...1.
    public var strengths: VoiceBands.Values
    /// Radians per second.
    public var spinSpeed: Float

    public init(strengths: VoiceBands.Values, spinSpeed: Float) {
        self.strengths = strengths
        self.spinSpeed = spinSpeed
    }

    public static func from(_ f: AudioFeatures) -> VoiceVisuals {
        var strengths = VoiceBands.Values.zero
        for band in 0..<VoiceBands.count { strengths[band] = f.bands[band].clampedToUnit }
        return VoiceVisuals(
            strengths: strengths, spinSpeed: idleSpinSpeed + rateSpinSpeed * f.rate.clampedToUnit
        )
    }
}

/// Where on the globe each band of the voice shows. The regions stay where they are on the
/// screen, low bands at the bottom and high ones at the top, and the globe turns under them.
public enum VoiceRegions {
    /// Unit vectors as seen: x right, y up, z towards the viewer. Sideways they alternate, so that
    /// the bands do not look like stripes.
    public static let directions: [SIMD3<Float>] = {
        let places: [SIMD2<Float>] = [
            [-0.12, -0.80], [0.52, -0.52], [-0.55, -0.32], [0.10, -0.02], [0.70, 0.22], [-0.45, 0.40], [0.20, 0.76],
        ]
        return places.map { SIMD3($0, (1 - simd_length_squared($0)).squareRoot()) }
    }()

    /// Size of a region, at rest and what full strength adds, in globe radii.
    public static let reach: Float = 0.26
    public static let addedReach: Float = 0.14
    /// How far a region at full strength rises, in globe radii.
    public static let height: Float = 0.24

    /// How strongly the globe reacts at `direction` (a unit vector as seen), 0...1. Where regions
    /// overlap they add up softly. `GlobeShaders` repeats this maths.
    public static func reaction(at direction: SIMD3<Float>, to strengths: VoiceBands.Values) -> Float {
        var calm: Float = 1
        for (band, centre) in directions.enumerated() {
            let reach = reach + addedReach * strengths[band]
            calm *= 1 - strengths[band] * exp(-simd_distance_squared(direction, centre) / (reach * reach))
        }
        return 1 - calm
    }
}

extension Float {
    /// Limited to 0...1; NaN becomes 0.
    var clampedToUnit: Float {
        self > 0 ? Swift.min(self, 1) : 0
    }
}

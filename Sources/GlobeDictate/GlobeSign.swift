import Foundation
import GlobeDictateCore
import simd

/// The globe's answer when the trial mode is switched: it turns once in another colour.
enum GlobeSign {
    /// Gold, and stays until the globe leaves.
    case opened
    /// Silver, and fades away.
    case closed

    static let duration = 1.1
    /// The colour comes in the first part of it, and the fading is the last.
    private static let colouring: Float = 0.25
    private static let fading: Float = 0.6

    private var colour: SIMD3<Float> {
        switch self {
        case .opened: [0.88, 0.64, 0.14]
        case .closed: [0.66, 0.68, 0.72]
        }
    }

    /// `elapsed` is the time since the sign began, in seconds.
    func apply(to scene: inout GlobeScene, at elapsed: Double) {
        let progress = Float(min(max(elapsed / Self.duration, 0), 1))
        scene.turn = 2 * .pi * simd_smoothstep(0, 1, progress)
        scene.tint = SIMD4(colour, simd_smoothstep(0, Self.colouring, progress))
        if self == .closed { scene.visibility *= 1 - simd_smoothstep(Self.fading, 1, progress) }
    }
}

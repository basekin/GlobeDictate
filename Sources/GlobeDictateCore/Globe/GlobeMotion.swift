import Foundation
import simd

/// How the globe moves from frame to frame: its spin, and soft transitions between voice values
/// that arrive less often than frames are drawn.
public struct GlobeMotion: Equatable {
    /// The meridian that faces the viewer at first: Africa and Europe.
    static let initialLongitude: Float = 5
    static let thinkingSpinSpeed: Float = 1.6
    /// Each band jumps up with its sound and falls back more slowly, like the bars of an equaliser.
    static let attackTau: Float = 0.025
    static let releaseTau: Float = 0.09
    static let turnTau: Float = 0.3
    static let timePeriod: Float = 900

    /// Radians; see `GlobeProjection`.
    public private(set) var rotationY = -initialLongitude * .pi / 180
    /// The voice as shown, following the target passed to `advance`.
    public private(set) var voice = VoiceVisuals.from(AudioFeatures())
    /// 0...1, how far the look has changed to "working on it".
    public private(set) var thinking: Float = 0
    /// Seconds since the start, wrapped.
    public private(set) var time: Float = 0

    public init() {}

    /// Moves on by `dt` seconds. `target` is the latest voice, nil when nobody is speaking.
    public mutating func advance(by dt: Float, target: VoiceVisuals?, isThinking: Bool = false) {
        // A long gap (the screen slept, the app was busy) must not make the globe jump.
        let dt = min(dt.clampedToUnit, 0.1)
        time = (time + dt).truncatingRemainder(dividingBy: Self.timePeriod)

        func follow(_ value: Float, _ target: Float, tau: Float) -> Float {
            value + (target - value) * (1 - exp(-dt / tau))
        }
        let goal = target ?? .from(AudioFeatures())
        let steps = VoiceBands.Values(repeating: 1 - exp(-dt / Self.releaseTau))
            .replacing(with: 1 - exp(-dt / Self.attackTau), where: goal.strengths .> voice.strengths)
        voice.strengths += (goal.strengths - voice.strengths) * steps
        voice.spinSpeed = follow(
            voice.spinSpeed, isThinking ? Self.thinkingSpinSpeed : goal.spinSpeed, tau: Self.turnTau
        )
        thinking = follow(thinking, isThinking ? 1 : 0, tau: Self.turnTau)
        rotationY = (rotationY + voice.spinSpeed * dt).truncatingRemainder(dividingBy: 2 * .pi)
    }
}

import AppKit
import GlobeDictateCore

/// The animated globe. Draws only between `appear` and `stop`, on a transparent background.
final class GlobeView: GlobeCanvas {
    enum Mode {
        case startup, listening, thinking
    }

    static let fadeDuration = 0.12
    static let shakeDuration = 0.25
    private static let shakeDistance = 5.0
    private static let shakeSwings = 3.0

    var mode = Mode.listening {
        didSet {
            if mode != .listening { voice = nil }
            if mode == .startup { timeline = StartupTimeline(start: CACurrentMediaTime()) }
        }
    }

    private(set) var motion = GlobeMotion()
    private var voice: VoiceVisuals?
    private var timeline = StartupTimeline(start: 0)
    private(set) var press = PressTimeline(start: 0)
    private var fade = Fade(duration: GlobeView.fadeDuration)
    private var shakeStart: Double?
    private var sign: (kind: GlobeSign, start: Double)?
    /// Set as soon as the overlay is told to go, even if the shake comes before `fadeOut`.
    var isLeaving = false
    private(set) var lastFrame: Double?

    // MARK: - Control

    /// Starts from nothing: a new picture fades in. While listening it is dust that becomes the
    /// globe with the first `update`.
    func appear(_ mode: Mode) {
        motion = GlobeMotion()
        fade = Fade(duration: Self.fadeDuration)
        shakeStart = nil
        sign = nil
        isLeaving = false
        lastFrame = nil
        voice = nil
        self.mode = mode
        press = PressTimeline(start: CACurrentMediaTime())
        fade.run(to: true, at: CACurrentMediaTime())
        isPaused = false
    }

    func fadeOut() {
        fade.run(to: false, at: CACurrentMediaTime())
    }

    /// 0 hidden, 1 shown; in between while it fades.
    func visibility(at now: Double) -> Float { fade.value(at: now) }

    /// Stops drawing and leaves an empty picture, so that nothing old flashes up next time.
    func stop() {
        fade = Fade(duration: Self.fadeDuration)
        // Paused first: a running view ignores `draw` if the display has already asked for this frame.
        isPaused = true
        draw()
    }

    func update(features: AudioFeatures) {
        guard mode == .listening else { return }
        voice = .from(features)
        press.form(at: CACurrentMediaTime())
    }

    /// "Nothing was understood": a short sideways shake.
    func shakeEmpty() {
        shakeStart = CACurrentMediaTime()
    }

    /// Turns once in the colour of `sign`, as soon as the globe is there. Returns when that is over.
    func give(_ sign: GlobeSign) -> Double {
        // Calm, without the waves of thinking.
        mode = .listening
        let now = CACurrentMediaTime()
        press.form(at: now)
        let start = press.frame(at: now) == nil ? now : now + PressTimeline.formingDuration
        self.sign = (sign, start)
        return start + GlobeSign.duration
    }

    /// Lets the startup animation go on to its end. Returns when the finished globe departs, the
    /// first time only. Unless something else takes over, it then fades out.
    func signalReady() -> Double? {
        guard timeline.departure == nil else { return nil }
        timeline.signalReady(at: CACurrentMediaTime())
        return timeline.departure
    }

    // MARK: - Drawing

    override func nextScene(at now: Double) -> GlobeScene {
        // The startup animation turns the globe itself.
        if mode != .startup {
            motion.advance(
                by: Float(lastFrame.map { now - $0 } ?? 0), target: voice, isThinking: mode == .thinking
            )
        }
        lastFrame = now
        formGlobeForThinking(at: now)
        return scene(at: now)
    }

    /// Working on an earlier recording is shown by the globe, even if this one never got any audio.
    /// While the overlay shakes or leaves, the dust stays dust.
    private func formGlobeForThinking(at now: Double) {
        let isShaking = shakeStart.map { now < $0 + Self.shakeDuration } ?? false
        if mode == .thinking, !isShaking, !isLeaving { press.form(at: now) }
    }

    private func scene(at now: Double) -> GlobeScene {
        var scene = GlobeScene(
            motion: motion,
            visibility: fade.value(at: now),
            centre: [shakeStart.map { Self.shake(at: now - $0) } ?? 0, 0]
        )
        if mode == .startup {
            scene.startup = timeline.frame(at: now)
            scene.radius = GlobeRenderer.dustRadius
        } else {
            scene.show(press.frame(at: now))
            if let sign { sign.kind.apply(to: &scene, at: now - sign.start) }
        }
        return scene
    }

    /// Points to the right: a few swings that die down.
    static func shake(at elapsed: Double) -> Float {
        let progress = elapsed / shakeDuration
        guard (0..<1).contains(progress) else { return 0 }
        return Float(shakeDistance * (1 - progress) * sin(progress * shakeSwings * 2 * .pi))
    }
}

import AppKit
import GlobeDictateCore

/// Decides what the menu bar globe shows. It always turns slowly, from pictures made once; while it
/// reacts to the voice, and while the model loads, each picture is new.
@MainActor
final class MenuIconAnimator {
    /// Every new image costs several ms, nearly all of it in AppKit, which draws a copy for each menu bar.
    nonisolated static let spinFramesPerSecond = 5.0
    nonisolated static let liveFramesPerSecond = 20.0
    /// Pictures of one turn. The nearest dots move less than a pixel from one to the next.
    nonisolated static let spinSteps = 75
    /// Radians per second.
    nonisolated static let spin = 2 * .pi / Float(spinSteps) * Float(spinFramesPerSecond)
    /// How long the globe swells after the big one has landed on it, and how long the dust before
    /// it needs to vanish.
    nonisolated static let pulseDuration = 0.35
    nonisolated static let clearingDuration = 0.4
    private static let quiet: Float = 0.02

    var onImage: (NSImage) -> Void = { _ in }
    /// Nothing moves while nobody can see it.
    var isSeen = true {
        didSet { if isSeen != oldValue { show(at: clock()) } }
    }
    /// The small dot that points to news in the menu.
    var hasDot = false {
        didSet {
            guard hasDot != oldValue else { return }
            turn = Array(repeating: nil, count: Self.spinSteps)
            show(at: clock())
        }
    }
    /// 0 while still.
    var framesPerSecond: Double { timer.map { 1 / $0.timeInterval } ?? 0 }

    private let renderer: MenuIconRenderer
    private let clock: () -> Double
    private var turn: [NSImage?] = Array(repeating: nil, count: spinSteps)
    private var timer: Timer?
    private var isRecording = false
    private var isError = false
    private var isLoading = false
    private var startup: StartupTimeline?
    /// The globe comes from the big startup animation, so the icon does not make its own.
    private var isAwaitingGlobe = false
    private var clearingStart: Double?
    private var pulseStart: Double?
    private var rotation = GlobeMotion().rotationY
    /// For the voice only.
    private var motion = GlobeMotion()
    private var voice: VoiceVisuals?
    private var lastFrame = 0.0

    init(renderer: MenuIconRenderer, clock: @escaping () -> Double = CACurrentMediaTime) {
        self.renderer = renderer
        self.clock = clock
    }

    func update(state: AppState, isRecording: Bool) {
        let now = clock()
        let wasLoading = isLoading
        isLoading = state == .loading
        isError = if case .error = state { true } else { false }
        if isLoading, !wasLoading { startup = StartupTimeline(start: now) }
        if !isLoading, !isAwaitingGlobe { startup?.signalReady(at: now) }
        if isError { startup = nil }

        if isRecording != self.isRecording { voice = nil }
        self.isRecording = isRecording
        show(at: now)
    }

    func update(_ features: AudioFeatures) {
        if isRecording { voice = .from(features) }
    }

    func follow(_ phase: StartupPhase) {
        let now = clock()
        isAwaitingGlobe = phase == .playing || phase == .flying
        clearingStart = phase == .flying ? now : nil
        if !isAwaitingGlobe, !isLoading, startup != nil {
            // The globe is ready, so there is no more dust, and it goes on turning from where the
            // big one stopped.
            startup = nil
            rotation = GlobeMotion().rotationY
            if phase == .arrived { pulseStart = now }
        }
        show(at: now)
    }

    // MARK: - Drawing

    private var isLive: Bool {
        isRecording || startup != nil || pulseStart != nil || motion.voice.strengths.max() > Self.quiet
    }

    /// Shows the current picture and lets the timer run as fast as it has to.
    private func show(at now: Double) {
        if let startup, startup.isFinished(at: now) { self.startup = nil }
        if let pulseStart, now >= pulseStart + Self.pulseDuration { self.pulseStart = nil }
        let rate = !isSeen || isError && !isRecording ? 0 : isLive ? Self.liveFramesPerSecond : Self.spinFramesPerSecond
        run(at: rate)
        onImage(rate == Self.spinFramesPerSecond ? turnImage() : renderer.image(look(at: now)))
    }

    private func run(at rate: Double) {
        guard rate != framesPerSecond else { return }
        timer?.invalidate()
        timer = nil
        guard rate > 0 else { return }
        lastFrame = clock()
        let timer = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.2 / rate
        // Also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The timer calls this.
    func tick() {
        let now = clock()
        let elapsed = Float(min(now - lastFrame, 0.1))
        lastFrame = now
        if isLive {
            motion.advance(by: elapsed, target: voice)
            // The dust turns by itself, but while recording the globe is shown instead.
            if startup == nil || isRecording { rotation += max(Self.spin, motion.voice.spinSpeed) * elapsed }
        } else {
            // One picture on, however late the timer is: an even step looks better than an exact one.
            rotation += Self.spin / Float(Self.spinFramesPerSecond)
        }
        rotation.formTruncatingRemainder(dividingBy: 2 * .pi)
        show(at: now)
    }

    private func turnImage() -> NSImage {
        let steps = Self.spinSteps
        let step = Int((rotation / (2 * .pi) * Float(steps)).rounded())
        let index = (step % steps + steps) % steps
        if let image = turn[index] { return image }
        let image = renderer.image(MenuIconLook(rotation: 2 * .pi * Float(index) / Float(steps), hasDot: hasDot))
        turn[index] = image
        return image
    }

    private func look(at now: Double) -> MenuIconLook {
        var look = MenuIconLook(rotation: rotation, strengths: motion.voice.strengths, hasDot: hasDot)
        if isRecording { return look }
        if isError { look.opacity = 0.4 }
        look.startup = startup?.frame(at: now)
        if let clearingStart, startup != nil {
            look.opacity = 1 - min(1, (now - clearingStart) / Self.clearingDuration)
        }
        if let pulseStart {
            look.size = 1 + 0.16 * Float(sin(.pi * min(1, (now - pulseStart) / Self.pulseDuration)))
        }
        return look
    }
}

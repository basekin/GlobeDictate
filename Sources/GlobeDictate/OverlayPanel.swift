import AppKit
import GlobeDictateCore

/// The floating globe. It never takes focus or clicks. It appears at the bottom centre of the screen with the keyboard focus.
final class OverlayPanel: NSPanel {
    static let size = CGSize(width: 128, height: 128)
    static let startupSize = CGSize(width: 240, height: 240)

    private static let hiddenAlpha = 0.01

    var onStartup: (StartupPhase) -> Void = { _ in }
    var landingSite: () -> LandingSite? = { nil }

    private let renderer: GlobeRenderer
    private let globe: GlobeView
    private(set) var flight: FlightPanel?
    private var startupPhase = StartupPhase.cancelled {
        didSet { if startupPhase != oldValue { onStartup(startupPhase) } }
    }
    /// Changes with every show and hide, so that a delayed step of an older one does nothing.
    private var generation = 0
    /// Changes with every show only: the first frame of a panel that is already leaving still counts.
    private var showCount = 0
    private var shakeEnd = 0.0
    private(set) var isShown = false

    init(renderer: GlobeRenderer) {
        self.renderer = renderer
        globe = GlobeView(renderer: renderer)
        super.init(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        contentView = globe
        setUpAsOverlay()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var mode: GlobeView.Mode { globe.mode }

    /// Appears, or moves, to the bottom centre and reacts to the voice.
    func showListening() { appear(.listening, size: Self.size) }

    /// Plays the startup animation at the bottom centre, the place it flies off from.
    func showStartup() { appear(.startup, size: Self.startupSize) }

    /// Fades out, after the shake if there is one.
    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        endStartup()
        globe.isLeaving = true
        after(max(0, shakeEnd - CACurrentMediaTime())) { [self] in
            globe.fadeOut()
            after(GlobeView.fadeDuration) { [self] in
                removeAtOnce()
            }
        }
    }

    private func appear(_ mode: GlobeView.Mode, size: CGSize) {
        // Where the user is working: the screen of the window that has the keyboard focus.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = OverlayPlacement.bottomCentre(size: size, in: screen.visibleFrame)
        generation += 1
        showCount += 1
        // An interrupted startup takes the panel off the screen, but its picture was just there.
        let wasVisible = isVisible
        endStartup()
        shakeEnd = 0
        isShown = true
        // The last picture must not flash up in the new place. Not quite 0, because the system may
        // stop drawing a window that cannot be seen.
        alphaValue = wasVisible ? Self.hiddenAlpha : 1
        globe.onFirstFrame = wasVisible ? whileThisIsShown { $0.alphaValue = 1 } : nil
        setFrame(frame, display: false)
        globe.appear(mode)
        orderFrontRegardless()
        if mode == .startup { startupPhase = .playing }
    }

    // MARK: - End of the startup

    /// The finished globe leaves for the menu bar, or fades out if it cannot get there.
    private func depart(at departure: Double) {
        guard let site = landingSite(), site.screen == screen else {
            startupPhase = .arrived
            after(StartupTimeline.fadeDuration) { [self] in hide() }
            return
        }
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let flight = FlightPanel(
            renderer: renderer,
            flight: StartupFlight(
                from: start, radius: CGFloat(GlobeRenderer.dustRadius) * frame.width / 2,
                to: site.centre, radius: site.radius, landingSpin: site.spin
            ),
            motion: globe.motion, site: site, departure: departure,
            onFirstFrame: whileThisIsShown { $0.removeAtOnce() }
        )
        self.flight = flight
        startupPhase = .flying
        flight.takeOff()
        after(departure + StartupFlight.duration - CACurrentMediaTime()) { [self] in startupPhase = .arrived }
        after(departure + StartupFlight.duration + StartupFlight.tailDuration - CACurrentMediaTime()) { [self] in
            isShown = false
            endStartup()
        }
    }

    /// Takes a flying globe off the screen; does nothing if there is none.
    private func endStartup() {
        if let flight {
            flight.remove()
            self.flight = nil
            // Still there if the flight did not get as far as its first frame.
            removeAtOnce()
        }
        if startupPhase != .arrived { startupPhase = .cancelled }
    }

    private func removeAtOnce() {
        globe.stop()
        orderOut(nil)
    }

    /// Runs `step` later unless the panel has been shown or hidden again by then.
    private func after(_ delay: TimeInterval, _ step: @escaping () -> Void) {
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) { [weak self] in
            if self?.generation == current { step() }
        }
    }

    /// A first frame is reported a little late. By then the panel may show something else, which
    /// `step` must not touch.
    private func whileThisIsShown(_ step: @escaping (OverlayPanel) -> Void) -> () -> Void {
        let current = showCount
        return { [weak self] in
            if let self, showCount == current { step(self) }
        }
    }
}

extension OverlayPanel: OverlayPresenting {
    func playStartup() { showStartup() }

    func finishStartup() {
        guard isShown, mode == .startup, let departure = globe.signalReady() else { return }
        after(departure - CACurrentMediaTime()) { [self] in depart(at: departure) }
    }

    func show() { showListening() }

    func think() {
        if isShown, mode == .listening { globe.mode = .thinking }
    }

    func shakeEmpty() {
        guard isShown, mode == .thinking else { return }
        globe.shakeEmpty()
        shakeEnd = CACurrentMediaTime() + GlobeView.shakeDuration
    }

    func update(_ features: AudioFeatures) { globe.update(features: features) }
}

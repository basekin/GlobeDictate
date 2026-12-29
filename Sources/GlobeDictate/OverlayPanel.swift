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
    /// On the screen, maybe leaving already.
    private(set) var hint: WaitingHint?
    /// To be told once the globe is not needed any more.
    private var pendingHint: PendingHint?

    private struct PendingHint {
        var shortcut: String?
    }
    private var startupPhase = StartupPhase.cancelled {
        didSet { if startupPhase != oldValue { onStartup(startupPhase) } }
    }
    /// Changes with every show and hide, so that a delayed step of an older one does nothing.
    private var generation = 0
    /// Changes with every show only: the first frame of a panel that is already leaving still counts.
    private var showCount = 0
    /// When the shake or the sign is over.
    private var gestureEnd = 0.0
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

    /// Fades out, after the shake or the sign if there is one.
    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        endStartup()
        globe.isLeaving = true
        after(max(0, gestureEnd - CACurrentMediaTime())) { [self] in
            if showPendingHint() { return }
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
        hint?.remove()
        gestureEnd = 0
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
            showPendingHint()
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

    // MARK: - Hint for a waiting text

    /// True if the hint takes the dots of the globe on the screen, which then needs no farewell.
    @discardableResult
    private func showPendingHint() -> Bool {
        guard let pending = pendingHint, let screen = isVisible ? screen : NSScreen.main ?? NSScreen.screens.first
        else { return false }
        pendingHint = nil
        let isReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let takesGlobe = isVisible && mode != .startup && !isReduced
        let hint = WaitingHint(
            shortcut: pending.shortcut, renderer: renderer, globe: takesGlobe ? globe : nil, screen: screen,
            isReduced: isReduced, onFirstFrame: takesGlobe ? whileThisIsShown { $0.removeAtOnce() } : {}
        )
        guard let hint else { return false }
        self.hint?.remove()
        self.hint = hint
        hint.onRemoved = { [weak self, weak hint] in
            if let self, self.hint === hint { self.hint = nil }
        }
        hint.show()
        // While the display sleeps there is no first frame.
        if takesGlobe { after(0.5) { [self] in removeAtOnce() } }
        return takesGlobe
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
        gestureEnd = CACurrentMediaTime() + GlobeView.shakeDuration
    }

    func give(_ sign: GlobeSign) {
        guard isShown, mode != .startup else { return }
        gestureEnd = globe.give(sign)
    }

    func tellWaiting(shortcut: String?) {
        // Told already.
        if let hint, hint.isStaying, hint.shortcut == shortcut { return }
        pendingHint = PendingHint(shortcut: shortcut)
        if !isShown { showPendingHint() }
    }

    func stopTelling() {
        pendingHint = nil
        hint?.leave(atOnce: true)
    }

    func update(_ features: AudioFeatures) { globe.update(features: features) }
}

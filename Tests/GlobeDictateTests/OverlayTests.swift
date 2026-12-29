import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Without a display that is awake no frame is drawn.
private func displayIsAwake() -> Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }

/// Lets nothing else run on the main thread for a while.
private func holdMain(milliseconds: Double) { Thread.sleep(forTimeInterval: milliseconds / 1000) }

/// Unlike `draw` alone, which does nothing if the display has already asked for this frame.
@MainActor private func drawNow(_ view: GlobeCanvas) {
    view.isPaused = true
    view.draw()
    view.isPaused = false
}

/// These put the real panel on the screen for a moment.
@MainActor
@Suite(.serialized) struct OverlayPanelTests {
    private let panel: OverlayPanel

    init() throws {
        _ = NSApplication.shared
        panel = OverlayPanel(renderer: try GlobeRenderer(mask: worldMask()))
    }

    private var globe: GlobeView { panel.contentView as! GlobeView }

    @Test func neverTakesFocusOrClicks() async {
        #expect(!panel.canBecomeKey && !panel.canBecomeMain)
        #expect(panel.ignoresMouseEvents)
        #expect(globe.isPaused)
        panel.show()
        #expect(panel.isVisible && !panel.isKeyWindow && !NSApp.isActive)
        #expect(panel.frame.size == OverlayPanel.size)
        #expect(globe.layer?.isOpaque == false && !panel.isOpaque)
        // With displays of different scales the new scale arrives a moment later.
        #expect(await eventually {
            let side = OverlayPanel.size.width * panel.backingScaleFactor
            return globe.drawableSize == CGSize(width: side, height: side)
        })
        panel.orderOut(nil)
    }

    @Test func appearsAtTheBottomCentreOfTheFocusedScreen() throws {
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let visible = screen.visibleFrame
        panel.show()
        #expect(panel.frame == OverlayPlacement.bottomCentre(size: OverlayPanel.size, in: visible))
        #expect(panel.frame.midX == visible.midX && panel.frame.minY == visible.minY + OverlayPlacement.bottomGap)
        panel.playStartup()
        #expect(panel.frame == OverlayPlacement.bottomCentre(size: OverlayPanel.startupSize, in: visible))
        // The mouse does not matter.
        panel.show()
        #expect(panel.frame == OverlayPlacement.bottomCentre(size: OverlayPanel.size, in: visible))
        panel.orderOut(nil)
    }

    /// A visible panel that moves stays unseen until its first new frame, so that its last
    /// picture does not flash up in the new place.
    @Test func movingAVisiblePanelHidesTheOldPicture() async throws {
        panel.show()
        #expect(panel.alphaValue == 1)
        try await Task.sleep(for: .milliseconds(200))
        for _ in 0..<5 {
            panel.show()
            #expect(panel.alphaValue < 0.02)
            // Without a display that is awake there is no frame, and nothing to see either.
            if displayIsAwake() {
                #expect(await eventually { panel.alphaValue == 1 })
            }
        }
        panel.orderOut(nil)
    }

    @Test func hidingFadesThenStopsDrawing() async {
        panel.show()
        #expect(!globe.isPaused)
        panel.think()
        #expect(panel.mode == .thinking)
        panel.hide()
        #expect(panel.isVisible)
        #expect(await eventually { !panel.isVisible && globe.isPaused })
    }

    @Test func showingAgainCancelsTheHide() async throws {
        for pause in [0, 20, 80, 130] {
            panel.show()
            panel.think()
            panel.hide()
            try await Task.sleep(for: .milliseconds(pause))
            panel.show()
            try await Task.sleep(for: .milliseconds(250))
            #expect(panel.isVisible && !globe.isPaused && panel.mode == .listening)
        }
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    @Test func emptyResultShakesBeforeHiding() async throws {
        panel.show()
        panel.shakeEmpty()
        panel.think()
        let start = ContinuousClock.now
        panel.shakeEmpty()
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        #expect(ContinuousClock.now - start > .milliseconds(360))
    }

    /// A silent recording shakes although an earlier one is still transcribed.
    @Test func shakeAloneChangesNothingElse() async throws {
        panel.show()
        panel.think()
        panel.shakeEmpty()
        try await Task.sleep(for: .milliseconds(450))
        #expect(panel.isVisible && !globe.isPaused && panel.mode == .thinking)
        // A new recording ends the shake, and its own hide does not wait for it.
        panel.shakeEmpty()
        panel.show()
        #expect(panel.mode == .listening)
        let start = ContinuousClock.now
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        #expect(ContinuousClock.now - start < .milliseconds(300))
    }

    @Test(arguments: [GlobeSign.opened, .closed]) func signIsShownBeforeHiding(_ sign: GlobeSign) async {
        // Not on the screen: nothing to show, and nothing to wait for.
        panel.give(sign)
        #expect(!panel.isVisible)
        panel.show()
        panel.think()
        let start = ContinuousClock.now
        panel.give(sign)
        panel.hide()
        #expect(await eventually { !panel.isVisible && globe.isPaused })
        #expect(ContinuousClock.now - start > .seconds(GlobeSign.duration))
        // A dictation does not wait for it, and starts without the colour.
        panel.show()
        panel.give(sign)
        panel.hide()
        panel.show()
        #expect(globe.nextScene(at: CACurrentMediaTime() + 1).tint == .zero)
        let next = ContinuousClock.now
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        #expect(ContinuousClock.now - next < .milliseconds(600))
    }

    // MARK: - Hint for a waiting text

    /// It waits for the globe, takes its place, and never takes focus or clicks.
    @Test func hintFollowsTheGlobe() async throws {
        panel.show()
        panel.tellWaiting(shortcut: "fn+V")
        #expect(panel.hint == nil)
        panel.think()
        panel.hide()
        #expect(await eventually { panel.hint?.isVisible == true })
        let hint = try #require(panel.hint)
        #expect(!hint.isKeyWindow && !hint.canBecomeKey && !hint.canBecomeMain && hint.ignoresMouseEvents && !NSApp.isActive)
        #expect(await eventually { !panel.isVisible && globe.isPaused })
        // No drawing once it stands still.
        #expect(await eventually { !hint.isDrawing })
        #expect(hint.isVisible)
        // The same again changes nothing.
        panel.tellWaiting(shortcut: "fn+V")
        #expect(panel.hint === hint && !hint.isDrawing)
        panel.stopTelling()
        #expect(hint.isDrawing)
        #expect(await eventually { !hint.isVisible && panel.hint == nil })
    }

    @Test(arguments: [false, true]) func dictationReplacesTheHintAtOnce(isLeaving: Bool) async throws {
        panel.tellWaiting(shortcut: nil)
        let hint = try #require(panel.hint)
        #expect(hint.isVisible)
        if isLeaving { panel.stopTelling() }
        panel.show()
        #expect(!hint.isVisible && !hint.isDrawing && panel.hint == nil)
        #expect(panel.isVisible && panel.mode == .listening)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        // It has been told.
        #expect(panel.hint == nil)
    }

    @Test func hintIsNotShownIfNothingWaitsAnyMore() async {
        panel.show()
        panel.tellWaiting(shortcut: "fn+V")
        panel.stopTelling()
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        #expect(panel.hint == nil)
    }

    private var isDust: Bool { globe.press.frame(at: CACurrentMediaTime()) != nil }

    @Test func dustBecomesTheGlobeWithTheFirstAudio() async throws {
        panel.show()
        try await Task.sleep(for: .milliseconds(600))
        #expect(isDust && !globe.isPaused)
        panel.update(AudioFeatures())
        #expect(isDust)
        #expect(await eventually(timeout: 1) { !isDust })
        // More audio changes nothing; the next recording starts with dust again.
        panel.update(AudioFeatures())
        #expect(!isDust)
        panel.show()
        #expect(isDust)
        panel.orderOut(nil)
    }

    /// Released before the globe is complete: it still completes, and thinks.
    @Test func releaseWhileFormingCompletesTheGlobe() async {
        panel.show()
        panel.update(AudioFeatures())
        panel.think()
        #expect(isDust && panel.mode == .thinking)
        #expect(await eventually(timeout: 1) { !isDust })
        #expect(panel.isVisible && !globe.isPaused)
        panel.hide()
        #expect(await eventually { !panel.isVisible && globe.isPaused })
    }

    @Test func withoutAudioTheDustShakesAndLeaves() async throws {
        panel.show()
        // As the app does when nothing was recorded.
        panel.think()
        panel.shakeEmpty()
        panel.hide()
        try await Task.sleep(for: .milliseconds(200))
        #expect(isDust && globe.press == PressTimeline(start: globe.press.start))
        // A frame between the end of the shake and the start of the fade.
        holdMain(milliseconds: 100)
        drawNow(globe)
        #expect(globe.press == PressTimeline(start: globe.press.start))
        #expect(await eventually { !panel.isVisible && globe.isPaused })
        #expect(globe.press == PressTimeline(start: globe.press.start))
    }

    /// A press without audio while an earlier recording is still transcribed.
    @Test(.enabled("needs a display that is awake") { displayIsAwake() })
    func thinkingAboutAnEarlierRecordingShowsTheGlobe() async {
        panel.show()
        panel.think()
        #expect(await eventually { !isDust })
        #expect(panel.mode == .thinking)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    // MARK: - Startup

    private var flights: [NSWindow] { NSApp.windows.filter { $0 is FlightPanel && $0.isVisible } }

    /// A place in the menu bar of the screen that shows the startup.
    private func land(on screen: NSScreen? = nil) {
        panel.landingSite = { [panel] in
            guard let screen = screen ?? panel.screen else { return nil }
            return LandingSite(
                centre: CGPoint(x: screen.frame.maxX - 300, y: screen.frame.maxY - 15), radius: 7.6, spin: 0.4,
                tint: .one, screen: screen)
        }
    }

    @Test func startupFliesToTheMenuBar() async throws {
        var phases: [StartupPhase] = []
        var arrival = 0.0, departure = 0.0
        panel.onStartup = {
            phases.append($0)
            if $0 == .flying { departure = CACurrentMediaTime() }
            if $0 == .arrived { arrival = CACurrentMediaTime() }
        }
        land()
        panel.playStartup()
        panel.finishStartup()
        // The app may call this again at any time.
        panel.finishStartup()
        #expect(phases == [.playing])
        #expect(await eventually(timeout: 8) { !flights.isEmpty })
        let flight = try #require(panel.flight)
        let screen = try #require(flight.screen)
        #expect(flight.ignoresMouseEvents && !flight.canBecomeKey && !flight.isOpaque && !NSApp.isActive)
        #expect(screen.frame.contains(flight.frame) && flight.frame.width < screen.frame.width)
        #expect(flight.frame.contains(CGPoint(x: screen.frame.maxX - 300, y: screen.frame.maxY - 15)))
        if displayIsAwake() {
            // The globe in the middle goes as soon as the flying one is there, and stays away.
            #expect(await eventually(timeout: 0.5) { !panel.isVisible && globe.isPaused })
        }
        #expect(await eventually(timeout: 2) { phases == [.playing, .flying, .arrived] })
        #expect(abs(arrival - departure - StartupFlight.duration) < 0.15)
        #expect(await eventually(timeout: 1) { flights.isEmpty && panel.flight == nil })
        #expect(!panel.isVisible && globe.isPaused && !panel.isShown)
        #expect(phases == [.playing, .flying, .arrived])
        // Everything works as usual afterwards.
        panel.show()
        #expect(panel.isVisible && panel.alphaValue == 1 && panel.mode == .listening)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        #expect(phases.count == 3)
    }

    @Test(arguments: [0, 60, 350, 760]) func recordingInterruptsTheFlight(afterMilliseconds pause: Int) async throws {
        var phases: [StartupPhase] = []
        panel.onStartup = { phases.append($0) }
        land()
        panel.playStartup()
        panel.finishStartup()
        #expect(await eventually(timeout: 8) { panel.flight != nil })
        try await Task.sleep(for: .milliseconds(pause))
        panel.show()
        #expect(panel.flight == nil && flights.isEmpty)
        #expect(panel.isVisible && !globe.isPaused && panel.mode == .listening)
        #expect(panel.frame.size == OverlayPanel.size)
        #expect(phases.last == (pause > 700 ? .arrived : .cancelled))
        // Nothing left over from the flight touches the recording.
        let count = phases.count
        try await Task.sleep(for: .seconds(1))
        #expect(panel.isVisible && !globe.isPaused && phases.count == count)
        // While the display sleeps no frame is drawn, and the panel waits unseen for its first one.
        #expect(panel.alphaValue == 1 || !displayIsAwake())
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    /// Runs `step` right after take-off, before anything else that waits for the main thread.
    private func atTakeOff<Result>(_ step: @escaping () -> Result) async -> Result {
        await withCheckedContinuation { done in
            panel.onStartup = { phase in
                guard phase == .flying else { return }
                DispatchQueue.main.async {
                    done.resume(returning: step())
                }
            }
            land()
            panel.playStartup()
            panel.finishStartup()
        }
    }

    /// The flight's first frame is finished, but the press comes before the main thread hears of it.
    @Test(.enabled("needs a display that is awake") { displayIsAwake() })
    func recordingSurvivesTheFirstFrameOfAnInterruptedFlight() async throws {
        let isDrawn = await atTakeOff {
            guard let view = panel.flight?.contentView as? GlobeCanvas else { return false }
            drawNow(view)
            let isDrawn = view.onFirstFrame == nil
            holdMain(milliseconds: 50)
            panel.show()
            return isDrawn
        }
        #expect(isDrawn)
        try await Task.sleep(for: .milliseconds(300))
        #expect(panel.isVisible && !globe.isPaused && panel.mode == .listening && panel.alphaValue == 1)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    /// Pressed while the globe in the middle is still on the screen.
    @Test(.enabled("needs a display that is awake") { displayIsAwake() })
    func interruptingTheFlightHidesTheOldPicture() async {
        let (wasVisible, alpha) = await atTakeOff {
            let wasVisible = panel.isVisible
            panel.show()
            return (wasVisible, panel.alphaValue)
        }
        #expect(wasVisible && alpha < 0.02)
        #expect(await eventually { panel.alphaValue == 1 })
        #expect(panel.isVisible && panel.mode == .listening)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    /// The first frame of one appearance must not uncover the next, which has no picture yet.
    @Test(.enabled("needs a display that is awake") { displayIsAwake() })
    func lateFirstFrameDoesNotUncoverTheNextPicture() async throws {
        panel.show()
        try await Task.sleep(for: .milliseconds(200))
        panel.show()
        drawNow(globe)
        #expect(globe.onFirstFrame == nil)
        holdMain(milliseconds: 50)
        // Queued behind the callback of the frame above, so it sees what that has done.
        let alpha = await withCheckedContinuation { done in
            DispatchQueue.main.async { [panel] in done.resume(returning: panel.alphaValue) }
            panel.show()
        }
        #expect(alpha < 0.02)
        #expect(await eventually { panel.alphaValue == 1 })
        panel.orderOut(nil)
    }

    /// Or the old picture would flash up next time.
    @Test func stoppingAlwaysLeavesAnEmptyPicture() async throws {
        for _ in 0..<5 {
            panel.show()
            try await Task.sleep(for: .milliseconds(50))
            globe.draw()
            let last = globe.lastFrame
            globe.stop()
            #expect(globe.lastFrame != last && globe.isPaused)
            panel.orderOut(nil)
        }
    }

    /// Hidden before the first frame of a new place, the panel must not stay unseen for ever.
    @Test func showingAfterAnUnseenHideIsVisible() async {
        panel.show()
        panel.show()
        panel.hide()
        #expect(await eventually { !panel.isVisible })
        panel.show()
        #expect(panel.isVisible && panel.alphaValue == 1)
        panel.orderOut(nil)
    }

    @Test func errorDuringTheFlightRemovesEverything() async {
        land()
        panel.playStartup()
        panel.finishStartup()
        #expect(await eventually(timeout: 8) { panel.flight != nil })
        panel.hide()
        #expect(flights.isEmpty && !panel.isVisible && globe.isPaused && !panel.isShown)
    }

    @Test(.enabled("needs a second display") { await MainActor.run { NSScreen.screens.count > 1 } })
    func startupFadesInPlaceIfTheIconIsOnAnotherScreen() async throws {
        let shown = NSScreen.main
        let other = try #require(NSScreen.screens.first { $0 != shown })
        land(on: other)
        panel.playStartup()
        panel.finishStartup()
        #expect(await eventually(timeout: 8) { panel.flight != nil || !panel.isVisible })
        #expect(panel.flight == nil)
    }

    /// Without a visible icon.
    @Test func startupFadesInPlaceOnceReady() async {
        var phases: [StartupPhase] = []
        panel.onStartup = { phases.append($0) }
        panel.playStartup()
        #expect(panel.mode == .startup && panel.frame.size == OverlayPanel.startupSize)
        // Not a recording, so nothing to think about.
        panel.think()
        #expect(panel.mode == .startup)
        panel.finishStartup()
        #expect(await eventually(timeout: 8) { !panel.isVisible && globe.isPaused })
        #expect(flights.isEmpty && phases == [.playing, .arrived])
    }

    @Test func recordingReplacesTheStartup() async throws {
        panel.playStartup()
        panel.finishStartup()
        panel.show()
        #expect(panel.mode == .listening && panel.frame.size == OverlayPanel.size)
        // Past the moment the startup would have hidden the panel.
        try await Task.sleep(for: .seconds(5.2))
        #expect(panel.isVisible && panel.mode == .listening)
        panel.hide()
        #expect(await eventually { !panel.isVisible })
    }

    @Test func failedLoadingFadesTheStartupOut() async {
        panel.playStartup()
        panel.hide()
        #expect(await eventually { !panel.isVisible && globe.isPaused })
    }

    @Test func shakeStartsAndEndsAtRest() {
        #expect(GlobeView.shake(at: 0) == 0)
        #expect(GlobeView.shake(at: GlobeView.shakeDuration) == 0)
        #expect(abs(GlobeView.shake(at: 0.02)) > 3)
    }
}

/// These put a real panel or menu bar item on the screen for a moment.
@MainActor
@Suite(.serialized) struct MenuBarTests {
    /// The flight has its place and its sharpness on every display, whatever its scale.
    @Test func flightWorksOnEveryScreen() async throws {
        _ = NSApplication.shared
        let renderer = try GlobeRenderer(mask: worldMask())
        for screen in NSScreen.screens {
            let site = LandingSite(
                centre: CGPoint(x: screen.frame.maxX - 300, y: screen.frame.maxY - 15), radius: 7.6, spin: 0.4,
                tint: .one, screen: screen)
            let flight = StartupFlight(
                from: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY), radius: 88,
                to: site.centre, radius: site.radius, landingSpin: site.spin)
            var hasFrame = false
            let panel = FlightPanel(
                renderer: renderer, flight: flight, motion: GlobeMotion(), site: site,
                departure: CACurrentMediaTime(), onFirstFrame: { hasFrame = true })
            panel.takeOff()
            #expect(panel.screen == screen && screen.frame.contains(panel.frame))
            #expect(panel.frame.contains(site.centre) && panel.frame.contains(flight.start))
            if displayIsAwake() { #expect(await eventually { hasFrame }) }
            #expect(panel.backingScaleFactor == screen.backingScaleFactor)
            let canvas = try #require(panel.contentView as? GlobeCanvas)
            #expect(canvas.drawableSize.width == panel.frame.width * screen.backingScaleFactor)
            panel.remove()
            #expect(!panel.isVisible && canvas.isPaused)
        }
    }

    /// Where the real menu bar item is; nil behind a full-screen app, for example.
    private static func realSite() async throws -> LandingSite? {
        _ = NSApplication.shared
        let controller = StatusItemController(mask: try worldMask())
        controller.status.state = .ready
        // Its window needs a moment to get to its place.
        _ = await eventually(timeout: 2) { controller.landingSite != nil }
        return controller.landingSite
    }

    @Test(.enabled("needs a menu bar item that can be seen") { try await realSite() != nil })
    func realItemIsAPlaceToLand() async throws {
        // Something may have covered the menu bar since the condition was checked.
        guard let site = try await Self.realSite() else { return }
        #expect(site.screen.frame.maxY - site.centre.y < 40)
        #expect(site.tint == .one || site.tint == .zero)
        #expect(site.radius == MenuIconRenderer.globeRadius)
    }
}

@MainActor
@Suite struct MenuIconTests {
    private let renderer: MenuIconRenderer
    private let animator: MenuIconAnimator

    init() throws {
        renderer = MenuIconRenderer(mask: try worldMask())
        animator = MenuIconAnimator(renderer: renderer)
    }

    /// In a corner of its own, whatever the globe does, and gone with the update.
    @Test func dotIsShownInEveryPicture() throws {
        func corner(_ image: NSImage) throws -> (dot: CGFloat, gap: CGFloat) {
            let bitmap = try #require(image.representations.last as? NSBitmapImageRep)
            func opacity(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.alphaComponent ?? -1 }
            // At 2x, from the top left: the middle of the dot, and just outside of it.
            return (opacity(30, 5), opacity(25, 10))
        }
        var images: [NSImage] = []
        animator.onImage = { images.append($0) }
        animator.update(state: .ready, isRecording: false)
        #expect(try corner(try #require(images.last)).dot < 0.5)
        animator.hasDot = true
        animator.tick()
        animator.update(state: .listening, isRecording: true)
        animator.update(state: .error("x"), isRecording: false)
        for image in images.dropFirst() {
            #expect(try corner(image).dot == 1)
            #expect(try corner(image).gap < 0.1)
        }
        #expect(images.count >= 4)
        animator.hasDot = false
        #expect(try corner(try #require(images.last)).dot < 0.5)
    }

    /// Only a template image comes out white on one menu bar and black on another at the same time.
    @Test func everyImageIsATemplate() async throws {
        var images: [NSImage] = []
        animator.onImage = { images.append($0) }
        animator.update(state: .loading, isRecording: false)
        animator.follow(.playing)
        animator.tick()
        animator.update(state: .ready, isRecording: false)
        animator.follow(.flying)
        animator.tick()
        animator.follow(.arrived)
        animator.tick()
        animator.update(state: .listening, isRecording: true)
        animator.update(AudioFeatures(bands: .one, rate: 1))
        animator.tick()
        animator.update(state: .error("x"), isRecording: false)
        animator.isSeen = false
        animator.isSeen = true
        animator.update(state: .ready, isRecording: false)
        for _ in 0..<130 { animator.tick() }
        #expect(images.count > 140)
        for image in images {
            #expect(image.isTemplate && image.size == NSSize(width: 18, height: 18))
            #expect(image.representations.map(\.pixelsWide) == [18, 36])
        }
    }

    @Test func turnsSlowlyFromStoredPictures() async throws {
        var images: [NSImage] = []
        animator.update(state: .ready, isRecording: false)
        #expect(animator.framesPerSecond == MenuIconAnimator.spinFramesPerSecond)
        animator.onImage = { images.append($0) }
        for _ in 0..<(2 * MenuIconAnimator.spinSteps) { animator.tick() }
        #expect(Set(images.map(ObjectIdentifier.init)).count == MenuIconAnimator.spinSteps)
        #expect(zip(images, images.dropFirst(MenuIconAnimator.spinSteps)).allSatisfy { $0 === $1 })
        #expect(zip(images, images.dropFirst()).allSatisfy { $0 !== $1 })
        // And the timer really runs.
        images = []
        let start = ContinuousClock.now
        #expect(await eventually { images.count >= 5 })
        #expect(ContinuousClock.now - start > .milliseconds(400))
    }

    /// Recording shows the globe instead of the dust, and it turns like any other.
    @Test func turnsWhileRecordingDuringLoading() throws {
        var now = 100.0
        var pictures: [Data] = []
        let animator = MenuIconAnimator(renderer: renderer, clock: { now })
        animator.onImage = { image in image.tiffRepresentation.map { pictures.append($0) } }
        animator.update(state: .loading, isRecording: true)
        for _ in 0..<20 {
            now += 0.05
            animator.tick()
        }
        #expect(pictures.count == 21 && pictures.first != pictures.last)
    }

    @Test func restsInErrorAndWhileNobodySees() {
        animator.update(state: .ready, isRecording: false)
        animator.isSeen = false
        #expect(animator.framesPerSecond == 0)
        animator.update(state: .listening, isRecording: true)
        #expect(animator.framesPerSecond == 0)
        animator.isSeen = true
        #expect(animator.framesPerSecond == MenuIconAnimator.liveFramesPerSecond)
        animator.update(state: .error("x"), isRecording: false)
        #expect(animator.framesPerSecond == 0)
        animator.update(state: .ready, isRecording: false)
        #expect(animator.framesPerSecond > 0)
    }

    @Test func voiceFadesBeforeTheIconTurnsOn() async {
        animator.update(state: .listening, isRecording: true)
        animator.update(AudioFeatures(bands: .one, rate: 1))
        #expect(await eventually { animator.framesPerSecond == MenuIconAnimator.liveFramesPerSecond })
        // By hand, as the timer may come late on a busy Mac.
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(20))
            animator.tick()
        }
        animator.update(state: .transcribing, isRecording: false)
        #expect(animator.framesPerSecond == MenuIconAnimator.liveFramesPerSecond)
        #expect(await eventually(timeout: 2) { animator.framesPerSecond == MenuIconAnimator.spinFramesPerSecond })
    }

    /// Mean opacity of the icon.
    private func coverage(_ image: NSImage?) throws -> Double {
        let bitmap = try #require(image?.representations.last as? NSBitmapImageRep)
        var sum = 0.0
        for x in 0..<36 { for y in 0..<36 { sum += Double(bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) } }
        return sum / 1296
    }

    /// Wherever the globe has turned to, even with the empty Pacific in front.
    @Test func voiceShowsAtEveryAngle() throws {
        for step in 0..<12 {
            let rotation = 2 * .pi * Float(step) / 12
            let quiet = try coverage(renderer.image(MenuIconLook(rotation: rotation)))
            for bands in [[1, 3], [2, 5], [4, 6]] {
                let strengths = speaking(0.7, bands: bands).motion.voice.strengths
                let loud = try coverage(renderer.image(MenuIconLook(rotation: rotation, strengths: strengths)))
                #expect(loud > 1.07 * quiet, "\(loud) \(quiet) step \(step) bands \(bands)")
            }
        }
    }

    /// There is never a second globe while the big one is on its way.
    @Test func globeAppearsOnlyWhenTheBigOneLands() async throws {
        var image: NSImage?
        animator.onImage = { image = $0 }
        animator.update(state: .loading, isRecording: false)
        animator.follow(.playing)
        animator.update(state: .ready, isRecording: false)
        // Longer than the icon's own startup would take: still dust.
        try await Task.sleep(for: .seconds(5.2))
        #expect(animator.framesPerSecond == MenuIconAnimator.liveFramesPerSecond)
        let globe = try coverage(renderer.image(MenuIconLook()))
        #expect(try coverage(image) < 0.8 * globe)
        animator.follow(.flying)
        #expect(await eventually(timeout: 3) { (try? coverage(image)) == 0 })
        animator.follow(.arrived)
        #expect(try coverage(image) > 0.9 * globe)
        #expect(await eventually(timeout: 1) { animator.framesPerSecond == MenuIconAnimator.spinFramesPerSecond })
    }

    /// A hotkey press ends the big startup: a ready model means a globe, a loading one the icon's own dust.
    @Test func interruptedStartupLeavesTheIconRight() async throws {
        animator.update(state: .loading, isRecording: false)
        animator.follow(.playing)
        animator.follow(.cancelled)
        animator.update(state: .loading, isRecording: true)
        animator.update(state: .loading, isRecording: false)
        #expect(animator.framesPerSecond == MenuIconAnimator.liveFramesPerSecond)
        animator.update(state: .ready, isRecording: false)
        #expect(await eventually(timeout: 8) { animator.framesPerSecond == MenuIconAnimator.spinFramesPerSecond })

        animator.update(state: .loading, isRecording: false)
        animator.follow(.playing)
        animator.update(state: .ready, isRecording: false)
        animator.follow(.flying)
        animator.follow(.cancelled)
        #expect(animator.framesPerSecond == MenuIconAnimator.spinFramesPerSecond)
    }

    @Test func iconIsDimmedOnError() throws {
        func densest(_ opacity: CGFloat) throws -> CGFloat {
            let icon = try #require(renderer.bitmap(MenuIconLook(opacity: opacity), scale: 2))
            return (0..<1296).compactMap { icon.colorAt(x: $0 % 36, y: $0 / 36)?.alphaComponent }.max() ?? 0
        }
        #expect(try densest(1) > 0.95)
        #expect(abs(try densest(0.4) - 0.4) < 0.02)
    }

    @Test func startupStaysInsideTheIcon() throws {
        for ready in stride(from: 1.0, to: 2.3, by: 0.32) {
            var timeline = StartupTimeline(start: 0)
            timeline.signalReady(at: ready)
            for time in stride(from: 0, to: try #require(timeline.end), by: 0.1) {
                let icon = try #require(renderer.bitmap(MenuIconLook(startup: timeline.frame(at: time)), scale: 2))
                for i in 0..<36 {
                    for (x, y) in [(i, 0), (i, 35), (0, i), (35, i)] {
                        #expect(icon.colorAt(x: x, y: y)?.alphaComponent ?? 1 < 0.5, "\(time) s, ready \(ready)")
                    }
                }
            }
        }
    }
}

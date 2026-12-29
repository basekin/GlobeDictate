import AppKit
import GlobeDictateCore

/// The course of the hint for a waiting text: the dots of the globe, or dust, gather to a small
/// globe and the keys that type it, stand still for a while and leave as dust. Times are `CACurrentMediaTime`.
struct HintCourse {
    static let gathering = 1.0
    static let standing = 5.0
    static let leaving = 0.9
    /// When the user has pressed the keys.
    static let leavingAtOnce = 0.45
    static let fading = 0.25
    private static let appearing = 0.3
    /// Dust is seen for a moment before it gathers.
    private static let dustTime = 0.35

    /// When the dots stand still, and the picture does not change any more.
    let arrival: Double
    /// When the hint began, and when its dots begin to gather.
    private let origin: Double
    private let start: Double
    private let isReduced: Bool
    private var press: PressTimeline
    /// Of the globe at the start, which may be fading out already.
    private let firstVisibility: Float
    private var leave: (start: Double, duration: Double)?

    /// `press`: how far the globe that is there has formed; nil if there is none. `visibility` is its own. `isReduced`: the user
    /// wants less motion, so everything fades in its place.
    init(from press: PressTimeline?, visibility: Float = 1, at now: Double, isReduced: Bool) {
        firstVisibility = press == nil ? 0 : visibility
        self.isReduced = isReduced
        self.press = press ?? PressTimeline(start: now)
        let start = now + (press == nil ? Self.dustTime : 0)
        // Does nothing if it is a globe already.
        self.press.form(at: start)
        origin = now
        self.start = isReduced ? now : start
        arrival = self.start + (isReduced ? Self.fading : Self.gathering)
    }

    var end: Double? { leave.map { $0.start + $0.duration } }

    /// Only the first call counts, unless a later one ends earlier.
    mutating func leave(at now: Double, atOnce: Bool) {
        let duration = isReduced ? Self.fading : atOnce ? Self.leavingAtOnce : Self.leaving
        if end.map({ now + duration < $0 }) ?? true { leave = (now, duration) }
    }

    func scene(at now: Double, shape: WordShape, motion: GlobeMotion) -> GlobeScene {
        func progress(_ start: Double, _ duration: Double) -> Float { Float(min(max((now - start) / duration, 0), 1)) }
        let left = leave.map { progress($0.start, $0.duration) } ?? 0
        let panel = shape.layout.panel
        var scene = GlobeScene(motion: motion)
        if isReduced {
            scene.word = .init(shape: shape, gathered: 1)
            scene.visibility = min(progress(start, Self.fading), 1 - left)
        } else {
            scene.show(press.frame(at: now))
            // Dust comes softly, and a globe that was fading comes back as softly while it flies apart.
            scene.visibility = firstVisibility + (1 - firstVisibility) * progress(origin, Self.appearing)
            scene.word = .init(shape: shape, gathered: progress(start, Self.gathering), left: left)
        }
        // In this panel the globe has the size and the place that it has in its own.
        scene.radius *= Float(OverlayPanel.size.width / panel.width)
        scene.centre = [0, Float(HintLayout.middleHeight - panel.height / 2)]
        return scene
    }
}

/// Tells for a few seconds that a text is waiting and how to type it, in the place of the globe. Never
/// shows the text. Made for one hint; it never takes focus or clicks.
final class WaitingHint: NSPanel {
    /// It is off the screen for good.
    var onRemoved: () -> Void = {}
    let shortcut: String?
    private let view: HintView
    private var isLeaving = false
    private var isRemoved = false

    /// `globe` is the one on the screen, whose dots are taken; `onFirstFrame` runs once they are there,
    /// so that it can go.
    init?(
        shortcut: String?, renderer: GlobeRenderer, globe: GlobeView? = nil, screen: NSScreen,
        isReduced: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        onFirstFrame: @escaping () -> Void = {}
    ) {
        self.shortcut = shortcut
        let layout = HintLayout(shortcut: shortcut)
        guard let shape = renderer.makeWord(layout, scale: screen.backingScaleFactor) else { return nil }
        let course = HintCourse(
            from: globe?.press, visibility: globe?.visibility(at: CACurrentMediaTime()) ?? 0, at: CACurrentMediaTime(), isReduced: isReduced
        )
        view = HintView(renderer: renderer, shape: shape, motion: globe?.motion ?? GlobeMotion(), course: course)
        super.init(
            contentRect: OverlayPlacement.bottomCentre(size: layout.panel, in: screen.visibleFrame),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        contentView = view
        setUpAsOverlay()
        view.onFirstFrame = onFirstFrame
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isStaying: Bool { !isLeaving && !isRemoved }
    /// Nothing is drawn while the hint stands still.
    var isDrawing: Bool { !view.isPaused }

    func show() {
        view.isPaused = false
        orderFrontRegardless()
        let arrival = view.course.arrival
        // A little later, so that the last frame has been drawn.
        at(arrival + 0.1) { [self] in if !isLeaving { view.isPaused = true } }
        at(arrival + HintCourse.standing) { [self] in if !isLeaving { leave(atOnce: false) } }
    }

    /// The dots fly off. `atOnce`: the hint has done its work.
    func leave(atOnce: Bool) {
        guard !isRemoved else { return }
        isLeaving = true
        view.course.leave(at: CACurrentMediaTime(), atOnce: atOnce)
        view.isPaused = false
        at(view.course.end ?? 0) { [self] in remove() }
    }

    /// Without any farewell, for the globe of a dictation.
    func remove() {
        guard !isRemoved else { return }
        isRemoved = true
        view.onFirstFrame = nil
        view.isPaused = true
        orderOut(nil)
        onRemoved()
    }

    private func at(_ time: Double, _ step: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, time - CACurrentMediaTime())) { [weak self] in
            if self?.isRemoved == false { step() }
        }
    }
}

private final class HintView: GlobeCanvas {
    var course: HintCourse
    private let shape: WordShape
    private var motion: GlobeMotion
    private var lastFrame: Double?

    init(renderer: GlobeRenderer, shape: WordShape, motion: GlobeMotion, course: HintCourse) {
        self.shape = shape
        self.motion = motion
        self.course = course
        super.init(renderer: renderer)
    }

    override func nextScene(at now: Double) -> GlobeScene {
        // A small globe that has come to rest stays as it is.
        if now < course.arrival { motion.advance(by: Float(lastFrame.map { now - $0 } ?? 0), target: nil) }
        lastFrame = now
        return course.scene(at: now, shape: shape, motion: motion)
    }
}

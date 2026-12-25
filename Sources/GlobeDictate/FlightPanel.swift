import AppKit
import GlobeDictateCore

/// Where the startup globe lands: the icon in the menu bar.
struct LandingSite {
    /// Of the icon's globe, on the screen.
    var centre: CGPoint
    var radius: CGFloat
    /// Radians per second at which the icon turns.
    var spin: Float
    /// The colour in which macOS draws the icon there: white or black.
    var tint: SIMD3<Float>
    var screen: NSScreen
}

/// Shows the startup globe on its way to the menu bar. Made for one flight and only as large as its
/// path; it never takes focus or clicks.
final class FlightPanel: NSPanel {
    private let view: FlightView

    /// `departure` is a `CACurrentMediaTime`. `onFirstFrame` runs once the flying globe is there, so
    /// that the one it replaces can go.
    init(
        renderer: GlobeRenderer, flight: StartupFlight, motion: GlobeMotion, site: LandingSite,
        departure: Double, onFirstFrame: @escaping () -> Void
    ) {
        let frame = flight.bounds.intersection(site.screen.frame).integral
        view = FlightView(
            renderer: renderer, flight: flight, motion: motion, tint: site.tint,
            middle: CGPoint(x: frame.midX, y: frame.midY), departure: departure
        )
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        contentView = view
        setUpAsOverlay()
        view.onFirstFrame = onFirstFrame
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func takeOff() {
        view.isPaused = false
        orderFrontRegardless()
    }

    func remove() {
        view.onFirstFrame = nil
        view.isPaused = true
        orderOut(nil)
    }
}

extension NSPanel {
    /// Transparent, above other windows, on all Spaces, and invisible to the mouse.
    func setUpAsOverlay() {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }
}

private final class FlightView: GlobeCanvas {
    private let flight: StartupFlight
    private let motion: GlobeMotion
    private let tint: SIMD3<Float>
    /// Of the view, on the screen.
    private let middle: CGPoint
    private let departure: Double

    init(
        renderer: GlobeRenderer, flight: StartupFlight, motion: GlobeMotion, tint: SIMD3<Float>,
        middle: CGPoint, departure: Double
    ) {
        self.flight = flight
        self.motion = motion
        self.tint = tint
        self.middle = middle
        self.departure = departure
        super.init(renderer: renderer)
    }

    override func nextScene(at now: Double) -> GlobeScene {
        .flying(flight, after: now - departure, motion: motion, tint: tint, middle: middle, width: bounds.width)
    }
}

extension GlobeScene {
    /// The globe `time` seconds after its departure, in a view of this width around `middle`.
    static func flying(
        _ flight: StartupFlight, after time: Double, motion: GlobeMotion, tint: SIMD3<Float>,
        middle: CGPoint, width: CGFloat
    ) -> GlobeScene {
        let steps = 32
        let trail = (0...steps).map { step in
            let then = time - StartupFlight.tailDuration * Double(step) / Double(steps)
            let centre = flight.centre(at: then)
            return SIMD3(Float(centre.x - middle.x), Float(centre.y - middle.y), Float(flight.radius(at: then)))
        }
        return GlobeScene(
            motion: motion,
            startup: flight.frame(at: time),
            radius: trail[0].z / Float(width / 2),
            centre: SIMD2(trail[0].x, trail[0].y),
            flight: Flight(
                tint: tint, glyph: StartupFlight.glyph(at: time),
                showsGlobe: time < StartupFlight.duration, trail: trail
            )
        )
    }
}

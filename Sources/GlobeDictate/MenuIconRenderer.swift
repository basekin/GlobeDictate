import AppKit
import GlobeDictateCore
import simd

/// What one picture of the menu bar globe shows.
struct MenuIconLook {
    /// Radians eastward; see `GlobeProjection`.
    var rotation = GlobeMotion().rotationY
    var strengths = VoiceBands.Values.zero
    /// Set while the globe is still dust.
    var startup: StartupFrame?
    var size: Float = 1
    var opacity: CGFloat = 1
    /// A small dot in the corner: there is something new in the menu.
    var hasDot = false
}

/// Draws the globe for the menu bar as a template image: only its opacity counts, and macOS gives it
/// the colour of the neighbouring icons, white on one menu bar and black on another. 18 pt, crisp on
/// 1x and 2x screens.
final class MenuIconRenderer {
    static let size: CGFloat = 18
    /// 1,200 dots run together at this size; these few still show the continents.
    static let landCount = 420
    /// Dots at sea show only where the voice is, so that it is seen over oceans too.
    static let seaCount = 230
    /// Of a dot, in globe radii.
    static let dotShare: Float = 0.052
    /// Of the globe, at rest and among the dust, in points.
    static let globeRadius: CGFloat = 7.6
    private static let dustRadius: Float = 5.4
    /// The outline keeps the globe round where there is only sea.
    private static let rimWidth: CGFloat = 0.7
    private static let rimOpacity: CGFloat = 0.65
    /// How far the voice raises the globe, in globe radii; more would not fit into the icon.
    private static let voiceHeight: Float = 0.16
    /// From the centre of the icon, and the gap that sets the dot apart from the globe.
    private static let dotCentre = SIMD2<Float>(6, 6)
    private static let dotRadius: Float = 2.2
    private static let dotGap: Float = 1.2

    private struct Dot {
        let base: SIMD3<Float>
        let isLand: Bool
        let seed: StartupSeed
    }

    private let dots: [Dot]

    init(mask: LandMask) {
        let count = Self.landCount + Self.seaCount
        dots = GlobePoints.generate(
            count: count, mask: mask, oceanFraction: Float(Self.seaCount) / Float(count), seed: 3
        ).enumerated().map { Dot(base: $1.position, isLand: $1.isLand, seed: StartupSeed(index: $0)) }
    }

    func image(_ look: MenuIconLook) -> NSImage {
        let image = NSImage(size: NSSize(width: Self.size, height: Self.size))
        for scale in [1, 2] {
            if let bitmap = bitmap(look, scale: scale) { image.addRepresentation(bitmap) }
        }
        image.isTemplate = true
        image.accessibilityDescription = "Globe Dictate"
        return image
    }

    func bitmap(_ look: MenuIconLook, scale: Int) -> NSBitmapImageRep? {
        let pixels = Int(Self.size) * scale
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.translateBy(x: Self.size / 2, y: Self.size / 2)
        // As one layer, so that overlapping dots do not add up when it is dimmed.
        context.setAlpha(look.opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw(look, in: context)
        context.endTransparencyLayer()
        if look.hasDot { drawDot(in: context) }
        guard let image = context.makeImage() else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = NSSize(width: Self.size, height: Self.size)
        return bitmap
    }

    private func draw(_ look: MenuIconLook, in context: CGContext) {
        let startup = look.startup ?? StartupTimeline.finished
        let formed = startup.formed
        let rotation = GlobeProjection.rotation(rotationY: look.rotation, tilt: startup.tilt)
        // The dust reaches much further than the globe.
        let radius = look.size * (Self.dustRadius + (Float(Self.globeRadius) - Self.dustRadius) * formed)

        let isSpeaking = look.strengths != .zero
        drawRim(look.strengths, radius: radius, opacity: Self.rimOpacity * CGFloat(formed), in: context)

        // One by one: a single path with all dots takes several times as long to fill.
        context.setFillColor(gray: 0, alpha: 1)
        for dot in dots where dot.isLand || isSpeaking && startup.formed == 1 {
            var position = StartupChoreography.position(base: dot.base, seed: dot.seed, frame: startup)
            let landed = StartupChoreography.landed(seed: dot.seed, frame: startup)
            // The voice: dots in its regions grow and rise.
            let reaction = isSpeaking ? VoiceRegions.reaction(at: rotation * dot.base, to: look.strengths) : 0
            position *= 1 + Self.voiceHeight * reaction
            let place = GlobeProjection.project(position, rotation: rotation)
            // Dust shows on both sides; it only disappears behind the globe as it lands.
            guard place.depth > 0 || landed < 0.8 else { continue }
            let growth = dot.isLand ? 1 + 0.8 * reaction : min(1.8, 2.6 * reaction)
            guard growth > 0.3 else { continue }
            context.fillEllipse(in: Self.circle(SIMD2(place.x, place.y) * radius, Self.dotShare * radius * growth))
        }
    }

    /// The outline, which the voice pushes outwards.
    private func drawRim(
        _ strengths: VoiceBands.Values, radius: Float, opacity: CGFloat, in context: CGContext
    ) {
        let inner = radius - Float(Self.rimWidth) / 2
        context.setStrokeColor(gray: 0, alpha: opacity)
        context.setLineWidth(Self.rimWidth)
        guard strengths != .zero else {
            context.strokeEllipse(in: Self.circle(.zero, inner))
            return
        }
        let corners = (0..<60).map { corner in
            let angle = 2 * .pi * Float(corner) / 60
            let direction = SIMD3(cos(angle), sin(angle), 0)
            let raised = inner * (1 + Self.voiceHeight * VoiceRegions.reaction(at: direction, to: strengths))
            return CGPoint(x: CGFloat(raised * direction.x), y: CGFloat(raised * direction.y))
        }
        context.addLines(between: corners)
        context.closePath()
        context.strokePath()
    }

    private func drawDot(in context: CGContext) {
        context.setAlpha(1)
        context.setBlendMode(.clear)
        context.fillEllipse(in: Self.circle(Self.dotCentre, Self.dotRadius + Self.dotGap))
        context.setBlendMode(.normal)
        context.setFillColor(gray: 0, alpha: 1)
        context.fillEllipse(in: Self.circle(Self.dotCentre, Self.dotRadius))
    }

    private static func circle(_ centre: SIMD2<Float>, _ radius: Float) -> CGRect {
        CGRect(
            x: CGFloat(centre.x - radius), y: CGFloat(centre.y - radius),
            width: CGFloat(2 * radius), height: CGFloat(2 * radius)
        )
    }
}

import GlobeDictateCore
import Metal
import simd

/// What one frame of the globe shows.
struct GlobeScene {
    var motion = GlobeMotion()
    /// Set while the globe is still dust, at startup and after a hotkey press.
    var startup: StartupFrame?
    /// Of the globe, as a share of half the view's width.
    var radius = GlobeRenderer.restingRadius
    /// Size of a grain of dust relative to the globe.
    var grain: Float = 1
    /// 0 hidden, 1 shown; also scales the globe a little.
    var visibility: Float = 1
    /// Of the globe from the middle of the view, in points to the right and up.
    var centre = SIMD2<Float>.zero
    /// Added to the turning of `motion`, in radians.
    var turn: Float = 0
    /// A colour for the dots, and how much they take on of it, 0...1.
    var tint = SIMD4<Float>.zero
    /// Set while the globe flies to the menu bar.
    var flight: Flight?
    /// Set while the dots become a word, are it, or leave it.
    var word: Word?

    struct Word {
        var shape: WordShape
        /// How far the dots have gathered, and then how far they have left, 0...1.
        var gathered: Float
        var left: Float = 0
    }

    struct Flight {
        /// The colour of the menu bar icon, and how far the globe has taken on its look, 0...1.
        var tint: SIMD3<Float>
        var glyph: Float
        /// False once the globe has landed and only the tail is left.
        var showsGlobe = true
        /// Where the globe was, from now back to `StartupFlight.tailDuration` ago, evenly spaced:
        /// its centre as above and its radius in points.
        var trail: [SIMD3<Float>]
    }

    /// The next moment after a hotkey press: `frame` is nil once the globe is there. The dust
    /// needs more room than the globe, so the picture grows as the globe forms.
    mutating func show(_ frame: StartupFrame?) {
        startup = frame
        let formed = frame?.formed ?? 1
        let dust = GlobeRenderer.pressDustRadius
        radius = dust + (GlobeRenderer.restingRadius - dust) * formed
        grain = 1.3
    }
}

/// Draws the dotted globe with Metal. All the slow setup is in `init`.
final class GlobeRenderer {
    enum SetupError: Error {
        case noDevice, noBuffer
    }

    static let pointCount = 10_000
    /// More than the few percent the globe needs at rest: sea dots carry the red over oceans.
    static let oceanFraction: Float = 0.3
    /// Radius of the globe as a share of half the view. Leaves room for the bulges.
    static let restingRadius: Float = 0.74
    /// The same while there is dust: the thrown dust and the tails reach up to 1.8 times as far.
    static let dustRadius: Float = 0.53
    /// After a hotkey press the globe grows while the last dust still flies, so it starts smaller.
    static let pressDustRadius: Float = 0.5
    /// Opacity of the pale ball behind the dots.
    static let bodyStrength: Float = 0.48
    /// Grains in the tail of the flying globe.
    static let tailCount = 5_000
    static let pixelFormat = MTLPixelFormat.bgra8Unorm

    // The three structs below have the same layout as in GlobeShaders.
    struct Point {
        var base: SIMD4<Float>
        var dust: SIMD4<Float>
        var flight: SIMD4<Float>
        var look: SIMD4<Float>
    }

    struct Uniforms {
        var rotation: simd_float3x3
        var look: SIMD4<Float>
        var startup: SIMD4<Float>
        var view: SIMD4<Float>
        var motion: SIMD4<Float>
        var glyph: SIMD4<Float>
        var tint: SIMD4<Float>
        var regions: Regions
    }

    /// An array of `VoiceBands.count` in the shader.
    typealias Regions = (
        SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>
    )

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let dots: MTLRenderPipelineState
    private let body: MTLRenderPipelineState
    private let veil: MTLRenderPipelineState
    private let tail: MTLRenderPipelineState
    private let wordDots: MTLRenderPipelineState
    private let plate: MTLRenderPipelineState
    private let caption: MTLRenderPipelineState
    private let points: MTLBuffer

    init(mask: LandMask) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw SetupError.noDevice
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: GlobeShaders.source, options: nil)
        dots = try Self.pipeline("dotVertex", "dotFragment", library, device)
        body = try Self.pipeline("bodyVertex", "bodyFragment", library, device)
        veil = try Self.pipeline("bodyVertex", "veilFragment", library, device, multiplies: true)
        tail = try Self.pipeline("tailVertex", "dotFragment", library, device)
        wordDots = try Self.pipeline("dotVertex", "dotFragment", library, device, isWord: true)
        plate = try Self.pipeline("bodyVertex", "plateFragment", library, device)
        caption = try Self.pipeline("captionVertex", "captionFragment", library, device)

        let points = Self.makePoints(mask: mask)
        guard let buffer = device.makeBuffer(
            bytes: points, length: MemoryLayout<Point>.stride * points.count, options: .storageModeShared
        ) else { throw SetupError.noBuffer }
        self.points = buffer
    }

    private static func pipeline(
        _ vertex: String, _ fragment: String, _ library: MTLLibrary, _ device: MTLDevice,
        multiplies: Bool = false, isWord: Bool = false
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        let constants = MTLFunctionConstantValues()
        var isWord = isWord
        constants.setConstantValue(&isWord, type: .bool, index: 0)
        descriptor.vertexFunction = try library.makeFunction(name: vertex, constantValues: constants)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let target = descriptor.colorAttachments[0]!
        target.pixelFormat = pixelFormat
        // Colours are premultiplied, as the window server expects them.
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        if multiplies {
            target.sourceRGBBlendFactor = .zero
            target.sourceAlphaBlendFactor = .zero
            target.destinationRGBBlendFactor = .sourceAlpha
            target.destinationAlphaBlendFactor = .sourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func makePoints(mask: LandMask) -> [Point] {
        let globe = GlobePoints.generate(
            count: pointCount, mask: mask, oceanFraction: oceanFraction, seed: 7
        )
        return globe.enumerated().map { index, point in
            let seed = StartupSeed(index: index)
            // Many small dots and a few large ones, as if sprinkled.
            let random = (seed.kick * 97).truncatingRemainder(dividingBy: 1)
            let size = 0.5 + 1.1 * random * random.squareRoot()
            let tone = (seed.kick * 389).truncatingRemainder(dividingBy: 1)
            return Point(
                base: SIMD4(point.position, point.isLand ? 1 : 0),
                dust: SIMD4(seed.offset, seed.side),
                flight: SIMD4(seed.lag, seed.loose, seed.kick, seed.landing),
                look: SIMD4(size, tone, seed.kick, 0)
            )
        }
    }

    /// `size` is the drawable's in pixels, `scale` its pixels per point.
    static func uniforms(for scene: GlobeScene, size: SIMD2<Float>, scale: Float) -> Uniforms {
        // Without a startup frame the globe is finished.
        let startup = scene.startup ?? StartupTimeline.finished
        let opacity = scene.visibility * startup.visibility
        let half = size.x / 2
        let centre = scene.centre * scale / half
        return Uniforms(
            rotation: GlobeProjection.rotation(rotationY: scene.motion.rotationY + scene.turn, tilt: startup.tilt),
            look: SIMD4(bodyStrength * startup.formed, scene.motion.thinking, opacity, scene.grain),
            startup: SIMD4(startup.looseness, startup.orbit, startup.turn, startup.fall),
            view: SIMD4(
                scene.radius * (0.86 + 0.14 * scene.visibility), half, scale, simd_smoothstep(0, 0.4, startup.time)
            ),
            motion: SIMD4(scene.motion.time, centre.x, centre.y, size.x / size.y),
            glyph: SIMD4(scene.flight?.tint ?? .zero, scene.flight?.glyph ?? 0),
            tint: scene.tint,
            regions: regions(scene.motion.voice.strengths)
        )
    }

    private static func regions(_ strengths: VoiceBands.Values) -> Regions {
        func region(_ band: Int) -> SIMD4<Float> { SIMD4(VoiceRegions.directions[band], strengths[band]) }
        return (region(0), region(1), region(2), region(3), region(4), region(5), region(6))
    }

    /// For `GlobeScene.word`. nil if there is no memory for it.
    func makeWord(_ layout: HintLayout, scale: CGFloat) -> WordShape? {
        let points = Array(UnsafeBufferPointer(
            start: points.contents().bindMemory(to: Point.self, capacity: Self.pointCount), count: Self.pointCount
        ))
        return WordShape(layout, points: points, device: device, scale: scale)
    }

    /// Returns the command buffer with the frame encoded, not yet committed.
    func encode(_ scene: GlobeScene, into pass: MTLRenderPassDescriptor, scale: Float) -> MTLCommandBuffer? {
        guard let texture = pass.colorAttachments[0].texture,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        var uniforms = Self.uniforms(for: scene, size: SIMD2(Float(texture.width), Float(texture.height)), scale: scale)
        encoder.setVertexBuffer(points, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        if let trail = scene.flight?.trail {
            encoder.setRenderPipelineState(tail)
            encoder.setVertexBytes(trail, length: MemoryLayout<SIMD3<Float>>.stride * trail.count, index: 2)
            var last = UInt32(trail.count - 1)
            encoder.setVertexBytes(&last, length: 4, index: 3)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.tailCount)
        }
        if let word = scene.word {
            var uniforms = word.shape.uniforms(for: word, globeRadius: scene.radius * Float(texture.width) / 2 / scale)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<WordShape.Uniforms>.stride, index: 4)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WordShape.Uniforms>.stride, index: 4)
            encoder.setVertexBuffer(word.shape.places, offset: 0, index: 5)
            drawGlobe(with: encoder, body: plate, dots: wordDots)
            encoder.setRenderPipelineState(caption)
            encoder.setFragmentTexture(word.shape.caption, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else if scene.flight?.showsGlobe ?? true {
            drawGlobe(with: encoder, body: body, dots: dots)
        }
        // Not needed at full opacity, and a flight covers a large part of the screen.
        if uniforms.look.z < 1 {
            encoder.setRenderPipelineState(veil)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return commands
    }

    private func drawGlobe(
        with encoder: MTLRenderCommandEncoder, body: MTLRenderPipelineState, dots: MTLRenderPipelineState
    ) {
        encoder.setRenderPipelineState(body)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setRenderPipelineState(dots)
        // Back to front.
        for var layer in UInt32(0)..<2 {
            encoder.setVertexBytes(&layer, length: 4, index: 2)
            // Halos below all dots of the layer, or they would eat into neighbouring dots.
            for var isHalo in [true, false] {
                encoder.setVertexBytes(&isHalo, length: 1, index: 3)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.pointCount)
            }
        }
    }
}

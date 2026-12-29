import AppKit
import Metal
import simd

/// What the renderer needs to turn the globe's dots into the hint for a waiting text. Made once per hint.
final class WordShape {
    /// Same layout as Word in GlobeShaders.
    struct Uniforms {
        var course: SIMD4<Float>
        var plate: SIMD4<Float>
        var caption: SIMD4<Float>
        var globe: SIMD4<Float>
    }

    let layout: HintLayout
    let places: MTLBuffer
    let caption: MTLTexture
    private let captionSize: CGSize

    /// `scale`: pixels per point of the screen.
    init?(_ layout: HintLayout, points: [GlobeRenderer.Point], device: MTLDevice, scale: CGFloat) {
        let places = Self.places(layout, points)
        guard let buffer = device.makeBuffer(
            bytes: places, length: MemoryLayout<SIMD4<Float>>.stride * places.count, options: .storageModeShared
        ), let (texture, size) = Self.caption(layout.caption, device, scale) else { return nil }
        self.layout = layout
        self.places = buffer
        caption = texture
        captionSize = size
    }

    /// `globeRadius` is that of the globe before, in points.
    func uniforms(for word: GlobeScene.Word, globeRadius: Float) -> Uniforms {
        func box(_ middle: CGPoint, _ size: CGSize) -> SIMD4<Float> {
            SIMD4(Float(middle.x), Float(middle.y), Float(size.width / 2), Float(size.height / 2))
        }
        let plate = layout.plate
        return Uniforms(
            course: SIMD4(word.gathered, word.left, 0, 0),
            plate: box(CGPoint(x: plate.midX, y: plate.midY), plate.size),
            caption: box(layout.captionAt, captionSize),
            globe: SIMD4(
                Float(layout.globeAt.x), Float(layout.globeAt.y), Float(HintLayout.globeRadius) / max(globeRadius, 1), 0
            )
        )
    }

    /// For every dot of the globe its place in the word; w: 0 superfluous, 1 of the word, 2 stays on the globe.
    static func places(_ layout: HintLayout, _ points: [GlobeRenderer.Point]) -> [SIMD4<Float>] {
        var places = [SIMD4<Float>](repeating: .zero, count: points.count)
        // Land first, whose dots are the ones that are seen. The points are shuffled already.
        let order = points.indices.filter { points[$0].base.w == 1 } + points.indices.filter { points[$0].base.w == 0 }
        for (index, dot) in zip(order, layout.dots) { places[index] = SIMD4(dot, 1) }
        // As many as a small globe can show one by one.
        for index in order.dropFirst(layout.dots.count).prefix(3_000) { places[index].w = 2 }
        return places
    }

    private static func caption(_ text: String, _ device: MTLDevice, _ scale: CGFloat) -> (MTLTexture, CGSize)? {
        let size = HintLayout.size(of: text, HintLayout.captionFont)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: text, attributes: [
            .font: HintLayout.captionFont, .foregroundColor: NSColor.white,
        ]).draw(at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false
        )
        guard let data = context.data, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width)
        return (texture, size)
    }
}

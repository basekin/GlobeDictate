import AVFoundation
import CoreGraphics
import Foundation
import GlobeDictateCore
import Metal
import simd
import Testing
@testable import GlobeDictate

func worldMask() throws -> LandMask {
    let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try LandMask(pngData: Data(contentsOf: root.appending(path: "Resources/land_mask.png")))
}

/// One frame, drawn as in the app but into memory: premultiplied BGRA rows from the top.
struct RenderedGlobe {
    let size: Int
    let height: Int
    let pixels: [SIMD4<UInt8>]

    init(_ renderer: GlobeRenderer, _ scene: GlobeScene, points: Int = Int(OverlayPanel.size.width), tall: Int? = nil, scale: Int = 2) throws {
        let size = points * scale, height = (tall ?? points) * scale
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: GlobeRenderer.pixelFormat, width: size, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let commands = try #require(renderer.encode(scene, into: pass, scale: Float(scale)))
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: size * height)
        texture.getBytes(
            &pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, height), mipmapLevel: 0
        )
        self.size = size
        self.height = height
        self.pixels = pixels
    }

    /// Pixels that are clearly red rather than black, gray or white.
    var redPixels: Int { pixels.count { Int($0.z) > Int($0.x) + 60 && Int($0.z) > Int($0.y) + 60 } }

    var touchesEdge: Bool {
        let last = size - 1
        return (0..<size).contains { i in
            let edge = [pixels[i], pixels[(height - 1) * size + i]]
            return edge.contains { $0.w > 0 }
        } || (0..<height).contains { pixels[$0 * size].w > 0 || pixels[$0 * size + last].w > 0 }
    }

    func image() throws -> CGImage {
        let data = pixels.withUnsafeBytes { Data($0) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return try #require(CGImage(
            width: size, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
            provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}

/// The globe while these bands (by default all) sound at the given strength.
func speaking(_ strength: Float, bands: [Int] = Array(0..<VoiceBands.count)) -> GlobeScene {
    var features = AudioFeatures()
    for band in bands { features.bands[band] = strength }
    var scene = GlobeScene()
    for _ in 0..<48 { scene.motion.advance(by: 1 / 60, target: .from(features)) }
    return scene
}

/// A test recording of the sidecar: 16 kHz, mono, 16 bits.
func recordedSpeech(_ name: String) throws -> [Float] {
    let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let file = try AVAudioFile(forReading: root.appending(path: "sidecar/tests/fixtures/\(name).wav"))
    let format = file.processingFormat
    try #require(format.sampleRate == 16_000 && format.channelCount == 1)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
}

@Suite struct GlobeRendererTests {
    private let renderer: GlobeRenderer

    init() throws {
        renderer = try GlobeRenderer(mask: worldMask())
    }

    /// The shader repeats the startup maths of Core; both must put every point in the same place.
    @Test func shaderAndCoreAgreeOnStartupPositions() throws {
        let kernel = GlobeShaders.source + """

        kernel void positions(constant Point *points [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              device float4 *out [[buffer(2)]], uint id [[thread_position_in_grid]]) {
            out[id] = float4(startupPosition(points[id], u), 1);
        }
        """
        let globe = try GlobePoints.generate(
            count: GlobeRenderer.pointCount, mask: worldMask(),
            oceanFraction: GlobeRenderer.oceanFraction, seed: 7)
        let points = try GlobeRenderer.makePoints(mask: worldMask())
        var timeline = StartupTimeline(start: 0)
        timeline.signalReady(at: 0)

        for time in [0.05, 0.4, 0.9, 1.4, 1.7, 1.9, 2.2, 2.6, 3.0, 3.3, 4, 4.8] {
            var scene = GlobeScene()
            let frame = timeline.frame(at: time)
            scene.startup = frame
            let results: [SIMD4<Float>] = try compute("positions", in: kernel, points: points, scene: scene)
            var largest: Float = 0
            for (index, point) in globe.enumerated() {
                let expected = StartupChoreography.position(base: point.position, index: index, frame: frame)
                let actual = results[index]
                largest = max(largest, simd_distance(expected, SIMD3(actual.x, actual.y, actual.z)))
            }
            #expect(largest < 0.001, "at \(time) s")
        }
    }

    /// The same for the voice, at the place of every dot.
    @Test func shaderAndCoreAgreeOnTheVoice() throws {
        let kernel = GlobeShaders.source + """

        kernel void reactions(constant Point *points [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              device float *out [[buffer(2)]], uint id [[thread_position_in_grid]]) {
            out[id] = reaction(points[id].base.xyz, u);
        }
        """
        let points = try GlobeRenderer.makePoints(mask: worldMask())
        for scene in [speaking(1), speaking(0.4), speaking(0.9, bands: [0, 5]), speaking(0)] {
            let results: [Float] = try compute("reactions", in: kernel, points: points, scene: scene)
            let strengths = scene.motion.voice.strengths
            let largest = zip(points, results).map { point, result in
                let base = SIMD3(point.base.x, point.base.y, point.base.z)
                return abs(VoiceRegions.reaction(at: base, to: strengths) - result)
            }.max()
            #expect(try #require(largest) < 0.0001)
        }
    }

    /// Runs a kernel once per point and returns what it wrote.
    private func compute<Result>(
        _ function: String, in source: String, points: [GlobeRenderer.Point], scene: GlobeScene
    ) throws -> [Result] {
        let device = renderer.device
        let library = try device.makeLibrary(source: source, options: nil)
        let pipeline = try device.makeComputePipelineState(
            function: #require(library.makeFunction(name: function)))
        let input = try #require(device.makeBuffer(
            bytes: points, length: MemoryLayout<GlobeRenderer.Point>.stride * points.count))
        let output = try #require(device.makeBuffer(length: MemoryLayout<Result>.stride * points.count))
        var uniforms = GlobeRenderer.uniforms(for: scene, size: [480, 480], scale: 2)
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<GlobeRenderer.Uniforms>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(
            MTLSize(width: points.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let results = output.contents().bindMemory(to: Result.self, capacity: points.count)
        return Array(UnsafeBufferPointer(start: results, count: points.count))
    }

    @Test func louderIsRedder() throws {
        let red = try [0, 0.3, 0.55, 0.95].map { try RenderedGlobe(renderer, speaking($0)).redPixels }
        #expect(red[0] == 0)
        #expect(red[1] > 500)
        #expect(2 * red[2] > 3 * red[1])
        #expect(red[3] > red[2])
    }

    @Test func everyBandLightsItsOwnRegion() throws {
        for band in 0..<VoiceBands.count {
            let globe = try RenderedGlobe(renderer, speaking(0.8, bands: [band]))
            let red = globe.pixels.indices.filter { Int(globe.pixels[$0].z) > Int(globe.pixels[$0].x) + 60 }
            try #require(red.count > 300, "band \(band)")
            let half = Float(globe.size) / 2
            let x = red.reduce(0) { $0 + Float($1 % globe.size) } / Float(red.count) / half - 1
            let y = 1 - red.reduce(0) { $0 + Float($1 / globe.size) } / Float(red.count) / half
            let distances = VoiceRegions.directions.map {
                hypot(x - $0.x * GlobeRenderer.restingRadius, y - $0.y * GlobeRenderer.restingRadius)
            }
            #expect(distances[band] == distances.min() && distances[band] < 0.25, "band \(band)")
        }
    }

    @Test func voiceShowsOverOceansToo() throws {
        // Two turns at normal speech, including the empty Pacific.
        var scene = GlobeScene()
        var features = AudioFeatures(rate: 0.5)
        features.bands[1] = 0.6
        features.bands[3] = 0.6
        for step in 0..<1600 {
            scene.motion.advance(by: 1 / 60, target: .from(features))
            if step % 100 == 99 {
                #expect(try RenderedGlobe(renderer, scene).redPixels > 700, "after \(step) frames")
            }
        }
    }

    @Test func nothingIsCutOff() throws {
        #expect(try !RenderedGlobe(renderer, speaking(1)).touchesEdge)
        // The collision throws the dust in a direction that depends on when the model is ready.
        for ready in stride(from: 1.0, to: 2.3, by: 0.16) {
            var timeline = StartupTimeline(start: 0)
            timeline.signalReady(at: ready)
            for time in stride(from: 0, to: try #require(timeline.end), by: 0.05) where time < 0.9 || time > ready {
                var scene = GlobeScene()
                scene.startup = timeline.frame(at: time)
                scene.radius = GlobeRenderer.dustRadius
                let points = Int(OverlayPanel.startupSize.width)
                #expect(try !RenderedGlobe(renderer, scene, points: points).touchesEdge, "\(time) s, ready \(ready)")
            }
        }
    }

    /// The same after a hotkey press, with a voice that is loud from the first moment.
    @Test func pressAnimationIsNotCutOff() throws {
        for live in stride(from: 0.1, to: 0.5, by: 0.04) {
            var press = PressTimeline(start: 0)
            press.form(at: live)
            var scene = speaking(1)
            for step in 0...30 {
                let time = live - 0.02 + Double(step) / 60
                scene.show(press.frame(at: time))
                #expect(try !RenderedGlobe(renderer, scene).touchesEdge, "frame \(step), live \(live)")
            }
        }
    }

    private let flight = StartupFlight(
        from: CGPoint(x: 640, y: 385), radius: CGFloat(GlobeRenderer.dustRadius) * OverlayPanel.startupSize.width / 2, to: CGPoint(x: 900, y: 785), radius: MenuIconRenderer.globeRadius,
        landingSpin: MenuIconAnimator.spin)

    private func flying(at time: Double, scale: Int = 1) throws -> RenderedGlobe {
        let frame = flight.bounds.integral
        let scene = GlobeScene.flying(
            flight, after: time, motion: GlobeMotion(), tint: .one, middle: CGPoint(x: frame.midX, y: frame.midY),
            width: frame.width)
        return try RenderedGlobe(renderer, scene, points: Int(frame.width), tall: Int(frame.height), scale: scale)
    }

    @Test(arguments: [1, 2]) func flightStaysInItsPanelAndEndsEmpty(scale: Int) throws {
        for step in 0...54 {
            #expect(try !flying(at: Double(step) / 60, scale: scale).touchesEdge, "frame \(step)")
        }
        #expect(try flying(at: StartupFlight.duration + 0.05, scale: scale).pixels.contains { $0.w > 0 })
        let end = StartupFlight.duration + StartupFlight.tailDuration
        #expect(try flying(at: end, scale: scale).pixels.allSatisfy { $0 == .zero })
    }

    /// The flying globe replaces the one in the overlay, so both must look the same.
    @Test func flightTakesOverTheSamePicture() throws {
        var timeline = StartupTimeline(start: 0)
        timeline.signalReady(at: 0)
        var scene = GlobeScene()
        scene.startup = timeline.frame(at: try #require(timeline.departure))
        scene.radius = GlobeRenderer.dustRadius
        let side = Int(OverlayPanel.startupSize.width)
        let resting = try RenderedGlobe(renderer, scene, points: side, scale: 1)
        let flying = try flying(at: 0)
        // The panels have their pixels in different places: 640, 385 is the middle of both.
        let left = 640 - Int(flight.bounds.integral.minX) - side / 2
        let top = Int(flight.bounds.integral.maxY) - 385 - side / 2
        var difference = 0, count = 0
        for y in 52..<188 {
            for x in 52..<188 {
                let a = resting.pixels[y * side + x], b = flying.pixels[(y + top) * flying.size + x + left]
                difference += abs(Int(a.x) - Int(b.x)) + abs(Int(a.w) - Int(b.w))
                count += 2
            }
        }
        #expect(Double(difference) / Double(count) < 3)
    }

    /// It lands in the icon's place, size and colour.
    @Test func flightEndsAsTheIcon() throws {
        let globe = try flying(at: StartupFlight.duration - 0.001, scale: 2)
        let frame = flight.bounds.integral
        var box = CGRect.null
        for y in 0..<globe.height {
            for x in 0..<globe.size where globe.pixels[y * globe.size + x].w > 200 {
                let pixel = globe.pixels[y * globe.size + x]
                let at = CGPoint(x: frame.minX + CGFloat(x) / 2, y: frame.maxY - CGFloat(y) / 2)
                // The tail comes from below.
                guard abs(at.x - 900) < 9, at.y > 785 else { continue }
                #expect(min(pixel.x, pixel.y, pixel.z) > 190)
                box = box.union(CGRect(origin: at, size: .zero))
            }
        }
        #expect(abs(box.maxY - 785 - MenuIconRenderer.globeRadius) < 1)
        #expect(abs(box.midX - 900) < 1 && abs(box.width / 2 - MenuIconRenderer.globeRadius) < 1)
    }

    /// Red is for the voice, and the pale ball behind the dots belongs to the globe, not the dust.
    @Test func dustIsGrayAndHasNoBallBehindIt() throws {
        var timeline = StartupTimeline(start: 0)
        timeline.signalReady(at: 1)
        for time in stride(from: 0.2, to: try #require(timeline.end), by: 0.2) {
            var scene = GlobeScene()
            let frame = timeline.frame(at: time)
            scene.startup = frame
            scene.radius = GlobeRenderer.dustRadius
            let globe = try RenderedGlobe(renderer, scene, points: Int(OverlayPanel.startupSize.width))
            #expect(globe.redPixels == 0)
            if time > 0.8, time < 1.6 {
                // Between the circling balls there is nothing at all.
                #expect(globe.pixels[globe.size * globe.size / 2 + globe.size / 2] == .zero, "\(time) s")
            }
        }
    }

    /// Without a sign nothing changes; with one the dots take on its colour and turn once.
    @Test func signColoursTheGlobe() throws {
        let plain = try RenderedGlobe(renderer, GlobeScene())
        for sign in [GlobeSign.opened, .closed] {
            var scene = GlobeScene()
            sign.apply(to: &scene, at: 0)
            #expect(try RenderedGlobe(renderer, scene).pixels == plain.pixels)
        }
        func golden(_ globe: RenderedGlobe) -> Int { globe.pixels.count { Int($0.z) > Int($0.x) + 60 && Int($0.y) > Int($0.x) + 30 } }
        var gold = GlobeScene(), silver = GlobeScene()
        GlobeSign.opened.apply(to: &gold, at: GlobeSign.duration / 2)
        GlobeSign.closed.apply(to: &silver, at: GlobeSign.duration / 2)
        #expect(abs(gold.turn - .pi) < 0.01)
        #expect(golden(plain) == 0)
        #expect(try golden(RenderedGlobe(renderer, gold)) > 1_000)
        #expect(try golden(RenderedGlobe(renderer, silver)) == 0)
        #expect(try !RenderedGlobe(renderer, gold).touchesEdge)
        GlobeSign.opened.apply(to: &gold, at: 9)
        GlobeSign.closed.apply(to: &silver, at: 9)
        #expect(abs(gold.turn - 2 * .pi) < 0.001 && gold.visibility == 1)
        #expect(try RenderedGlobe(renderer, silver).pixels.allSatisfy { $0 == .zero })
        if let folder = ProcessInfo.processInfo.environment["SIGN_PREVIEWS"] { try saveSigns(to: folder) }
    }

    private func saveSigns(to folder: String) throws {
        for sign in [GlobeSign.opened, .closed] {
            for step in 0...5 {
                var scene = GlobeScene()
                sign.apply(to: &scene, at: GlobeSign.duration * Double(step) / 5)
                let url = URL(filePath: folder).appending(path: "\(sign)-\(step).png") as CFURL
                let file = try #require(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
                CGImageDestinationAddImage(file, try RenderedGlobe(renderer, scene).image(), nil)
                CGImageDestinationFinalize(file)
            }
        }
    }

    @Test func pixelsArePremultipliedAndHiddenIsEmpty() throws {
        var scene = speaking(0.8)
        #expect(try RenderedGlobe(renderer, scene).pixels.allSatisfy { max($0.x, $0.y, $0.z) <= $0.w })
        scene.visibility = 0
        #expect(try RenderedGlobe(renderer, scene).pixels.allSatisfy { $0 == .zero })
    }
}

/// The whole way from recorded speech to what the globe shows.
@Suite struct RealSpeechTests {
    /// Strengths at 60 frames per second for a recording scaled to the given RMS.
    private func strengths(_ name: String, dBFS: Float) throws -> [VoiceBands.Values] {
        let speech = try recordedSpeech(name)
        let gain = pow(10, dBFS / 20) / (speech.reduce(0) { $0 + $1 * $1 } / Float(speech.count)).squareRoot()
        var rechunker = SampleRechunker(), extractor = AudioFeatureExtractor(), motion = GlobeMotion()
        return rechunker.append(speech.map { $0 * gain }).flatMap { block in
            let voice = VoiceVisuals.from(extractor.process(block))
            return (0..<2).map { _ in
                motion.advance(by: 0.0165, target: voice)
                return motion.voice.strengths
            }
        }
    }

    @Test(arguments: ["tr", "en"], [-40, -30, -18] as [Float])
    func everyLevelOfSpeechShowsSyllables(name: String, dBFS: Float) throws {
        let frames = try strengths(name, dBFS: dBFS)
        // Several regions light up over a sentence; a whisper into a far microphone moves fewer.
        let isVeryQuiet = dBFS < -35
        let lit = (0..<VoiceBands.count).count { band in frames.contains { $0[band] > (isVeryQuiet ? 0.35 : 0.5) } }
        #expect(lit >= (isVeryQuiet ? 4 : 5), "\(lit) bands")
        // They jump up and fall back by at least half, like the bars of an equaliser,
        let swings = (0..<VoiceBands.count).map { band in
            var peak: Float = 0
            return frames.count { frame in
                peak = max(peak, frame[band])
                guard peak > 0.3, frame[band] < peak / 2 else { return false }
                peak = 0
                return true
            }
        }
        #expect(swings.reduce(0, +) >= 10 && swings.count { $0 > 0 } >= 5, "\(swings) swings")
        // and never all burn at once.
        let strong = frames.map { frame in (0..<VoiceBands.count).count { frame[$0] > 0.6 } }
        #expect(try #require(strong.max()) <= 5)
        #expect(Double(strong.reduce(0, +)) / Double(strong.count) < 3)
    }
}

/// `OverlayPlacement.bottomGap` is chosen with these margins: the resting globe is close to the
/// Dock, and a loud voice does not push it into the Dock.
@Test func globeKeepsAMarginAtTheBottomOfItsPanel() throws {
    let renderer = try GlobeRenderer(mask: worldMask())
    func margin(_ strength: Float) throws -> Double {
        let globe = try RenderedGlobe(renderer, speaking(strength))
        let lowest = (0..<globe.height).last { y in
            (0..<globe.size).contains { globe.pixels[y * globe.size + $0].w > 25 }
        }
        return Double(globe.height - 1 - (lowest ?? 0)) / 2
    }
    #expect(try margin(0) < 16 && margin(1) >= 1)
    #expect(OverlayPlacement.bottomGap + (try margin(1)) >= 3)
}

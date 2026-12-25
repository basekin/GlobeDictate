import Accelerate
import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

let previewFolder = ProcessInfo.processInfo.environment["GLOBE_PREVIEW_DIR"]

/// Writes sample frames for people to look at, and `contact-sheet.png` with all of them:
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writePreviews`
@Test(.enabled(if: previewFolder != nil))
func writePreviews() throws {
    let folder = URL(filePath: try #require(previewFolder))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let renderer = try GlobeRenderer(mask: worldMask())
    let menuIcon = MenuIconRenderer(mask: try worldMask())
    var rows: [[CGImage]] = []

    func globe(_ name: String, _ scene: GlobeScene, points: Int = Int(OverlayPanel.size.width), scale: Int = 2) throws -> [CGImage] {
        let globe = try RenderedGlobe(renderer, scene, points: points, scale: scale).image()
        return try [("white", 1.0), ("black", 0.0)].map { background, gray in
            let image = try draw(globe.width, globe.height) {
                $0.setFillColor(gray: gray, alpha: 1)
                $0.fill(CGRect(x: 0, y: 0, width: globe.width, height: globe.height))
                $0.draw(globe, in: CGRect(x: 0, y: 0, width: globe.width, height: globe.height))
            }
            try save(image, to: folder.appending(path: "\(name)-\(background).png"))
            return try labelled(image, name)
        }
    }

    /// At 1x and 2x real size, and enlarged, on each menu bar.
    func icon(_ name: String, _ look: MenuIconLook) throws -> CGImage {
        let image = try draw(MenuBarStyle.all.count * 270, 230) { context in
            context.interpolationQuality = .none
            for (column, bar) in MenuBarStyle.all.enumerated() {
                let x = column * 270
                bar.fill(CGRect(x: x, y: 0, width: 270, height: 230), in: context)
                for (scale, side, left) in [(1, 18, 6), (2, 36, 6), (2, 216, 48)] {
                    let place = CGRect(x: x + left, y: side == 18 ? 60 : 7, width: side, height: side)
                    try bar.draw(#require(menuIcon.bitmap(look, scale: scale)?.cgImage), in: place, of: context)
                }
            }
        }
        try save(image, to: folder.appending(path: "\(name).png"))
        return try labelled(image, name)
    }

    var thinking = speaking(0.6)
    for _ in 0..<40 { thinking.motion.advance(by: 1 / 60, target: nil, isThinking: true) }
    rows.append(try globe("listening-silent", speaking(0)) + globe("thinking", thinking))
    let bands = 0..<VoiceBands.count
    for half in [bands.prefix(4), bands.suffix(3)] {
        rows.append(try half.flatMap { try globe("listening-band-\($0)", speaking(0.8, bands: [$0])) })
    }
    rows.append(try [0.3, 0.6, 1].flatMap { try globe("listening-all-\($0)", speaking($0)) })
    rows.append(try globe("listening-all-0.6-1x", speaking(0.6), scale: 1))

    let speech = speaking(0.6, bands: [1, 3]).motion.voice.strengths
    let loud = speaking(1).motion.voice.strengths
    for (name, look) in [
        ("icon-static", MenuIconLook()), ("icon-pacific", MenuIconLook(rotation: 2.9)),
        ("icon-normal", MenuIconLook(strengths: speech)), ("icon-loud", MenuIconLook(strengths: loud)),
        ("icon-error", MenuIconLook(opacity: 0.4)),
    ] { rows.append([try icon(name, look)]) }
    try save(sheet(rows), to: folder.appending(path: "contact-sheet.png"))
}

/// Writes what the overlay shows for the test recordings, from the hotkey press on, as raw RGBA
/// frames at 60 per second, black and white side by side (512 x 256 px, the real pixels at 2x), and
/// the matching sound as WAV: `listening-tr`, `listening-en`, and with the noise of a quiet room
/// `listening-quiet` and `listening-very-quiet` (tr at -35 and -40 dBFS).
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writeListeningFrames`
@Test(.enabled(if: previewFolder != nil))
func writeListeningFrames() throws {
    let folder = URL(filePath: try #require(previewFolder))
    let renderer = try GlobeRenderer(mask: worldMask())
    /// Seconds from the press until the microphone delivers audio.
    let microphoneDelay = 0.5
    let blockSize = SampleRechunker().blockSize

    for (name, recording, level) in [("tr", "tr", nil), ("en", "en", nil), ("quiet", "tr", -35), ("very-quiet", "tr", -40)] as [(String, String, Float?)] {
        var speech = try recordedSpeech(recording)
        if let level {
            let gain = pow(10, level / 20) / vDSP.rootMeanSquare(speech)
            speech = speech.map { $0 * gain }
        }
        var heard = silence(0.7) + speech + silence(0.9)
        if level != nil { heard = heard.map { $0 + .random(in: -0.0015...0.0015) } }
        try WAVWriter.write(
            samples: silence(microphoneDelay) + heard, sampleRate: 16_000, to: folder.appending(path: "listening-\(name).wav"))
        let blocks = SampleRechunker().appending(heard)

        let video = folder.appending(path: "listening-\(name).rgba")
        try Data().write(to: video)
        let file = try FileHandle(forWritingTo: video)
        var extractor = AudioFeatureExtractor()
        var press = PressTimeline(start: 0)
        var scene = GlobeScene()
        var fade = Fade(duration: GlobeView.fadeDuration)
        fade.run(to: true, at: 0)
        var voice: VoiceVisuals?
        var delivered = 0
        let end = microphoneDelay + Double(heard.count) / 16_000
        for step in 0..<Int((end + GlobeView.fadeDuration) * 60) {
            let time = Double(step) / 60
            // Each block arrives when its last sample has been spoken.
            while delivered < blocks.count,
                  microphoneDelay + Double((delivered + 1) * blockSize) / 16_000 <= time {
                voice = .from(extractor.process(blocks[delivered]))
                press.form(at: time)
                delivered += 1
            }
            if time > end { fade.run(to: false, at: time) }
            scene.motion.advance(by: 1 / 60, target: voice)
            scene.visibility = fade.value(at: time)
            scene.show(press.frame(at: time))
            let globe = try RenderedGlobe(renderer, scene).image()
            try file.write(contentsOf: drawn(512, 256) { context in
                for (column, gray) in [0.0, 1.0].enumerated() {
                    let place = CGRect(x: 256 * column, y: 0, width: 256, height: 256)
                    context.setFillColor(gray: gray, alpha: 1)
                    context.fill(place)
                    context.draw(globe, in: place)
                }
            }.rgba())
        }
    }
}

func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * 16_000))
}

extension SampleRechunker {
    func appending(_ samples: [Float]) -> [[Float]] {
        var copy = self
        return copy.append(samples)
    }
}

func labelled(_ image: CGImage, _ text: String) throws -> CGImage {
    try draw(image.width, image.height + 20) { context in
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white,
        ])
        context.textPosition = CGPoint(x: 2, y: CGFloat(image.height + 5))
        CTLineDraw(CTLineCreateWithAttributedString(label), context)
    }
}

func sheet(_ rows: [[CGImage]], gap: Int = 8) throws -> CGImage {
    let width = rows.map { row in row.reduce(gap) { $0 + $1.width + gap } }.max() ?? 0
    let heights = rows.map { $0.map(\.height).max() ?? 0 }
    let height = heights.reduce(gap) { $0 + $1 + gap }
    return try draw(width, height) { context in
        context.setFillColor(gray: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var top = height - gap
        for (row, rowHeight) in zip(rows, heights) {
            var x = gap
            for image in row {
                let place = CGRect(x: x, y: top - image.height, width: image.width, height: image.height)
                context.draw(image, in: place)
                x += image.width + gap
            }
            top -= rowHeight + gap
        }
    }
}

func draw(_ width: Int, _ height: Int, _ body: (CGContext) throws -> Void) throws -> CGImage {
    try #require(drawn(width, height, body).makeImage())
}

func drawn(_ width: Int, _ height: Int, _ body: (CGContext) throws -> Void) throws -> CGContext {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 4 * width,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    try body(context)
    return context
}

extension CGContext {
    /// The pixels, row by row from the top.
    func rgba() throws -> Data { Data(bytes: try #require(data), count: bytesPerRow * height) }
}

func save(_ image: CGImage, to url: URL) throws {
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    try #require(data).write(to: url)
}

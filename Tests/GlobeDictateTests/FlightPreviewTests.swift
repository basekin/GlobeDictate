import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// A menu bar icon that runs on the time of a video instead of the clock.
@MainActor
private final class RecordedIcon {
    private(set) var image: CGImage?
    private var time = 0.0
    private var nextTick = 0.0
    private(set) var animator: MenuIconAnimator!

    init(_ renderer: MenuIconRenderer) {
        animator = MenuIconAnimator(renderer: renderer) { [unowned self] in time }
        animator.onImage = { [unowned self] in
            image = $0.representations.first { $0.pixelsWide == 36 }.flatMap { ($0 as? NSBitmapImageRep)?.cgImage }
        }
    }

    func advance(to time: Double) {
        self.time = time
        guard animator.framesPerSecond > 0, time >= nextTick else { return }
        animator.tick()
        nextTick = max(nextTick + 1 / animator.framesPerSecond, time)
    }
}

/// Raw RGBA frames for a video encoder; the file may be a named pipe that it already reads.
private func video(_ name: String) throws -> FileHandle {
    let url = URL(filePath: try #require(previewFolder)).appending(path: name)
    if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
    return try FileHandle(forWritingTo: url)
}

/// Writes the whole startup on a mock desktop of 1280 x 800 pt at 2x, 60 frames per second, with the
/// model ready after 1 s: `flight.rgba` (2560 x 1600 px, salmon menu bar), and `flight-sheet.png`,
/// the whole screen during the flight in steps of 1/30 s, on the salmon and on the green menu bar, and
/// `startup-sheet.png`, the globe in its place before the flight in steps of 0.25 s.
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writeFlight`
@MainActor
@Test(.enabled(if: previewFolder != nil))
func writeFlight() throws {
    let folder = URL(filePath: try #require(previewFolder))
    var startup: [CGImage] = []
    let salmon = try film(.salmon, to: video("flight.rgba"), startup: &startup)
    let green = try film(.green, to: nil, startup: &startup)
    try save(sheet(stride(from: 0, to: startup.count, by: 6).map { Array(startup[$0..<min($0 + 6, startup.count)]) }), to: folder.appending(path: "startup-sheet.png"))
    let cell = CGSize(width: 640, height: 400), columns = 5
    let half = (salmon.count + columns - 1) / columns
    let sheet = try draw(columns * Int(cell.width), 2 * half * Int(cell.height)) { context in
        for (index, frame) in (salmon + Array(repeating: nil, count: half * columns - salmon.count) + green).enumerated() {
            guard let frame else { continue }
            let row = CGFloat(2 * half - 1 - index / columns)
            context.draw(frame, in: CGRect(
                x: CGFloat(index % columns) * cell.width, y: row * cell.height,
                width: cell.width - 2, height: cell.height - 2))
        }
    }
    try save(sheet, to: folder.appending(path: "flight-sheet.png"))
}

/// Returns the frames of the flight for the sheet.
@MainActor
private func film(_ bar: MenuBarStyle, to file: FileHandle?, startup: inout [CGImage]) throws -> [CGImage?] {
    let renderer = try GlobeRenderer(mask: worldMask())
    let icon = RecordedIcon(MenuIconRenderer(mask: try worldMask()))
    let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
    var gap: CGFloat = 0
    let desktop = try draw(2560, 1600) { context in
        context.scaleBy(x: 2, y: 2)
        gap = try drawDesktop(bar, screen: screen, in: context)
    }
    let place = OverlayPlacement.bottomCentre(size: OverlayPanel.startupSize, in: mockVisibleFrame)
    let site = CGPoint(x: gap, y: 785)
    let flight = StartupFlight(
        from: CGPoint(x: place.midX, y: place.midY), radius: CGFloat(GlobeRenderer.dustRadius) * place.width / 2,
        to: site, radius: MenuIconRenderer.globeRadius, landingSpin: MenuIconAnimator.spin)
    let path = flight.bounds.intersection(screen).integral

    var timeline = StartupTimeline(start: 0)
    timeline.signalReady(at: 1)
    let departure = try #require(timeline.departure)
    let landing = departure + StartupFlight.duration
    var fadeIn = Fade(duration: GlobeView.fadeDuration)
    fadeIn.run(to: true, at: 0)
    icon.animator.update(state: .loading, isRecording: false)
    icon.animator.follow(.playing)
    var phase = StartupPhase.playing
    var sheet: [CGImage?] = []

    for step in file == nil ? Int(departure * 60) - 2 ..< Int((landing + 0.4) * 60) : 0..<Int((landing + 5) * 60) {
        let time = Double(step) / 60
        icon.advance(to: time)
        if time >= 1 { icon.animator.update(state: .ready, isRecording: false) }
        if phase == .playing, time >= departure { phase = .flying; icon.animator.follow(phase) }
        if phase == .flying, time >= landing { phase = .arrived; icon.animator.follow(phase) }

        let isSheetFrame = time > departure - 0.05 && time < landing + 0.4 && step % 4 == 0
        guard file != nil || isSheetFrame else { continue }
        let frame = try drawn(2560, 1600) { context in
            context.draw(desktop, in: CGRect(x: 0, y: 0, width: 2560, height: 1600))
            context.scaleBy(x: 2, y: 2)
            if let image = icon.image {
                bar.draw(image, in: CGRect(x: site.x - 9, y: site.y - 9, width: 18, height: 18), of: context)
            }
            if time < departure {
                var scene = GlobeScene()
                scene.startup = timeline.frame(at: time)
                scene.radius = GlobeRenderer.dustRadius
                scene.visibility = fadeIn.value(at: time)
                context.draw(try RenderedGlobe(renderer, scene, points: Int(place.width)).image(), in: place)
            } else if time < landing + StartupFlight.tailDuration {
                let scene = GlobeScene.flying(
                    flight, after: time - departure, motion: GlobeMotion(), tint: SIMD3(repeating: Float(bar.glyph)),
                    middle: CGPoint(x: path.midX, y: path.midY), width: path.width)
                let globe = try RenderedGlobe(renderer, scene, points: Int(path.width), tall: Int(path.height))
                context.draw(try globe.image(), in: path)
            }
        }
        try file?.write(contentsOf: frame.rgba())
        if isSheetFrame { sheet.append(frame.makeImage()) }
        if file != nil, time < departure, step % 15 == 0 {
            let panel = CGRect(x: place.minX * 2, y: (800 - place.maxY) * 2, width: place.width * 2, height: place.height * 2)
            startup.append(try #require(frame.makeImage()?.cropping(to: panel)))
        }
    }
    return sheet
}

/// Without the menu bar above and the Dock below.
private let mockVisibleFrame = CGRect(x: 0, y: 70, width: 1280, height: 700)

/// A wallpaper with a light and a dark window. Returns the place of the icon in the menu bar.
private func drawDesktop(_ bar: MenuBarStyle, screen: CGRect, in context: CGContext) throws -> CGFloat {
    let colours = [
        CGColor(srgbRed: 0.36, green: 0.42, blue: 0.52, alpha: 1), CGColor(srgbRed: 0.72, green: 0.62, blue: 0.60, alpha: 1),
    ]
    let gradient = try #require(CGGradient(colorsSpace: context.colorSpace, colors: colours as CFArray, locations: nil))
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1280, y: 800), options: [])
    let windows = [(CGRect(x: 90, y: 90, width: 590, height: 560), 0.98), (CGRect(x: 720, y: 60, width: 480, height: 600), 0.1)]
    for (window, gray) in windows {
        context.setFillColor(gray: gray, alpha: 1)
        context.addPath(CGPath(roundedRect: window, cornerWidth: 12, cornerHeight: 12, transform: nil))
        context.fillPath()
        context.setFillColor(gray: gray > 0.5 ? 0.8 : 0.28, alpha: 1)
        for line in 0..<16 {
            context.fill(CGRect(
                x: window.minX + 24, y: window.maxY - 60 - CGFloat(line) * 28,
                width: (window.width - 48) * (0.55 + 0.4 * abs(sin(Double(line) * 2.3))), height: 5))
        }
    }
    context.setFillColor(gray: 0.85, alpha: 0.55)
    context.addPath(CGPath(roundedRect: CGRect(x: 420, y: 8, width: 440, height: 58), cornerWidth: 16, cornerHeight: 16, transform: nil))
    context.fillPath()
    let strip = CGRect(x: 0, y: screen.maxY - 30, width: screen.width, height: 30)
    bar.fill(strip, in: context)
    return bar.drawNeighbours(right: screen.maxX, middle: strip.midY, in: context)
}

/// Writes the icon while idle, listening to the test recording `tr` and idle again, 60 frames per second:
/// `icon-spin.rgba`, 1280 x 640 px, enlarged beside its real size (2x) among neighbours, on the salmon
/// bar above and the green one below; and `icon-spin.wav`, the matching sound.
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writeIconSpin`
@MainActor
@Test(.enabled(if: previewFolder != nil))
func writeIconSpin() throws {
    let idle = 5.0, after = 3.0
    let icon = RecordedIcon(MenuIconRenderer(mask: try worldMask()))
    let heard = silence(0.3) + (try recordedSpeech("tr")) + silence(0.4)
    let blocks = SampleRechunker().appending(heard)
    let end = idle + Double(heard.count) / 16_000
    try WAVWriter.write(
        samples: silence(idle) + heard + silence(after), sampleRate: 16_000,
        to: URL(filePath: try #require(previewFolder)).appending(path: "icon-spin.wav"))

    let rows = [MenuBarStyle.green, MenuBarStyle.salmon].enumerated()
    var gap: CGFloat = 0
    let background = try draw(1280, 640) { context in
        for (row, bar) in rows {
            let strip = CGRect(x: 0, y: row * 320, width: 1280, height: 320)
            bar.fill(strip, in: context)
            // The part on the left stays free for the enlarged icon.
            context.saveGState()
            context.clip(to: CGRect(x: 330, y: row * 320, width: 950, height: 320))
            context.scaleBy(x: 2, y: 2)
            gap = bar.drawNeighbours(right: 630, middle: strip.midY / 2, in: context)
            context.restoreGState()
        }
    }
    let file = try video("icon-spin.rgba")
    var extractor = AudioFeatureExtractor()
    var delivered = 0
    icon.animator.update(state: .ready, isRecording: false)
    var isRecording = false
    for step in 0..<Int((end + after) * 60) {
        let time = Double(step) / 60
        icon.advance(to: time)
        if isRecording != (time >= idle && time < end) {
            isRecording.toggle()
            icon.animator.update(state: isRecording ? .listening : .ready, isRecording: isRecording)
        }
        while delivered < blocks.count, idle + Double((delivered + 1) * blocks[0].count) / 16_000 <= time {
            icon.animator.update(extractor.process(blocks[delivered]))
            delivered += 1
        }
        try file.write(contentsOf: drawn(1280, 640) { context in
            context.draw(background, in: CGRect(x: 0, y: 0, width: 1280, height: 640))
            context.interpolationQuality = .none
            let image = try #require(icon.image)
            for (row, bar) in rows {
                bar.draw(image, in: CGRect(x: 20, y: row * 320 + 16, width: 288, height: 288), of: context)
                bar.draw(image, in: CGRect(x: Int(2 * gap) - 18, y: row * 320 + 142, width: 36, height: 36), of: context)
            }
        }.rgba())
    }
}

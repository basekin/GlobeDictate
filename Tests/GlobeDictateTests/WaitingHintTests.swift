import AppKit
import GlobeDictateCore
import simd
import Testing
@testable import GlobeDictate

/// All offscreen: no panel is shown.
@Suite struct WaitingHintTests {
    private let renderer: GlobeRenderer

    init() throws {
        renderer = try GlobeRenderer(mask: worldMask())
    }

    private func globe() -> PressTimeline {
        var press = PressTimeline(start: -5)
        press.form(at: -4)
        return press
    }

    private func render(_ scene: GlobeScene, _ layout: HintLayout, scale: Int = 2) throws -> RenderedGlobe {
        try RenderedGlobe(renderer, scene, points: Int(layout.panel.width), tall: Int(layout.panel.height), scale: scale)
    }

    @Test func shortcutsAreTakenApart() {
        #expect(HintLayout.keyNames("fn+V") == ["fn", "V"])
        #expect(HintLayout.keyNames("fn+⌃⌥M") == ["fn", "⌃", "⌥", "M"])
        #expect(HintLayout.keyNames("⌃Space") == ["⌃", "Space"])
        #expect(HintLayout.keyNames("F5") == ["F5"])
        #expect(HintLayout.keyNames("⌃") == ["⌃"])
    }

    @Test(arguments: ["fn+V", "fn+⌃⌥⇧⌘Space", "F13", nil])
    func everythingFitsOnThePlate(shortcut: String?) throws {
        let layout = HintLayout(shortcut: shortcut)
        #expect(CGRect(origin: .zero, size: layout.panel).offsetBy(dx: -layout.panel.width / 2, dy: -layout.panel.height / 2).contains(layout.plate))
        #expect(layout.dots.isEmpty == (shortcut == nil))
        #expect(layout.dots.count < 6_000)
        #expect(layout.dots.allSatisfy { layout.plate.contains(CGPoint(x: Double($0.x), y: Double($0.y))) })
        // Dots of their own, not a solid line.
        for (index, dot) in layout.dots.enumerated().prefix(300) {
            #expect(layout.dots.dropFirst(index + 1).allSatisfy { simd_distance($0, dot) > 1 })
        }
    }

    /// The hint replaces the globe, so its first picture must be the same.
    @Test func beginsAsTheGlobe() throws {
        let layout = HintLayout(shortcut: "fn+V")
        let shape = try #require(renderer.makeWord(layout, scale: 2))
        let course = HintCourse(from: globe(), at: 0, isReduced: false)
        let hint = try render(course.scene(at: 0, shape: shape, motion: GlobeMotion()), layout)
        var scene = GlobeScene()
        scene.show(nil)
        let globe = try RenderedGlobe(renderer, scene)
        let left = (hint.size - globe.size) / 2, top = hint.height - globe.height
        var difference = 0
        for y in 0..<globe.height {
            for x in 0..<globe.size {
                let a = globe.pixels[y * globe.size + x], b = hint.pixels[(y + top) * hint.size + x + left]
                difference += abs(Int(a.x) - Int(b.x)) + abs(Int(a.w) - Int(b.w))
            }
        }
        #expect(Double(difference) / Double(2 * globe.pixels.count) < 1)
    }

    @Test(arguments: [true, false]) func isNeverCutOffAndEndsEmpty(hasGlobe: Bool) throws {
        let layout = HintLayout(shortcut: "fn+V")
        let shape = try #require(renderer.makeWord(layout, scale: 1))
        var course = HintCourse(from: hasGlobe ? globe() : nil, at: 0, isReduced: false)
        let leaving = course.arrival + 0.2
        course.leave(at: leaving, atOnce: false)
        let end = try #require(course.end)
        for time in stride(from: 0, to: end, by: 0.05) {
            let picture = try render(course.scene(at: time, shape: shape, motion: GlobeMotion()), layout, scale: 1)
            #expect(!picture.touchesEdge, "\(time) s")
        }
        let last = try render(course.scene(at: end, shape: shape, motion: GlobeMotion()), layout, scale: 1)
        #expect(last.pixels.allSatisfy { $0 == .zero })
    }

    /// A globe that is just fading out goes on from there and does not flash up.
    @Test func carriesOnFromAFadingGlobe() throws {
        let shape = try #require(renderer.makeWord(HintLayout(shortcut: "fn+V"), scale: 1))
        let course = HintCourse(from: globe(), visibility: 0.3, at: 0, isReduced: false)
        let seen = stride(from: 0, through: 0.5, by: 1.0 / 60).map {
            course.scene(at: $0, shape: shape, motion: GlobeMotion()).visibility
        }
        #expect(seen.first == 0.3 && seen.last == 1)
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.06 })
        let dust = HintCourse(from: nil, at: 0, isReduced: false)
        #expect(dust.scene(at: 0, shape: shape, motion: GlobeMotion()).visibility == 0)
    }

    @Test func pressingTheKeysEndsItSooner() throws {
        var course = HintCourse(from: nil, at: 0, isReduced: false)
        course.leave(at: 10, atOnce: false)
        course.leave(at: 10.1, atOnce: true)
        #expect(try #require(course.end) == 10.1 + HintCourse.leavingAtOnce)
        course.leave(at: 10.2, atOnce: false)
        #expect(try #require(course.end) == 10.1 + HintCourse.leavingAtOnce)
    }

    /// With less motion the finished picture only fades.
    @Test func reducedMotionOnlyFades() throws {
        let layout = HintLayout(shortcut: "fn+V")
        let shape = try #require(renderer.makeWord(layout, scale: 1))
        var course = HintCourse(from: globe(), at: 0, isReduced: true)
        course.leave(at: 3, atOnce: false)
        for (time, visibility) in [(0, 0), (HintCourse.fading / 2, 0.5), (1, 1), (3 + HintCourse.fading / 2, 0.5), (4, 0)] {
            let scene = course.scene(at: time, shape: shape, motion: GlobeMotion())
            #expect(scene.word?.gathered == 1 && scene.word?.left == 0)
            #expect(abs(Double(scene.visibility) - visibility) < 0.01, "\(time) s")
        }
    }
}

/// For people to look at: the whole course over dark and light as raw frames, and the readable moment.
/// `GLOBE_PREVIEW_DIR=/some/folder swift test --filter writeHints`, then
/// `ffmpeg -f rawvideo -pix_fmt rgba -s <size in the file name> -r 25 -i hint-<size>.rgba hint.gif`
@Test(.enabled(if: previewFolder != nil))
func writeHints() throws {
    let folder = URL(filePath: try #require(previewFolder))
    let renderer = try GlobeRenderer(mask: worldMask())
    for language in ["tr", "en"] {
        for (part, shortcut) in [("", "fn+V"), ("-long", "fn+⌃⌥Space"), ("-menu", nil)] as [(String, String?)] {
            var layout = HintLayout(shortcut: shortcut)
            if language == "tr" { layout = HintLayout(shortcut: shortcut, caption: shortcut == nil ? "Metin bekliyor · menüye bakın" : "Metin bekliyor") }
            let shape = try #require(renderer.makeWord(layout, scale: 2))
            var press = PressTimeline(start: -5)
            press.form(at: -4)
            var motion = GlobeMotion()
            var course = HintCourse(from: press, at: 0, isReduced: false)
            let width = Int(layout.panel.width) * 2, height = Int(layout.panel.height) * 2

            func picture(_ time: Double) throws -> CGContext {
                let scene = course.scene(at: time, shape: shape, motion: motion)
                let hint = try RenderedGlobe(renderer, scene, points: width / 2, tall: height / 2).image()
                return try drawn(width, 2 * height) { context in
                    for (row, gray) in [0.97, 0.11].enumerated() {
                        let place = CGRect(x: 0, y: row * height, width: width, height: height)
                        context.setFillColor(gray: gray, alpha: 1)
                        context.fill(place)
                        context.draw(hint, in: place)
                    }
                }
            }
            for _ in 0..<60 { motion.advance(by: 1 / 60, target: nil) }
            try save(#require(picture(2).makeImage()), to: folder.appending(path: "hint\(part)-\(language).png"))
            guard part.isEmpty, language == "tr" else { continue }
            course.leave(at: 4, atOnce: false)
            motion = GlobeMotion()
            var frames = Data()
            for step in -20..<130 {
                let time = Double(step) / 25
                if time < course.arrival { motion.advance(by: 1 / 25, target: nil, isThinking: time < 0) }
                try frames.append(picture(time).rgba())
            }
            try frames.write(to: folder.appending(path: "hint-\(width)x\(2 * height).rgba"))
        }
    }
}

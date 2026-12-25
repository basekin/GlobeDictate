import CoreGraphics
import Foundation
import simd
import Testing
@testable import GlobeDictateCore

// MARK: - Startup

/// Points spread over the whole globe, as in the app.
private let startupBases = (0..<400).map { index in
    let height = 1 - (2 * Float(index) + 1) / 400
    let ring = (1 - height * height).squareRoot()
    let longitude = 2.39996 * Float(index)
    return SIMD3(ring * sin(longitude), height, ring * cos(longitude))
}

/// Model ready before the fall may begin, and at two moments of the endless circling.
private let readyTimes = [0.4, 2.37, 7.9]
private let fall = Double(StartupChoreography.fallDuration)

/// The animation as it is seen, where a later `ready` is not known in advance.
private struct Startup {
    let ready: Double
    let end: Double

    init(ready: Double) {
        self.ready = ready
        var timeline = StartupTimeline(start: 0)
        timeline.signalReady(at: ready)
        end = timeline.end!
    }

    var impact: Double { max(ready, StartupTimeline.earliestFall) + fall }

    func frame(at time: Double) -> StartupFrame {
        var timeline = StartupTimeline(start: 0)
        if time >= ready { timeline.signalReady(at: ready) }
        return timeline.frame(at: time)
    }

    func positions(at time: Double) -> [SIMD3<Float>] {
        let frame = frame(at: time)
        return startupBases.enumerated().map {
            StartupChoreography.position(base: $1, index: $0, frame: frame)
        }
    }

    /// Mean position of the points in one ball, without its tail.
    func ball(_ side: Float, at time: Double) -> SIMD3<Float> {
        let points = zip(startupBases.indices, positions(at: time)).filter {
            let seed = StartupSeed(index: $0.0)
            return seed.side == side && seed.lag == 0
        }
        return points.reduce(.zero) { $0 + $1.1 } / Float(points.count)
    }
}

/// Eastward turn from one direction to the next around the globe's axis, in radians.
private func turn(from a: SIMD3<Float>, to b: SIMD3<Float>) -> Float {
    atan2(a.z * b.x - a.x * b.z, a.x * b.x + a.z * b.z)
}

@Test func fastStartStillPlaysEveryPart() throws {
    var timeline = StartupTimeline(start: 100)
    timeline.signalReady(at: 100.4)
    #expect(timeline.frame(at: 100).looseness == 1)
    #expect(timeline.frame(at: 100.8).looseness == 0)
    #expect(timeline.frame(at: 100.9).fall < 0)
    let impact = 100 + StartupTimeline.earliestFall + fall
    #expect(timeline.frame(at: impact).formed == 0)
    let formed = impact + Double(StartupChoreography.settleDuration)
    #expect(timeline.frame(at: formed + 0.001).formed == 1)
    let end = try #require(timeline.end)
    let departure = try #require(timeline.departure)
    #expect((4...4.5).contains(departure - 100))
    // The finished globe turns for a moment before it leaves or fades.
    #expect(abs(departure - formed - 0.6) < 0.001)
    #expect(timeline.frame(at: departure).visibility == 1)
    #expect(!timeline.isFinished(at: end - 0.01) && timeline.isFinished(at: end))
    #expect(timeline.frame(at: end).visibility == 0)
}

@Test func ballsCircleAtTheSameDistanceUntilReady() {
    var timeline = StartupTimeline(start: 0)
    #expect(timeline.end == nil)
    #expect(!timeline.isFinished(at: 1000))
    #expect(timeline.frame(at: 1000).fall < 0 && timeline.frame(at: 1000).visibility == 1)
    let waiting = Startup(ready: 1000)
    let start = simd_length(waiting.ball(1, at: 1))
    for time in stride(from: 1.0, to: 9, by: 0.37) {
        #expect(abs(simd_length(waiting.ball(1, at: time)) - start) < 0.08)
        #expect(turn(from: waiting.ball(1, at: time), to: waiting.ball(1, at: time + 0.1)) > 0.3)
    }
    // Only the first signal counts.
    timeline.signalReady(at: 30)
    let end = timeline.end
    timeline.signalReady(at: 35)
    #expect(timeline.end == end)
}

@Test(arguments: readyTimes) func startupPlaysWithoutJumps(ready: Double) {
    let startup = Startup(ready: ready)
    let rate = 240.0
    var last = startup.positions(at: 0)
    var lastSpeeds: [SIMD3<Float>]?
    var largestSpeed: Float = 0, largestChange: Float = 0, largestRadius: Float = 0
    for step in 1...Int((startup.end + 0.1) * rate) {
        let next = startup.positions(at: Double(step) / rate)
        let speeds = zip(next, last).map { ($0 - $1) * Float(rate) }
        if let lastSpeeds {
            largestChange = max(largestChange, zip(speeds, lastSpeeds).map { simd_distance($0, $1) }.max()!)
        }
        largestSpeed = max(largestSpeed, speeds.map { simd_length($0) }.max()!)
        largestRadius = max(largestRadius, next.map { simd_length($0) }.max()!)
        (last, lastSpeeds) = (next, speeds)
    }
    // Globe radii per second. Speeds stay finite, and within one 240th of a second none changes
    // by more than a fraction of it, not even in the collision.
    #expect(largestSpeed < 16)
    #expect(largestChange < 2.5)
    #expect(largestRadius < 1.9)
}

@Test(arguments: readyTimes) func startupEndsExactlyOnTheGlobe(ready: Double) {
    let startup = Startup(ready: ready)
    #expect(startup.positions(at: startup.end) == startupBases)
    #expect(startup.positions(at: startup.end + 60) == startupBases)
    #expect(startup.frame(at: startup.end).tilt == 0.35)
    var finished = startup.frame(at: startup.end)
    finished.time = StartupTimeline.finished.time
    #expect(finished.formed == 1 && finished.turn == 0)
}

@Test(arguments: readyTimes) func everythingTurnsTheSameWay(ready: Double) {
    let startup = Startup(ready: ready)
    // Both balls, until they touch.
    for time in stride(from: 0.8, to: startup.impact - 0.2, by: 0.05) {
        for side in [1, -1] as [Float] {
            #expect(turn(from: startup.ball(side, at: time), to: startup.ball(side, at: time + 0.05)) > 0.2)
        }
    }
    // The dust as a whole after the collision, never slower than the globe that it becomes.
    for time in stride(from: startup.impact, to: startup.end - 0.5, by: 0.05) {
        let now = startup.positions(at: time), next = startup.positions(at: time + 0.01)
        var spin: Float = 0, inertia: Float = 0
        for (a, b) in zip(now, next) {
            spin += a.z * b.x - a.x * b.z
            inertia += a.x * a.x + a.z * a.z
        }
        #expect(spin / inertia / 0.01 > 0.95 * StartupChoreography.spinSpeed, "at \(time) s")
    }
}

@Test(arguments: readyTimes) func ballsFallTogetherThenScatterThenContract(ready: Double) {
    let startup = Startup(ready: ready)
    var gap = Float.infinity
    for time in stride(from: startup.impact - fall + 0.1, through: startup.impact, by: 0.05) {
        let next = simd_distance(startup.ball(1, at: time), startup.ball(-1, at: time))
        #expect(next < gap)
        gap = next
    }
    /// Distance from the centre of the outermost twentieth.
    func reach(_ sinceImpact: Double) -> Float {
        startup.positions(at: startup.impact + sinceImpact).map { simd_length($0) }.sorted()[380]
    }
    #expect(reach(0.65) > 1.6 * reach(0.1))
    #expect(reach(0.65) > 1.1 * reach(1.2))
    #expect(abs(reach(Double(StartupChoreography.settleDuration)) - 1) < 0.0001)
}

@Test func dotsLandOneAfterAnother() {
    let startup = Startup(ready: 1)
    let landed = [0.9, 1.2, 1.4, 1.6, 1.85].map { time in
        let frame = startup.frame(at: startup.impact + time)
        return startupBases.indices.count {
            StartupChoreography.landed(seed: StartupSeed(index: $0), frame: frame) > 0.999
        }
    }
    #expect(landed[0] == 0 && landed[4] == 400)
    #expect(zip(landed, landed.dropFirst()).allSatisfy { $1 > $0 + 20 })
}

@Test func startupIsReproducibleAndFinite() {
    #expect(Startup(ready: 1).positions(at: 2.2) == Startup(ready: 1).positions(at: 2.2))
    #expect(StartupSeed(index: 5) == StartupSeed(index: 5) && StartupSeed(index: 5) != StartupSeed(index: 7))
    var timeline = StartupTimeline(start: 0)
    for _ in 0..<2 {
        for time in [-5, 0, 1e9, .greatestFiniteMagnitude, .infinity, -.infinity, .nan] {
            for index in [0, -1, Int.min, Int.max] {
                let p = StartupChoreography.position(base: [0, 0, 1], index: index, frame: timeline.frame(at: time))
                #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite, "\(time) \(index)")
            }
        }
        timeline.signalReady(at: 1)
    }
}

// MARK: - Flight to the menu bar

private let flights = [
    // From the middle to the right, to the left, on a screen below the main one, straight up, and to
    // the place where it already is.
    StartupFlight(from: CGPoint(x: 1280, y: 705), radius: 88, to: CGPoint(x: 1840, y: 1425), radius: 7.6, landingSpin: 0.4),
    StartupFlight(from: CGPoint(x: 1280, y: 705), radius: 88, to: CGPoint(x: 700, y: 1425), radius: 7.6, landingSpin: 0.4),
    StartupFlight(from: CGPoint(x: 1221, y: -468), radius: 88, to: CGPoint(x: 1400, y: -16), radius: 7.6, landingSpin: 0.4),
    StartupFlight(from: CGPoint(x: 600, y: 400), radius: 88, to: CGPoint(x: 600, y: 1000), radius: 7.6, landingSpin: 0.4),
    StartupFlight(from: CGPoint(x: 600, y: 400), radius: 88, to: CGPoint(x: 600, y: 400), radius: 7.6, landingSpin: 0.4),
]

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

@Test(arguments: flights) func flightLeadsFromTheGlobeToTheIcon(flight: StartupFlight) {
    #expect((0.6...0.8).contains(StartupFlight.duration))
    for time in [-1.0, 0] {
        #expect(flight.centre(at: time) == flight.start && flight.radius(at: time) == flight.startRadius)
    }
    for time in [StartupFlight.duration, 10] {
        #expect(distance(flight.centre(at: time), flight.end) < 0.001)
        #expect(abs(flight.radius(at: time) - flight.endRadius) < 0.001)
    }
    #expect(StartupFlight.glyph(at: 0) == 0 && StartupFlight.glyph(at: StartupFlight.duration) == 1)
    let way = distance(flight.start, flight.end)
    var last = flight.start, lastRadius = flight.startRadius, length: CGFloat = 0, speeds: [CGFloat] = []
    for step in 1...70 {
        let time = Double(step) / 100
        let centre = flight.centre(at: time), radius = flight.radius(at: time)
        #expect(radius < lastRadius)
        // The globe with its outline stays within the panel.
        #expect(flight.bounds.contains(CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)))
        speeds.append(distance(centre, last))
        length += speeds.last!
        (last, lastRadius) = (centre, radius)
    }
    guard way > 0 else { return }
    // Slightly curved, slow at first, fastest in the later part.
    #expect((1.01...1.15).contains(length / way))
    #expect(speeds[9] < speeds[40] / 3)
    #expect((35...55).contains(speeds.firstIndex(of: speeds.max()!)!))
}

@Test func flightTurnsOnWithoutAJump() throws {
    var timeline = StartupTimeline(start: 0)
    timeline.signalReady(at: 1)
    let departure = try #require(timeline.departure)
    let flight = flights[0]
    func turn(_ time: Double) -> Float {
        time < departure ? timeline.frame(at: time).turn : flight.frame(at: time - departure).turn
    }
    #expect(abs(turn(departure) - timeline.frame(at: departure).turn) < 0.001)
    var last = turn(departure - 0.1)
    for step in -9...70 {
        let next = turn(departure + Double(step) / 100)
        let speed = (next - last) * 100
        #expect(speed > 0.35 && speed < 1.6, "\(speed) at \(step)")
        last = next
    }
    #expect(last == 0)
    #expect(abs(flight.frame(at: 0.7).turn - flight.frame(at: 0.69).turn - 0.004) < 0.0005)
    // The globe is complete all the way.
    #expect(flight.frame(at: 0).formed == 1 && flight.frame(at: 0).tilt == 0.35)
}

// MARK: - Hotkey press

private func pressed(live: Double?) -> PressTimeline {
    var press = PressTimeline(start: 10)
    if let live { press.form(at: 10 + live) }
    return press
}

private func positions(_ press: PressTimeline, at time: Double) -> [SIMD3<Float>] {
    let frame = press.frame(at: 10 + time)
    return startupBases.enumerated().map { index, base in
        frame.map { StartupChoreography.position(base: base, index: index, frame: $0) } ?? base
    }
}

@Test func dustCirclesUntilTheMicrophoneIsLive() throws {
    let press = pressed(live: nil)
    for time in [0, 0.1, 3, 500, 1e9] {
        let frame = try #require(press.frame(at: 10 + time))
        #expect(frame.fall < 0 && frame.formed == 0 && frame.looseness == 0 && frame.visibility == 1)
    }
    // In motion from the first moment.
    #expect(simd_distance(positions(press, at: 0)[0], positions(press, at: 0.05)[0]) > 0.1)
}

@Test func globeFormsQuicklyOnceTheMicrophoneIsLive() {
    #expect((0.35...0.45).contains(PressTimeline.formingDuration))
    for live in [0, 0.13, 2.6] {
        var press = pressed(live: live)
        #expect(press.frame(at: 10 + live + PressTimeline.formingDuration - 0.01) != nil)
        #expect(press.frame(at: 10 + live + PressTimeline.formingDuration + 0.001) == nil)
        // Only the first call counts.
        let first = press
        press.form(at: 10 + live + 0.2)
        #expect(press == first)
    }
}

@Test func pressAnimationHasNoJumps() {
    for live in [0, 0.13, 0.77] {
        let press = pressed(live: live)
        var last = positions(press, at: 0)
        var largestSpeed: Float = 0
        // 1 ms apart, past the moment the globe takes over from the last frame.
        for step in 1...Int((live + 0.6) * 1000) {
            let next = positions(press, at: Double(step) / 1000)
            largestSpeed = max(largestSpeed, zip(next, last).map { simd_distance($0, $1) * 1000 }.max()!)
            last = next
        }
        // Globe radii per second: quick, but no point ever skips a part of its way.
        #expect(largestSpeed < 40, "live after \(live)")
        #expect(last == startupBases)
    }
}

@Test func pressAnimationIsFiniteForAnyTime() {
    for press in [pressed(live: nil), pressed(live: 1), pressed(live: -5)] {
        for time in [-1e9, 0, 1e12, .infinity, -.infinity, .nan] {
            #expect(positions(press, at: time).allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
    }
}

// MARK: - Motion

@Test func bandsJumpUpAndFallBackMoreSlowly() {
    var features = AudioFeatures()
    features.bands[2] = 0.8
    var motion = GlobeMotion()
    /// Seconds until band 2 has gone 80% of the way.
    func time(to target: VoiceVisuals?, where isThere: (Float) -> Bool) -> Float {
        for step in 1...500 {
            motion.advance(by: 0.002, target: target)
            if isThere(motion.voice.strengths[2]) { return Float(step) * 0.002 }
        }
        return .infinity
    }
    let attack = time(to: .from(features)) { $0 > 0.64 }
    let release = time(to: nil) { $0 < 0.16 }
    #expect((0.02...0.05).contains(attack))
    #expect((0.1...0.25).contains(release))
    #expect(motion.voice.strengths[1] == 0)
}

@Test func thinkingCalmsTheVoiceAndSpinsFaster() {
    var motion = GlobeMotion()
    for _ in 0..<20 { motion.advance(by: 1 / 60, target: .from(.init(bands: .one, rate: 0))) }
    #expect(motion.voice.strengths[0] > 0.9)
    for _ in 0..<90 { motion.advance(by: 1 / 60, target: nil, isThinking: true) }
    #expect(motion.voice.strengths.max() < 0.01)
    #expect(motion.thinking > 0.95)
    #expect(motion.voice.spinSpeed > 1.4)
}

@Test func motionSurvivesOddSteps() {
    var motion = GlobeMotion()
    let before = motion.rotationY
    motion.advance(by: 3600, target: nil)
    #expect(abs(motion.rotationY - before) < 0.1)
    let after = motion
    motion.advance(by: .nan, target: nil)
    motion.advance(by: -1, target: nil)
    #expect(motion == after)
}

// MARK: - Fade

@Test func fadeRunsAndTurnsRoundWithoutAJump() {
    var fade = Fade(duration: 0.12)
    #expect(fade.value(at: 5) == 0)
    fade.run(to: true, at: 10)
    #expect(fade.value(at: 10) == 0)
    #expect(fade.value(at: 10.2) == 1)
    fade.run(to: false, at: 20)
    let half = fade.value(at: 20.06)
    #expect(abs(half - 0.5) < 0.001)
    fade.run(to: true, at: 20.06)
    #expect(abs(fade.value(at: 20.06) - half) < 0.001)
    #expect(fade.value(at: 20.13) == 1)
    // Asking again for the same direction does not restart it.
    fade.run(to: true, at: 20.13)
    #expect(fade.value(at: 20.13) == 1)
}

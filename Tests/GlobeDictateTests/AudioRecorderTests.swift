import AVFoundation
import GlobeDictateCore
import Testing
import os
@testable import GlobeDictate

private final class FakeCapture: MicrophoneCapturing {
    let device: InputDevice
    var isRunning = false
    var onSamples: ([Float]) -> Void = { _ in }

    init(_ device: InputDevice) { self.device = device }

    func start() { isRunning = true }
    func stop() { isRunning = false }
}

/// Uses fake captures and never opens the microphone.
@MainActor
@Suite(.serialized)
final class AudioRecorderTests {
    private var device: InputDevice? = InputDevice(id: 1, sampleRate: 48_000)
    private var captures: [FakeCapture] = []

    private func makeRecorder() -> AudioRecorder {
        AudioRecorder(system: .init(
            currentDevice: { self.device },
            makeCapture: {
                let capture = FakeCapture($0)
                self.captures.append(capture)
                return capture
            }
        ))
    }

    /// Posts from another thread, as the engine does, while the main thread is busy.
    /// False if the poster had to wait for the main thread.
    private func postChanges(_ count: Int) -> Bool {
        let done = DispatchSemaphore(value: 0)
        // A thread of its own: on a busy machine the shared ones may all be taken.
        Thread.detachNewThread {
            for _ in 0..<count {
                NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: nil)
            }
            done.signal()
        }
        return done.wait(timeout: .now() + 10) == .success
    }

    @Test func burstOfChangesWhileRecordingSwitchesOnceAndKeepsTheAudio() async throws {
        let recorder = makeRecorder()
        try recorder.start()
        captures[0].onSamples([1, 2])
        device = InputDevice(id: 2, sampleRate: 24_000)
        #expect(postChanges(20))
        #expect(captures.count == 1)  // nothing happens inside the notification
        #expect(await eventually { self.captures.count == 2 })
        try await Task.sleep(for: .milliseconds(250))
        #expect(captures.count == 2)
        #expect(!captures[0].isRunning)
        #expect(captures[1].isRunning && captures[1].device.id == 2)
        captures[1].onSamples([3])
        #expect(recorder.stop() == [1, 2, 3])
    }

    @Test func microphoneIsOffAtOnceWhenAsked() throws {
        let recorder = makeRecorder()
        try recorder.start()
        captures[0].onSamples([1, 2])
        let start = ContinuousClock.now
        #expect(recorder.stop(atOnce: true) == [1, 2])
        #expect(ContinuousClock.now - start < .milliseconds(100))
        #expect(!captures[0].isRunning && !recorder.isRecording)
    }

    /// 100 ms of audio in one buffer reach the globe one block after another.
    @Test func largeBuffersAreShownAtThePaceTheyWereSpoken() async throws {
        let recorder = makeRecorder()
        var arrivals: [ContinuousClock.Instant] = []
        recorder.onFeatures = { _ in arrivals.append(.now) }
        try recorder.start()
        let start = ContinuousClock.now
        captures[0].onSamples([Float](repeating: 0.1, count: 3 * 528))
        #expect(await eventually { arrivals.count == 3 })
        #expect(arrivals[2] - start >= .milliseconds(65))
        #expect(arrivals == arrivals.sorted())
        // What is still under way when the recording ends is not shown any more.
        captures[0].onSamples([Float](repeating: 0.1, count: 3 * 528))
        _ = recorder.stop()
        try await Task.sleep(for: .milliseconds(120))
        #expect(arrivals.count == 3)
    }

    /// Blocks that all give different features, and those features.
    private func risingBlocks(_ count: Int) -> (blocks: [[Float]], features: [AudioFeatures]) {
        var extractor = AudioFeatureExtractor()
        let blocks = (1...count).map { block in
            (0..<528).map { Float(block) / Float(4 * count) * sin(Float($0) * 0.3) }
        }
        return (blocks, blocks.map { extractor.process($0) })
    }

    /// The system may also deliver several buffers at the same moment.
    @Test func bunchedBuffersAreShownInOrderAndAtTheirPace() async throws {
        let recorder = makeRecorder()
        var shown: [AudioFeatures] = []
        var arrivals: [ContinuousClock.Instant] = []
        recorder.onFeatures = {
            shown.append($0)
            arrivals.append(.now)
        }
        let (blocks, features) = risingBlocks(4)
        #expect(Set(features.map(\.bands)).count == 4)
        try recorder.start()
        // Not from the first arrival: on a busy Mac that one may be late, and the others then are closer.
        let start = ContinuousClock.now
        captures[0].onSamples(blocks[0] + blocks[1])
        captures[0].onSamples(blocks[2] + blocks[3])
        #expect(await eventually { shown.count == 4 })
        #expect(shown == features)
        #expect(arrivals[3] - start >= .milliseconds(80))
        recorder.discard()
    }

    /// Far too much audio at once: the oldest is skipped, so that the globe does not trail the voice.
    @Test func visualsNeverTrailTheVoice() async throws {
        let recorder = makeRecorder()
        var shown: [AudioFeatures] = []
        recorder.onFeatures = { shown.append($0) }
        let (blocks, features) = risingBlocks(18)
        try recorder.start()
        let start = ContinuousClock.now
        for first in stride(from: 0, to: 18, by: 3) { captures[0].onSamples(Array(blocks[first..<first + 3].joined())) }
        #expect(await eventually { shown.last == features.last })
        // Speaking it took 594 ms.
        #expect(ContinuousClock.now - start < .milliseconds(450))
        #expect(shown.count <= 6)
        // In the order they were spoken, and nothing comes after the newest.
        try await Task.sleep(for: .milliseconds(200))
        let order = shown.compactMap { features.firstIndex(of: $0) }
        #expect(order.count == shown.count && order == order.sorted() && shown.last == features.last)
        // All of it is recorded.
        #expect(recorder.stop().count == 18 * 528)
    }

    @Test func burstOfChangesWhileIdlePreparesTheNewDeviceOnce() async throws {
        let recorder = makeRecorder()
        recorder.prepare()
        device = InputDevice(id: 2, sampleRate: 48_000)
        #expect(postChanges(20))
        #expect(await eventually { self.captures.count == 2 })
        // Changes that leave the device as it is, such as those caused by preparing, do nothing.
        #expect(postChanges(5))
        try await Task.sleep(for: .milliseconds(250))
        #expect(captures.count == 2)
        try recorder.start()
        #expect(captures.count == 2 && captures[1].isRunning)
        recorder.discard()
    }

    @Test func losingTheOnlyDeviceKeepsWhatWasRecorded() async throws {
        let recorder = makeRecorder()
        var losses = 0
        recorder.onLost = { _ in losses += 1 }
        try recorder.start()
        captures[0].onSamples([1, 2])
        device = nil
        #expect(postChanges(3))
        #expect(await eventually { losses == 1 })
        #expect(postChanges(3))
        try await Task.sleep(for: .milliseconds(250))
        #expect(losses == 1)
        #expect(recorder.stop() == [1, 2])
    }
}

@MainActor
@Suite struct DelayedReleaseTests {
    private final class Probe {
        let onRelease: (Bool) -> Void
        init(_ onRelease: @escaping (Bool) -> Void) { self.onRelease = onRelease }
        deinit { onRelease(Thread.isMainThread) }
    }

    /// Creates and drops an owner on another thread while the main thread waits.
    private func dropOnAnotherThread(_ onRelease: @escaping @Sendable (Bool) -> Void) {
        let dropped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = DelayedRelease(Probe(onRelease), delay: 0.1)
            dropped.signal()
        }
        dropped.wait()
    }

    @Test func objectDroppedOnAnotherThreadIsReleasedLaterOnMain() async {
        let releases = OSAllocatedUnfairLock(initialState: [Bool]())
        dropOnAnotherThread { isMain in releases.withLock { $0.append(isMain) } }
        #expect(releases.withLock { $0.isEmpty })
        #expect(await eventually { releases.withLock { $0 == [true] } })
    }

    @Test func engineOutlivesItsOwner() async {
        weak var engine: AVAudioEngine?
        do {
            let owner = DelayedRelease(AVAudioEngine(), delay: 0.1)
            engine = owner.object
        }
        #expect(engine != nil)
        #expect(await eventually { engine == nil })
    }
}

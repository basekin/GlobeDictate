import AVFoundation
import GlobeDictateCore

/// The audio of a recording that may still be going on. May be used on any thread.
protocol RecordedAudio: AnyObject {
    /// A copy, from a position on.
    func samples(from start: Int) -> [Float]
}

/// Records the default microphone as 16 kHz mono, only between `start` and `stop`/`discard`.
/// Main thread only.
final class AudioRecorder {
    /// Voice features for the visuals, about 30 times a second, on the main thread.
    var onFeatures: (AudioFeatures) -> Void = { _ in }
    /// The microphone was lost while recording. What was recorded so far is kept.
    var onLost: (Error) -> Void = { _ in }

    /// The last buffer holds the end of the last word; the system may deliver it this late.
    private static let lastBufferTimeout = 0.15
    private static let maxDeviceChanges = 5
    /// Devices, Bluetooth above all, announce one change several times in a row.
    private static let changeSettleTime = 0.1

    /// What the recorder needs from the system; replaced in tests.
    struct System {
        var currentDevice: () -> InputDevice? = InputDevice.current
        var makeCapture: (InputDevice) throws -> MicrophoneCapturing = { try MicrophoneCapture(device: $0) }
    }

    private let system: System
    private var changeObserver: NSObjectProtocol?
    private var prepared: MicrophoneCapturing?
    private var capture: MicrophoneCapturing?
    private var recording: Recording?
    private var deviceChanges = 0

    var isRecording: Bool { recording != nil }

    init(system: System = System()) {
        self.system = system
        let change = CoalescedMainAction(delay: Self.changeSettleTime) { [weak self] in
            self?.configurationChanged()
        }
        // Posted on an internal queue of the engine. With `queue: .main` that queue would wait for
        // the main thread, which in turn waits for it when it stops the engine.
        changeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { _ in change.schedule() }
    }

    deinit {
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
    }

    /// Sets the engine up without turning the microphone on, so that `start` is quick.
    /// Call only when microphone access is granted.
    func prepare() {
        guard !isRecording, let device = system.currentDevice(), prepared?.device != device else { return }
        do {
            prepared = try system.makeCapture(device)
        } catch {
            log(error, "prepare failed")
        }
    }

    /// Forgets the prepared engine; needed after sleep.
    func reset() {
        prepared = nil
    }

    func start() throws {
        guard !isRecording else { return }
        let recording = Recording()
        recording.onFeatures = { [weak self, weak recording] features in
            guard let self, let recording, self.recording === recording else { return }
            onFeatures(features)
        }
        capture = try startCapture(for: recording)
        self.recording = recording
        deviceChanges = 0
    }

    /// The recording under way.
    var audio: RecordedAudio? { recording }

    /// Ends the recording and returns all of it. Waits briefly for the audio still under way, unless
    /// the microphone has to be off at once.
    func stop(atOnce: Bool = false) -> [Float] {
        guard let recording else { return [] }
        if capture != nil, !atOnce { recording.waitForNextBuffer(timeout: Self.lastBufferTimeout) }
        endCapture()
        return recording.samples()
    }

    /// Ends the recording and drops the audio.
    func discard() {
        guard isRecording else { return }
        endCapture()
    }

    private func endCapture() {
        capture?.stop()
        capture = nil
        recording = nil
        DispatchQueue.main.async { [weak self] in self?.prepare() }
    }

    private func startCapture(for recording: Recording) throws -> MicrophoneCapturing {
        guard let device = system.currentDevice() else { throw AudioError.noInputDevice }
        let ready = prepared?.device == device ? prepared : nil
        prepared = nil
        if let ready {
            do {
                try start(ready, for: recording)
                return ready
            } catch {
                log(error, "prepared engine did not start")
            }
        }
        do {
            let fresh = try system.makeCapture(device)
            try start(fresh, for: recording)
            return fresh
        } catch {
            log(error, "engine did not start")
            throw error as? AudioError ?? AudioError.engine(error.localizedDescription)
        }
    }

    private func start(_ capture: MicrophoneCapturing, for recording: Recording) throws {
        capture.onSamples = { recording.append($0) }
        do {
            try capture.start()
        } catch {
            capture.stop()
            throw error
        }
    }

    /// The input device or its format may have changed. If so, carry on with the new one in the
    /// same recording, or prepare it for the next.
    private func configurationChanged() {
        guard let recording else {
            // Nothing to do without a prepared engine; with one, only if the device is another.
            if prepared != nil { prepare() }
            return
        }
        guard let capture, !capture.isRunning || system.currentDevice() != capture.device else { return }
        capture.stop()
        self.capture = nil
        deviceChanges += 1
        do {
            guard deviceChanges <= Self.maxDeviceChanges else { throw AudioError.engine("device keeps changing") }
            self.capture = try startCapture(for: recording)
            Log.audio.notice("continued on a new input device")
        } catch {
            onLost(error)
        }
    }

    private func log(_ error: Error, _ what: String) {
        Log.audio.error("\(what, privacy: .public): \(String(describing: error), privacy: .public)")
    }
}

/// The audio of one recording, collected on its own queue.
private final class Recording: RecordedAudio {
    /// Called on the main thread. Set before audio arrives.
    var onFeatures: (AudioFeatures) -> Void = { _ in }

    private let queue = DispatchQueue(label: "local.globedictate.recording", qos: .userInitiated)
    private let bufferArrived = DispatchSemaphore(value: 0)
    private var collected: [Float] = []
    private var rechunker = SampleRechunker()
    private var extractor = AudioFeatureExtractor()
    private static let blockDuration = Double(SampleRechunker().blockSize) / 16_000
    /// The visuals trail the voice by at most about 150 ms.
    private static let maxWaiting = Int(0.15 / blockDuration)
    /// Features not passed on yet, oldest first.
    private var waiting: [AudioFeatures] = []
    private var isPassingOn = false

    func append(_ samples: [Float]) {
        queue.async { [self] in
            collected += samples
            waiting += rechunker.append(samples).map { extractor.process($0) }
            waiting.removeFirst(max(0, waiting.count - Self.maxWaiting))
            if !isPassingOn { passOn(at: .now()) }
            bufferArrived.signal()
        }
    }

    /// The system may deliver 100 ms at once, or several buffers together. Their blocks are passed
    /// on one by one at the pace they were spoken, or the globe would skip most of them.
    private func passOn(at time: DispatchTime) {
        isPassingOn = !waiting.isEmpty
        guard isPassingOn else { return }
        let features = waiting.removeFirst()
        DispatchQueue.main.async { [self] in onFeatures(features) }
        let next = time + Self.blockDuration
        queue.asyncAfter(deadline: next) { [self] in passOn(at: next) }
    }

    func waitForNextBuffer(timeout: TimeInterval) {
        while bufferArrived.wait(timeout: .now()) == .success {}
        _ = bufferArrived.wait(timeout: .now() + timeout)
    }

    func samples() -> [Float] {
        queue.sync { collected }
    }

    func samples(from start: Int) -> [Float] {
        queue.sync { Array(collected[min(start, collected.count)...]) }
    }
}

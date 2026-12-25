import AVFoundation
import CoreAudio
import GlobeDictateCore
import ObjCExceptions

enum AudioError: LocalizedError {
    case noInputDevice
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .noInputDevice: Text.microphoneMissing()
        case .engine: Text.microphoneFailed()
        }
    }
}

/// The default input device and its sample rate; a prepared capture is stale once either changes.
struct InputDevice: Equatable {
    let id: AudioDeviceID
    let sampleRate: Double

    static func current() -> InputDevice? {
        var id = AudioDeviceID(kAudioObjectUnknown)
        guard read(kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &id),
              id != kAudioObjectUnknown
        else { return nil }
        var rate = 0.0
        guard read(kAudioDevicePropertyNominalSampleRate, of: id, into: &rate) else { return nil }
        return InputDevice(id: id, sampleRate: rate)
    }

    private static func read<T: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout T
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}

/// What `AudioRecorder` needs from a capture; replaced in tests.
protocol MicrophoneCapturing: AnyObject {
    var device: InputDevice { get }
    var isRunning: Bool { get }
    var onSamples: ([Float]) -> Void { get set }
    func start() throws
    func stop()
}

/// One use of the microphone: prepared by `init`, running between `start` and `stop`.
/// May be dropped at any time and on any thread, see `DelayedRelease`.
final class MicrophoneCapture: MicrophoneCapturing {
    let device: InputDevice
    private let engineOwner = DelayedRelease(AVAudioEngine())
    private var engine: AVAudioEngine { engineOwner.object }
    var isRunning: Bool { engine.isRunning }
    /// Receives 16 kHz mono samples on an audio thread. Set before `start`.
    var onSamples: ([Float]) -> Void = { _ in }

    private let converter = SampleConverter()

    init(device: InputDevice) throws {
        self.device = device
        try catching {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioError.noInputDevice }
            // About 20 ms; the system may choose larger buffers.
            input.installTap(
                onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 50), format: nil
            ) { [weak self] buffer, _ in
                guard let self else { return }
                onSamples(converter.convert(buffer))
            }
            engine.prepare()
        }
    }

    func start() throws {
        try catching { try engine.start() }
    }

    func stop() {
        try? catching {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    /// Runs `body`, turning Objective-C exceptions into Swift errors.
    private func catching(_ body: () throws -> Void) throws {
        var thrown: Error?
        let exception = ObjCExceptionRaised {
            do { try body() } catch { thrown = error }
        }
        if let exception { throw AudioError.engine(exception) }
        if let thrown { throw thrown }
    }
}

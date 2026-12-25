import AVFoundation

/// Converts a stream of microphone buffers to 16 kHz mono. Used from one thread at a time.
final class SampleConverter {
    private static let output = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
    )!
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard buffer.frameLength > 0, let mono = mixDown(buffer) else { return [] }
        if converter?.inputFormat != mono.format {
            converter = AVAudioConverter(from: mono.format, to: Self.output)
        }
        let ratio = Self.output.sampleRate / mono.format.sampleRate
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 64
        guard let converter,
              let result = AVAudioPCMBuffer(pcmFormat: Self.output, frameCapacity: capacity)
        else { return [] }

        var isConsumed = false
        let status = converter.convert(to: result, error: nil) { _, inputStatus in
            inputStatus.pointee = isConsumed ? .noDataNow : .haveData
            defer { isConsumed = true }
            return isConsumed ? nil : mono
        }
        guard status != .error, let samples = result.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: Int(result.frameLength)))
    }

    /// Averages the channels.
    private func mixDown(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let channels = buffer.floatChannelData, buffer.format.sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let mixed = mono.floatChannelData?[0]
        else { return nil }
        mono.frameLength = buffer.frameLength
        let channelCount = Int(buffer.format.channelCount)
        for frame in 0..<Int(buffer.frameLength) {
            var sum: Float = 0
            for channel in 0..<channelCount { sum += channels[channel][frame * buffer.stride] }
            mixed[frame] = sum / Float(channelCount)
        }
        return mono
    }
}

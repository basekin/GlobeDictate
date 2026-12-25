import AVFoundation
import GlobeDictateCore
import ObjCExceptions
import Testing
@testable import GlobeDictate

private func sine(rate: Double, channels: AVAudioChannelCount, frames: Int, from start: Int) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(channels) {
        for i in 0..<frames {
            buffer.floatChannelData![channel][i] = 0.5 * sin(2 * .pi * 440 * Float(start + i) / Float(rate))
        }
    }
    return buffer
}

@Test(arguments: [(48_000.0, 1), (44_100.0, 2), (24_000.0, 1), (16_000.0, 1)])
func convertsAStreamTo16kMono(rate: Double, channels: Int) {
    let converter = SampleConverter()
    let frames = Int(rate / 50)
    var samples: [Float] = []
    for i in 0..<50 {
        samples += converter.convert(
            sine(rate: rate, channels: AVAudioChannelCount(channels), frames: frames, from: i * frames))
    }
    #expect(abs(samples.count - 16_000) < 200)
    #expect(abs(loudestWindowRMS(samples) - 0.5 / Float(2).squareRoot()) < 0.01)
}

@Test func followsAFormatChange() {
    let converter = SampleConverter()
    #expect(!converter.convert(sine(rate: 48_000, channels: 2, frames: 4_800, from: 0)).isEmpty)
    #expect(!converter.convert(sine(rate: 24_000, channels: 1, frames: 2_400, from: 0)).isEmpty)
}

@Test func objectiveCExceptionsAreCaught() {
    #expect(ObjCExceptionRaised { NSException(name: .genericException, reason: "x", userInfo: nil).raise() } != nil)
    #expect(ObjCExceptionRaised {} == nil)
}

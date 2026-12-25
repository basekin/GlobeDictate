import Accelerate

/// 250 ms at 16 kHz.
public let silenceWindow = 4_000

/// True when no window of the recording reaches `rmsThreshold`. Unlike `isSilent` on the whole
/// clip, a few quiet words between long pauses are enough to count as speech.
public func isSilentThroughout(
    _ samples: [Float], windowSize: Int = silenceWindow, rmsThreshold: Float = 0.004
) -> Bool {
    windows(of: samples, size: windowSize).allSatisfy { isSilent(Array($0), rmsThreshold: rmsThreshold) }
}

/// RMS of the loudest window; logged to tune the threshold.
public func loudestWindowRMS(_ samples: [Float], windowSize: Int = silenceWindow) -> Float {
    windows(of: samples, size: windowSize).map { window in
        var rms: Float = 0
        window.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &rms, vDSP_Length($0.count)) }
        return rms
    }.max() ?? 0
}

private func windows(of samples: [Float], size: Int) -> [ArraySlice<Float>] {
    stride(from: 0, to: samples.count, by: size).map { samples[$0..<min($0 + size, samples.count)] }
}

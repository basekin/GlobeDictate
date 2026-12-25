import Accelerate
import Foundation

/// The frequency bands of the voice that the globe shows, low to high.
public enum VoiceBands {
    /// One value per band. Only the first `count` lanes are used, the rest stay 0.
    public typealias Values = SIMD8<Float>

    public static let count = 7
    static let lowestHz: Float = 80
    static let highestHz: Float = 7_000

    /// Lower edge of a band; `count` gives the upper edge of the last one. Evenly spaced in pitch.
    static func edge(_ band: Int) -> Float {
        lowestHz * pow(highestHz / lowestHz, Float(band) / Float(count))
    }
}

/// Measures how strongly each band of the voice sounds right now, 0...1. Keeps a little history,
/// so that blocks shorter than its window work. Allocates only in `init`.
struct BandAnalyzer {
    private static let log2Size = 10
    /// 64 ms at 16 kHz: short enough for syllables, long enough to tell low bands apart.
    private static let size = 1 << log2Size

    /// Speech is much weaker in its high bands. These decibels even that out, so that every band
    /// has sounds that light it up. From the test recordings and published speech spectra.
    static let speechTilt: [Float] = [5, 0, 0, 6, 13, 17, 18]
    /// Loudness of the strongest band, evened out: up to the first value nothing shows, as in a
    /// quiet room; from the second on it counts as speech; from the third on it is at full strength.
    /// Quiet speech into a laptop microphone peaks at about -40 to -30.
    static let roomDB: Float = -49
    static let speechDB: Float = -39
    static let loudestDB: Float = -16
    /// A band this much weaker than the strongest one stays dark, however loud the voice is.
    static let contrastDB: Float = 16

    // Read-only after creation, so all analyzers can share it; making one takes a while.
    nonisolated(unsafe) private static let transform = vDSP_create_fftsetup(vDSP_Length(log2Size), FFTRadix(kFFTRadix2))!

    private let window: [Float]
    /// First bin of each band, and the end of the last one.
    private let bins: [Int]
    /// Turns the sum over the bins of a band into the mean square of the signal in it.
    private let scale: Float
    private var history: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var power: [Float]

    init(sampleRate: Double) {
        let size = Self.size
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
        self.window = window
        bins = (0...VoiceBands.count).map { band in
            let bin = (Double(VoiceBands.edge(band)) * Double(size) / sampleRate).rounded()
            return min(max(1, Int(bin)), size / 2)
        }
        // vDSP's real transform gives twice the usual values, and only one of two equal halves.
        scale = 1 / (2 * Float(size) * vDSP.sumOfSquares(window))
        history = [Float](repeating: 0, count: size)
        windowed = history
        real = [Float](repeating: 0, count: size / 2)
        imaginary = real
        power = real
    }

    /// `samples` must be finite and not empty.
    mutating func process(_ samples: [Float]) -> VoiceBands.Values {
        remember(samples)
        measurePower()

        var levels = VoiceBands.Values(repeating: -.infinity)
        for band in 0..<VoiceBands.count {
            var sum: Float = 0
            power.withUnsafeBufferPointer {
                let bins = bins[band]..<bins[band + 1]
                vDSP_sve($0.baseAddress! + bins.lowerBound, 1, &sum, vDSP_Length(bins.count))
            }
            levels[band] = 10 * log10(max(sum * scale, 1e-12)) + Self.speechTilt[band]
        }
        let strongest = levels.max()
        // Even quiet speech gets half of the full reaction; above that, louder is still higher.
        let above = ((strongest - Self.speechDB) / (Self.loudestDB - Self.speechDB)).clampedToUnit
        let loudness = smoothstep(Self.roomDB, Self.speechDB, strongest) * (0.52 + 0.48 * above)
        var bands = VoiceBands.Values.zero
        for band in 0..<VoiceBands.count {
            bands[band] = loudness * (1 - (strongest - levels[band]) / Self.contrastDB).clampedToUnit
        }
        return bands
    }

    /// Shifts the newest samples into the history.
    private mutating func remember(_ samples: [Float]) {
        let new = min(samples.count, Self.size), kept = Self.size - new
        let bytes = MemoryLayout<Float>.stride
        history.withUnsafeMutableBufferPointer { history in
            let start = history.baseAddress!
            memmove(start, start + new, kept * bytes)
            samples.withUnsafeBufferPointer { samples in
                _ = memcpy(start + kept, samples.baseAddress! + (samples.count - new), new * bytes)
            }
        }
    }

    private mutating func measurePower() {
        vDSP_vmul(history, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        let half = vDSP_Length(Self.size / 2)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, half)
                }
                vDSP_fft_zrip(Self.transform, &split, 1, vDSP_Length(Self.log2Size), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, half)
            }
        }
    }
}

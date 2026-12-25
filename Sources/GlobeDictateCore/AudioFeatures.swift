import Accelerate
import Foundation

/// Voice features, each in 0...1, used to drive the globe visuals.
public struct AudioFeatures: Equatable, Sendable {
    /// How strongly each band of `VoiceBands` sounds, like the bars of an equaliser.
    public var bands: VoiceBands.Values
    /// Speech rate.
    public var rate: Float

    public init(bands: VoiceBands.Values = .zero, rate: Float = 0) {
        self.bands = bands
        self.rate = rate
    }
}

/// True when the RMS of `samples` is below `rmsThreshold` (or there are none).
public func isSilent(_ samples: [Float], rmsThreshold: Float = 0.01) -> Bool {
    guard !samples.isEmpty else { return true }
    var rms: Float = 0
    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
    return !(rms >= rmsThreshold)
}

/// Streaming extractor. Feed it blocks of any size (about 33 ms is typical). The bands follow
/// the sound at once, `GlobeMotion` smooths them; the rate is smoothed here.
public struct AudioFeatureExtractor {
    static let minDB: Float = -50
    static let maxDB: Float = -10
    static let rateWindowSeconds = 2.0
    static let maxPeaksPerSecond: Float = 8
    static let peakDelta: Float = 0.2
    static let minPeakLevel: Float = 0.2
    static let rateTau = 0.30

    private let sampleRate: Double
    private var analyzer: BandAnalyzer
    private var features = AudioFeatures()

    private var elapsed = 0.0
    private var peakTimes: [Double] = []
    private var rising = false
    private var envHigh: Float = 0
    private var envLow: Float = 0

    public init(sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
        analyzer = BandAnalyzer(sampleRate: sampleRate)
    }

    public mutating func process(_ samples: [Float]) -> AudioFeatures {
        guard !samples.isEmpty else { return features }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(samples.count))
        guard rms.isFinite else { return features }

        let dt = Double(samples.count) / sampleRate
        elapsed += dt
        features.bands = analyzer.process(samples)

        let db = 20 * log10(max(rms, 1e-9))
        trackEnvelopePeaks(((db - Self.minDB) / (Self.maxDB - Self.minDB)).clampedToUnit)
        let count = Float(peakTimes.count)
        let target = min(1, count / Float(Self.rateWindowSeconds) / Self.maxPeaksPerSecond)
        features.rate += (target - features.rate) * Float(1 - exp(-dt / Self.rateTau))
        return features
    }

    /// Counts peaks in the raw level envelope using a hysteresis of `peakDelta`.
    private mutating func trackEnvelopePeaks(_ level: Float) {
        if rising {
            if level > envHigh {
                envHigh = level
            } else if level < envHigh - Self.peakDelta {
                if envHigh >= Self.minPeakLevel { peakTimes.append(elapsed) }
                rising = false
                envLow = level
            }
        } else if level < envLow {
            envLow = level
        } else if level > envLow + Self.peakDelta {
            rising = true
            envHigh = level
        }
        let cutoff = elapsed - Self.rateWindowSeconds
        if let first = peakTimes.first, first < cutoff {
            peakTimes.removeAll { $0 < cutoff }
        }
    }
}

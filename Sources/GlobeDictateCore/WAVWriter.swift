import Foundation

/// Writes 16-bit PCM mono WAV files.
public enum WAVWriter {
    public static func write(samples: [Float], sampleRate: Int, to url: URL) throws {
        try data(samples: samples, sampleRate: sampleRate).write(to: url, options: .atomic)
    }

    public static func data(samples: [Float], sampleRate: Int) -> Data {
        let dataSize = UInt32(samples.count * 2)
        var d = Data(capacity: 44 + Int(dataSize))
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put32(16)
        put16(1); put16(1)                       // PCM, mono
        put32(UInt32(sampleRate)); put32(UInt32(sampleRate * 2))
        put16(2); put16(16)                      // block align, bits per sample
        d.append(contentsOf: Array("data".utf8)); put32(dataSize)
        for s in samples {
            let c: Float = s.isNaN ? 0 : max(-1, min(1, s))
            put16(UInt16(bitPattern: Int16(c * 32767)))
        }
        return d
    }
}

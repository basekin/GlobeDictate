/// Turns buffers of any size into blocks of exactly `blockSize` samples.
/// The default is 33 ms at 16 kHz, the block size `AudioFeatureExtractor` is tuned for.
public struct SampleRechunker: Sendable {
    public let blockSize: Int
    private var rest: [Float] = []

    public init(blockSize: Int = 528) {
        self.blockSize = blockSize
    }

    public mutating func append(_ samples: [Float]) -> [[Float]] {
        rest += samples
        var blocks: [[Float]] = []
        var start = 0
        while rest.count - start >= blockSize {
            blocks.append(Array(rest[start..<start + blockSize]))
            start += blockSize
        }
        rest.removeFirst(start)
        return blocks
    }
}

import Foundation
import Testing
@testable import GlobeDictateCore

private func tempURL() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("GlobeDictateTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("out.wav")
}

private func u32(_ d: Data, _ o: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(d[o + $1]) << (8 * UInt32($1)) }
}
private func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[o]) | UInt16(d[o + 1]) << 8 }
private func s16(_ d: Data, sample i: Int) -> Int16 { Int16(bitPattern: u16(d, 44 + 2 * i)) }

@Test func wavHeaderAndLength() throws {
    let url = try tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let samples = (0..<16_000).map { 0.5 * Float(sin(2 * .pi * 440 * Double($0) / 16_000)) }
    try WAVWriter.write(samples: samples, sampleRate: 16_000, to: url)
    let d = try Data(contentsOf: url)
    #expect(d.count == 44 + 32_000)
    #expect(String(decoding: d[0..<4], as: UTF8.self) == "RIFF")
    #expect(String(decoding: d[8..<12], as: UTF8.self) == "WAVE")
    #expect(String(decoding: d[12..<16], as: UTF8.self) == "fmt ")
    #expect(String(decoding: d[36..<40], as: UTF8.self) == "data")
    #expect(u32(d, 4) == 36 + 32_000)
    #expect(u16(d, 20) == 1)          // PCM
    #expect(u16(d, 22) == 1)          // mono
    #expect(u32(d, 24) == 16_000)     // sample rate
    #expect(u32(d, 28) == 32_000)     // byte rate
    #expect(u16(d, 32) == 2)          // block align
    #expect(u16(d, 34) == 16)         // bits per sample
    #expect(u32(d, 40) == 32_000)     // data size
    #expect(s16(d, sample: 0) == 0)
}

@Test func wavClipsOutOfRangeSamples() throws {
    let url = try tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try WAVWriter.write(samples: [2.0, -2.0, 1.0, -1.0, 0.5, .nan, .infinity], sampleRate: 16_000, to: url)
    let d = try Data(contentsOf: url)
    #expect(d.count == 44 + 14)
    #expect(s16(d, sample: 0) == 32767)
    #expect(s16(d, sample: 1) == -32767)
    #expect(s16(d, sample: 2) == 32767)
    #expect(s16(d, sample: 3) == -32767)
    #expect(s16(d, sample: 4) == 16383)
    #expect(s16(d, sample: 5) == 0)
    #expect(s16(d, sample: 6) == 32767)
}

@Test func wavEmptyInputWritesHeaderOnly() throws {
    let url = try tempURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try WAVWriter.write(samples: [], sampleRate: 16_000, to: url)
    #expect(try Data(contentsOf: url).count == 44)
}

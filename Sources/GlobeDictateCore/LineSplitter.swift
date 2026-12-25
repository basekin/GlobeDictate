import Foundation

/// Reassembles newline-terminated UTF-8 lines from arbitrarily cut reads. Empty lines are dropped.
public struct LineSplitter: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        buffer.append(data)
        guard let lastNewline = buffer.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        let complete = buffer[..<lastNewline]
        let lines = complete.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self) }
        buffer = Data(buffer[buffer.index(after: lastNewline)...])
        return lines
    }
}

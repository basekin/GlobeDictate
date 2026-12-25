import Testing
@testable import GlobeDictateCore

@Test func rechunkerEmitsFixedBlocksInOrder() {
    var r = SampleRechunker(blockSize: 528)
    let input = (0..<2000).map(Float.init)
    var blocks: [[Float]] = []
    for start in stride(from: 0, to: input.count, by: 170) {
        blocks += r.append(Array(input[start..<min(start + 170, input.count)]))
    }
    #expect(blocks.count == 3)
    #expect(blocks.allSatisfy { $0.count == 528 })
    #expect(blocks.flatMap { $0 } == Array(input[..<1584]))
}

@Test func rechunkerSplitsOneLargeBuffer() {
    var r = SampleRechunker(blockSize: 4)
    #expect(r.append([1, 2, 3, 4, 5, 6, 7, 8, 9]) == [[1, 2, 3, 4], [5, 6, 7, 8]])
    #expect(r.append([10, 11, 12]) == [[9, 10, 11, 12]])
}

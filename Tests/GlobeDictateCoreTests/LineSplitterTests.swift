import Foundation
import Testing
@testable import GlobeDictateCore

@Test func splitterJoinsPartialLinesAndSplitsSeveral() {
    var s = LineSplitter()
    #expect(s.append(Data("{\"rea".utf8)) == [])
    #expect(s.append(Data("dy\":true}\n{\"id\":1}\n{\"id".utf8)) == ["{\"ready\":true}", "{\"id\":1}"])
    #expect(s.append(Data("\":2}\n".utf8)) == ["{\"id\":2}"])
}

@Test func splitterKeepsCharactersCutBetweenReads() {
    let bytes = Data("günaydın ş\n".utf8)
    var s = LineSplitter()
    var lines: [String] = []
    for byte in bytes { lines += s.append(Data([byte])) }
    #expect(lines == ["günaydın ş"])
}

@Test func splitterSkipsEmptyLines() {
    var s = LineSplitter()
    #expect(s.append(Data("\n\na\n\n".utf8)) == ["a"])
}

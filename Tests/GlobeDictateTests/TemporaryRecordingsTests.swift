import Foundation
import Testing
@testable import GlobeDictate

@Test func failedWriteLeavesNoFile() throws {
    struct DiskFull: Error {}
    var url: URL?
    #expect(throws: DiskFull.self) {
        try TemporaryRecordings.write([0]) { _, _, target in
            url = target
            try Data([1]).write(to: target)
            throw DiskFull()
        }
    }
    #expect(!FileManager.default.fileExists(atPath: try #require(url).path))
}

import Testing
@testable import GlobeDictateCore

@Suite struct ResumedDownloadTests {
    private func answer(
        _ status: Int, _ range: String? = nil, length: Int64? = nil, have: Int64
    ) -> ResumedDownload {
        ResumedDownload(status: status, contentRange: range, contentLength: length, have: have, size: 100)
    }

    @Test func wholeFile() {
        #expect(answer(200, have: 0) == .write(at: 0))
        #expect(ResumedDownload.range(have: 0) == nil)
    }

    @Test func anotherLengthIsNotOurFile() {
        #expect(answer(200, length: 100, have: 40) == .write(at: 0))
        #expect(answer(200, length: 99, have: 40) == .notOurFile)
        #expect(answer(200, length: 5_000, have: 0) == .notOurFile)
        // Of a partial answer, the length is only that of the rest.
        #expect(answer(206, "bytes 40-99/100", length: 60, have: 40) == .write(at: 40))
    }

    @Test func continuesWhereItStopped() {
        #expect(ResumedDownload.range(have: 40) == "bytes=40-")
        #expect(answer(206, "bytes 40-99/100", have: 40) == .write(at: 40))
    }

    @Test func serverWithoutRangesSendsEverythingAgain() {
        #expect(answer(200, have: 40) == .write(at: 0))
    }

    @Test func partThatDoesNotFitIsDropped() {
        #expect(answer(206, "bytes 30-99/100", have: 40) == .startOver)
        #expect(answer(206, "bytes 40-199/200", have: 40) == .startOver)
        #expect(answer(206, nil, have: 40) == .startOver)
        #expect(answer(416, "bytes */30", have: 40) == .startOver)
    }

    @Test func neverStartsOverTwice() {
        #expect(answer(416, have: 0) == .refused(status: 416))
        #expect(answer(206, "bytes 5-99/100", have: 0) == .refused(status: 206))
    }

    @Test func errors() {
        #expect(answer(404, have: 0) == .refused(status: 404))
        #expect(answer(503, have: 40) == .refused(status: 503))
    }

    @Test func diskSpaceKeepsAReserve() {
        #expect(DiskSpace.shortage(needed: 100, available: DiskSpace.reserve + 100) == 0)
        #expect(DiskSpace.shortage(needed: 100, available: DiskSpace.reserve + 99) == 1)
        #expect(DiskSpace.shortage(needed: 1_600_000_000, available: 0) == 2_100_000_000)
    }
}

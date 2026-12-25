import AppKit
import GlobeDictateCore
import Testing
@testable import GlobeDictate

/// Real event taps, but only for tablet events: the user's keys never pass through them.
@Suite(.serialized)
struct ShortcutTapTests {
    private let tablet = CGEventMask(1) << CGEventType.tabletProximity.rawValue

    /// The taps of this process, as the system lists them.
    private func tapCount() -> Int {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return 0 }
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count) + 8)
        guard CGGetEventTapList(UInt32(taps.count), &taps, &count) == .success else { return -1 }
        return taps.prefix(Int(count)).filter { $0.tappingProcess == getpid() }.count
    }

    private func makeTap() -> ShortcutTap { ShortcutTap(ShortcutFilter(code: 46, modifiers: .fn)) }

    @Test func thereIsOneTapAfterStartAndNoneAfterStop() async throws {
        let before = tapCount()
        for _ in 0..<3 {
            let tap = makeTap()
            guard tap.start(mask: tablet) else {
                Issue.record("this process may not create event taps")
                return
            }
            let running = tapCount()
            tap.stop()
            #expect(running == before + 1)
            #expect(tapCount() == before)
        }
    }

    @Test func noTapIsLeftWithoutARunLoopSource() {
        let before = tapCount()
        #expect(!makeTap().start(mask: tablet, makeSource: { _ in nil }))
        #expect(tapCount() == before)
    }
}

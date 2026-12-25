import Testing
@testable import GlobeDictateCore

@Test func modifierReleaseIsReportedOnceAndKeyStaysGuarded() {
    var t = HotkeyPressTracker(pressedAt: 0)
    #expect(t.poll(modifiersDown: true, keyDown: true, at: 0.03) == [.tick(at: 0.03)])
    #expect(t.poll(modifiersDown: false, keyDown: true, at: 0.06)
        == [.modifierReleased(at: 0.06), .tick(at: 0.06)])
    #expect(t.poll(modifiersDown: false, keyDown: true, at: 0.09) == [.tick(at: 0.09)])
    #expect(!t.isOver)
    #expect(t.poll(modifiersDown: false, keyDown: false, at: 0.12) == [.released(at: 0.12)])
    #expect(t.isOver)
}

@Test func blindPollingNeverEndsTheRecording() {
    // Under Secure Keyboard Entry the key state may read as "nothing is down".
    var t = HotkeyPressTracker(pressedAt: 0)
    #expect(t.poll(modifiersDown: false, keyDown: false, at: 0.03) == [.tick(at: 0.03)])
    #expect(!t.isOver)
    #expect(t.poll(modifiersDown: false, keyDown: false, at: 60) == [.tick(at: 60)])
    t.hotkeyReleased()
    #expect(t.poll(modifiersDown: false, keyDown: false, at: 60.03) == [.released(at: 60.03)])
    #expect(t.isOver)
}

@Test func releaseEventWhileKeyIsDownKeepsGuard() {
    var t = HotkeyPressTracker(pressedAt: 0)
    _ = t.poll(modifiersDown: true, keyDown: true, at: 0.03)
    t.hotkeyReleased()
    _ = t.poll(modifiersDown: false, keyDown: true, at: 0.06)
    #expect(!t.isOver)
}

@Test func trackingIsBoundedEvenIfTheKeyLooksStuck() {
    var t = HotkeyPressTracker(pressedAt: 10, limit: 125)
    _ = t.poll(modifiersDown: true, keyDown: true, at: 134)
    #expect(!t.isOver)
    _ = t.poll(modifiersDown: true, keyDown: true, at: 135)
    #expect(t.isOver)
}

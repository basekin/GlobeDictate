import Testing
@testable import GlobeDictateCore

@Test func pressThenReleaseFinishes() {
    var m = HotkeyStateMachine()
    #expect(m.handle(.pressed(at: 0)) == .start)
    #expect(m.handle(.released(at: 1.0)) == .finish)
}

@Test func shortPressCancels() {
    var m = HotkeyStateMachine()
    _ = m.handle(.pressed(at: 0))
    #expect(m.handle(.released(at: 0.29)) == .cancel)
}

@Test func modifierReleaseFirstFinishes() {
    var m = HotkeyStateMachine()
    _ = m.handle(.pressed(at: 0))
    #expect(m.handle(.modifierReleased(at: 2)) == .finish)
    #expect(m.handle(.released(at: 2.1)) == nil)
}

@Test func repeatedPressWhileActiveIgnored() {
    var m = HotkeyStateMachine()
    _ = m.handle(.pressed(at: 0))
    #expect(m.handle(.pressed(at: 0.5)) == nil)
}

@Test func maxDurationAutoFinishes() {
    var m = HotkeyStateMachine()
    _ = m.handle(.pressed(at: 0))
    #expect(m.handle(.tick(at: 119)) == nil)
    #expect(m.handle(.tick(at: 120)) == .finish)
    #expect(m.handle(.released(at: 121)) == nil)
}

@Test func releaseWithoutPressIgnored() {
    var m = HotkeyStateMachine()
    #expect(m.handle(.released(at: 1)) == nil)
}

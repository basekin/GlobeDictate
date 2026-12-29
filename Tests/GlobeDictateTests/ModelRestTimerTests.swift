import Foundation
import Testing
@testable import GlobeDictate

/// With a clock that is moved by hand; `check` is what the real timer calls.
@MainActor
@Suite struct ModelRestTimerTests {
    @MainActor private final class World {
        var now = ContinuousClock.now
        var seconds: TimeInterval? = 900
        var isBusy = false
        var rests = 0
        private(set) lazy var timer = ModelRestTimer(.init(
            seconds: { self.seconds }, isBusy: { self.isBusy }, rest: { self.rests += 1 }, now: { self.now }
        ))

        /// A model that is just loaded.
        init() { timer.update(isIdle: true) }

        func pass(_ seconds: TimeInterval) {
            now += .seconds(seconds)
            timer.check()
        }
    }

    @Test func restsOnceAfterTheTimeWithoutADictation() {
        let world = World()
        world.pass(899)
        #expect(world.rests == 0)
        world.pass(2)
        #expect(world.rests == 1)
        world.timer.update(isIdle: false)
        world.pass(5000)
        #expect(world.rests == 1)
    }

    @Test func aDictationStartsTheTimeAnew() {
        let world = World()
        world.pass(800)
        world.timer.update(isIdle: false)
        world.pass(200)
        #expect(world.rests == 0)  // it is under way
        world.timer.used()
        world.timer.update(isIdle: true)
        world.pass(890)
        #expect(world.rests == 0)
        world.pass(20)
        #expect(world.rests == 1)
    }

    @Test func aShortTapGivesNoMoreThanAMinute() {
        let world = World()
        world.pass(890)
        world.timer.update(isIdle: false)
        world.timer.update(isIdle: true)
        world.pass(50)
        #expect(world.rests == 0)
        world.pass(11)
        #expect(world.rests == 1)
        // The same for one that brought the model back.
        world.timer.update(isIdle: false)
        world.pass(3)
        world.timer.update(isIdle: true)
        world.pass(59)
        #expect(world.rests == 1)
        world.pass(2)
        #expect(world.rests == 2)
    }

    @Test func aShortTapEarlyInTheTimeChangesNothing() {
        let world = World()
        world.pass(100)
        world.timer.update(isIdle: false)
        world.timer.update(isIdle: true)
        world.pass(799)
        #expect(world.rests == 0)
        world.pass(2)
        #expect(world.rests == 1)
    }

    @Test func aChangedSettingCountsAtOnce() {
        let world = World()
        world.seconds = nil
        world.pass(100_000)
        #expect(world.rests == 0)
        world.seconds = 3600
        world.timer.check()
        #expect(world.rests == 1)
    }

    @Test func waitsWhileSomethingStillGoesOn() {
        let world = World()
        world.isBusy = true
        world.pass(1000)
        #expect(world.rests == 0)
        world.isBusy = false
        world.pass(60)
        #expect(world.rests == 1)
    }

    @Test func aChangeOfTheSettingsIsNoticed() async {
        let world = World()
        world.now += .seconds(1000)
        // What a change of any setting posts; the user's settings are left alone.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        #expect(await eventually { world.rests == 1 })
    }

    /// The timer itself, with a time that has all but passed.
    @Test func comesBackByItself() async {
        let world = World()
        world.now += .seconds(899.8)
        world.timer.check()
        world.now += .seconds(1)
        #expect(await eventually { world.rests == 1 })
    }
}

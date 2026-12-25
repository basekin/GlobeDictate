import Foundation
import Testing
@testable import GlobeDictateCore

/// Feeds events in order and returns the actions of each.
private func run(_ machine: inout HotkeyStateMachine, _ events: HotkeyEvent...) -> [[HotkeyAction]] {
    events.map { machine.handle($0) }
}

private func run(_ events: HotkeyEvent...) -> [[HotkeyAction]] {
    var machine = HotkeyStateMachine()
    return events.map { machine.handle($0) }
}

struct PushToTalkTests {
    @Test func holdFinishesOnReleaseWithoutWaiting() {
        #expect(run(.pressed(at: 0), .tick(at: 0.5), .released(at: 1), .tick(at: 1.03)) == [[.start], [], [.finish], []])
    }

    @Test func holdOfExactlyTheMinimumFinishes() {
        #expect(run(.pressed(at: 0), .released(at: 0.3)) == [[.start], [.finish]])
        #expect(run(.pressed(at: 0), .released(at: 0.3.nextDown)) == [[.start], []])
    }

    @Test func modifierReleasedFirstFinishesOnce() {
        #expect(run(.pressed(at: 0), .modifierReleased(at: 2), .released(at: 2.1)) == [[.start], [.finish], []])
        #expect(run(.pressed(at: 0), .released(at: 2), .modifierReleased(at: 2.1)) == [[.start], [.finish], []])
    }

    /// The key is still held, so the user is there: an ordinary finish.
    @Test func finishesByItselfAfterTwoMinutes() {
        #expect(run(.pressed(at: 0), .tick(at: 119.99), .tick(at: 120), .released(at: 121)) == [[.start], [], [.finish], []])
    }

    @Test func pressWhileHoldingIsIgnored() {
        #expect(run(.pressed(at: 0), .pressed(at: 0.5), .released(at: 1)) == [[.start], [], [.finish]])
    }

    @Test func eventsWithoutAPressAreIgnored() {
        #expect(run(.released(at: 1), .modifierReleased(at: 1), .tick(at: 400)) == [[], [], []])
    }
}

struct DoublePressTests {
    @Test func singleShortPressIsCancelledOnlyAfterTheWait() {
        #expect(run(.pressed(at: 0), .released(at: 0), .tick(at: 0.35), .tick(at: 0.35.nextUp), .tick(at: 1))
            == [[.start], [], [], [.cancel], []])
    }

    @Test func secondPressInTimeGoesHandsFree() {
        // The recording of the first press goes on: neither a cancel nor a second start.
        #expect(run(.pressed(at: 0), .released(at: 0), .pressed(at: 0.35)) == [[.start], [], [.goHandsFree]])
        #expect(run(.pressed(at: 10), .released(at: 10.29), .tick(at: 10.5), .pressed(at: 10.6)) == [[.start], [], [], [.goHandsFree]])
    }

    @Test func secondPressTooLateStartsAnew() {
        #expect(run(.pressed(at: 0), .released(at: 0), .pressed(at: 0.35.nextUp), .released(at: 2))
            == [[.start], [], [.cancel, .start], [.finish]])
    }

    @Test func pressAfterALongHoldIsNoSecondPress() {
        #expect(run(.pressed(at: 0), .released(at: 0.3), .pressed(at: 0.4), .released(at: 1)) == [[.start], [.finish], [.start], [.finish]])
    }

    /// fn and the key are pressed and released twice, in every order.
    @Test func theWaitBeginsWithTheFirstRelease() {
        #expect(run(.pressed(at: 0), .modifierReleased(at: 0.125), .released(at: 0.25), .pressed(at: 0.475), .released(at: 0.5))
            == [[.start], [], [], [.goHandsFree], []])
        #expect(run(.pressed(at: 0), .modifierReleased(at: 0.125), .released(at: 0.25), .pressed(at: 0.48))
            == [[.start], [], [], [.cancel, .start]])
        #expect(run(.pressed(at: 0), .released(at: 0.125), .modifierReleased(at: 0.25), .pressed(at: 0.475))
            == [[.start], [], [], [.goHandsFree]])
    }

    @Test func releasesMeanNothingHandsFreeAndTheThirdPressFinishes() {
        var machine = HotkeyStateMachine()
        #expect(run(&machine, .pressed(at: 0), .released(at: 0.1), .pressed(at: 0.2)) == [[.start], [], [.goHandsFree]])
        #expect(machine.isHandsFree && machine.isActive)
        #expect(run(&machine, .released(at: 0.3), .modifierReleased(at: 0.4), .tick(at: 1)) == [[], [], []])
        #expect(run(&machine, .pressed(at: 60)) == [[.finish]])
        #expect(!machine.isActive)
        #expect(run(&machine, .tick(at: 60.1), .released(at: 60.5), .modifierReleased(at: 60.6)) == [[], [], []])
        #expect(run(&machine, .pressed(at: 61)) == [[.start]])
    }

    @Test func secondPressMayBeHeldAndReleasedInAnyOrder() {
        #expect(run(.pressed(at: 0), .released(at: 0.1), .pressed(at: 0.2), .tick(at: 5), .modifierReleased(at: 6), .released(at: 7), .pressed(at: 8))
            == [[.start], [], [.goHandsFree], [], [], [], [.finish]])
    }

    @Test func threeQuickPressesStartAndFinish() {
        #expect(run(.pressed(at: 0), .released(at: 0.05), .pressed(at: 0.1), .released(at: 0.15), .pressed(at: 0.2), .released(at: 0.25))
            == [[.start], [], [.goHandsFree], [], [.finish], []])
    }

    @Test func finishesByItselfAfterFiveMinutes() {
        #expect(run(.pressed(at: 0), .released(at: 0.1), .pressed(at: 0.2), .tick(at: 120), .tick(at: 299.99), .tick(at: 300), .tick(at: 301))
            == [[.start], [], [.goHandsFree], [], [], [.finishUnattended], []])
    }

    @Test func onlyAShortPressIsUndecided() {
        var machine = HotkeyStateMachine()
        _ = machine.handle(.pressed(at: 0))
        #expect(!machine.isUndecided)
        _ = machine.handle(.released(at: 0.1))
        #expect(machine.isUndecided && machine.isActive)
        _ = machine.handle(.pressed(at: 0.2))
        #expect(!machine.isUndecided)
    }

    @Test func stoppingKeepsWhatWasSaidButNotAShortPress() {
        var machine = HotkeyStateMachine()
        #expect(machine.stop() == [])
        _ = machine.handle(.pressed(at: 0))
        #expect(machine.stop() == [.finishUnattended])
        #expect(machine.handle(.released(at: 1)) == [])
        _ = run(&machine, .pressed(at: 2), .released(at: 2.1))
        #expect(machine.stop() == [.cancel])
        _ = run(&machine, .pressed(at: 3), .released(at: 3.1), .pressed(at: 3.2))
        #expect(machine.stop() == [.finishUnattended])
        _ = machine.handle(.pressed(at: 4))
        machine.reset()
        #expect(machine.handle(.released(at: 5)) == [])
    }
}

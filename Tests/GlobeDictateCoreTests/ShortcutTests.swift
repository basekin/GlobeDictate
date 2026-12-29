import CoreGraphics
import Foundation
import Testing
@testable import GlobeDictateCore

private let english = Locale(identifier: "en"), turkish = Locale(identifier: "tr")

private func shortcut(_ modifiers: Shortcut.Modifiers, _ code: UInt32 = 46, _ character: String? = "m") -> Shortcut {
    Shortcut(character: character, code: code, modifiers: modifiers)
}

struct ShortcutTests {
    @Test func namesAreWhatTheKeysShow() {
        #expect(Shortcut.standard.name(locale: english) == "fn+M")
        #expect(shortcut([.option, .control]).name(locale: english) == "⌃⌥M")
        #expect(shortcut([.command, .shift, .fn]).name(locale: english) == "fn+⇧⌘M")
        #expect(shortcut([], 96, nil).name(locale: english) == "F5")
        #expect(shortcut(.command, 124, nil).name(locale: english) == "⌘→")
        #expect(shortcut(.option, 49, nil).name(locale: english) == "⌥Space")
        #expect(shortcut(.option, 34, "i").name(locale: turkish) == "⌥\u{130}")
        #expect(shortcut(.option, 27, "ß").name(locale: english) == "⌥ß")
        #expect(shortcut(.option, 110, nil).name(locale: english) == "⌥#110")
    }

    @Test func whatIsAllowed() {
        for modifier in [Shortcut.Modifiers.fn, .control, .option] {
            #expect(shortcut(modifier).isAllowed)
            #expect(shortcut([modifier, .shift]).isAllowed)
            #expect(shortcut([modifier, .command]).isAllowed)
        }
        #expect(!shortcut([]).isAllowed)
        #expect(!shortcut(.shift).isAllowed)
        #expect(!shortcut(.command).isAllowed)
        #expect(!shortcut([.command, .shift]).isAllowed)
        #expect(shortcut([], 96, nil).isAllowed)
        #expect(!shortcut([], 124, nil).isAllowed)
        #expect(!shortcut(.fn, 200).isAllowed)
    }

    @Test func fnSaysNothingForKeysThatAlwaysHaveIt() {
        let flags: CGEventFlags = [.maskSecondaryFn, .maskControl, .maskAlphaShift]
        #expect(Shortcut.Modifiers(flags) == [.fn, .control])
        #expect(Shortcut.Modifiers(flags, with: 46) == [.fn, .control])
        for code: UInt32 in [96, 122, 123, 126, 115, 121, 117] { #expect(Shortcut.Modifiers(flags, with: code) == .control) }
        #expect(Shortcut.Modifiers([.fn, .command]).flags == [.maskSecondaryFn, .maskCommand])
    }

    @Test func smallerCombinations() {
        #expect(Set(Shortcut.Modifiers([.control, .option]).properSubsets) == [[], .control, .option])
        #expect(Shortcut.Modifiers([.control, .option, .command]).properSubsets.count == 7)
        #expect(Shortcut.Modifiers([]).properSubsets.isEmpty)
    }

    @Test func survivesBeingStored() {
        for one in [Shortcut.standard, shortcut([.control, .shift], 49, nil), shortcut([], 96, nil)] {
            #expect(Shortcut(stored: one.stored) == one)
        }
        for bad in ["", "{}", "null", shortcut([]).stored, shortcut(.init(rawValue: -1)).stored, shortcut(.init(rawValue: 1 << 40)).stored] {
            #expect(Shortcut(stored: bad) == nil)
        }
    }
}

/// The shortcut is fn+M in all of these.
struct ShortcutFilterTests {
    private var filter = ShortcutFilter(code: 46, modifiers: .fn)
    private let fn = CGEventFlags.maskSecondaryFn
    private typealias Verdict = ShortcutFilter.Verdict

    private mutating func down(_ code: UInt32, _ flags: CGEventFlags = [], isRepeat: Bool = false) -> Verdict {
        filter.handle(.keyDown, code: code, flags: flags, isRepeat: isRepeat)
    }
    private mutating func up(_ code: UInt32, _ flags: CGEventFlags = []) -> Verdict {
        filter.handle(.keyUp, code: code, flags: flags, isRepeat: false)
    }
    private mutating func modifiers(_ flags: CGEventFlags) -> Verdict {
        filter.handle(.modifiers, code: 63, flags: flags, isRepeat: false)
    }

    private let passed = Verdict(), swallowed = Verdict(isSwallowed: true)

    @Test mutating func swallowsTheKeyItsRepeatsAndItsRelease() {
        #expect(modifiers(fn) == passed)
        #expect(down(46, fn) == Verdict(isSwallowed: true, event: .pressed))
        #expect(filter.isHeld)
        #expect(down(46, fn, isRepeat: true) == swallowed)
        #expect(up(46, fn) == Verdict(isSwallowed: true, event: .released))
        #expect(!filter.isHeld)
        #expect(modifiers([]) == passed)
        #expect(filter.otherKeyPresses == 0)
    }

    @Test mutating func noStrayLetterWhenFnIsReleasedFirst() {
        _ = down(46, fn)
        #expect(modifiers([]) == Verdict(event: .modifierReleased))
        #expect(down(46, isRepeat: true) == swallowed)
        #expect(up(46) == Verdict(isSwallowed: true, event: .released))
        #expect(down(46) == passed)
        #expect(up(46) == passed)
        #expect(filter.otherKeyPresses == 1)
    }

    @Test mutating func modifierIsReportedOnceForEachRelease() {
        _ = down(46, fn)
        #expect(modifiers([fn, .maskShift]) == passed)
        #expect(modifiers(.maskShift) == Verdict(event: .modifierReleased))
        #expect(modifiers([]) == passed)
        #expect(modifiers(fn) == passed)
        #expect(modifiers([]) == Verdict(event: .modifierReleased))
    }

    @Test mutating func everythingElsePasses() {
        #expect(down(46) == passed)
        #expect(down(46, .maskCommand) == passed)
        #expect(down(46, [fn, .maskShift]) == passed)
        #expect(down(0, fn) == passed)
        #expect(down(123, fn) == passed)
        #expect(up(0, fn) == passed)
        #expect(filter.otherKeyPresses == 5)
    }

    /// M was typed and still repeats when fn is added: that is no press.
    @Test mutating func repeatsNeverStart() {
        _ = down(46)
        #expect(down(46, fn, isRepeat: true) == passed)
        #expect(up(46, fn) == passed)
    }

    @Test mutating func otherKeysPassWhileTheShortcutIsHeld() {
        _ = down(46, fn)
        #expect(down(0, fn) == passed)
        #expect(filter.otherKeyPresses == 1)
        #expect(up(0, fn) == passed)
        #expect(filter.isHeld)
    }

    @Test mutating func missedReleaseDoesNotSwallowTheNextLetter() {
        _ = down(46, fn)
        filter.eventsWereMissed()
        #expect(!filter.isHeld)
        #expect(down(46) == passed)
        #expect(up(46) == passed)
        // Nor does it hide the next press.
        _ = down(46, fn)
        #expect(down(46, fn) == Verdict(isSwallowed: true, event: .pressed))
    }

    /// What the user typed meanwhile is unknown, and live typing must not delete it.
    @Test mutating func missedEventsCountAsTyping() {
        filter.eventsWereMissed()
        #expect(filter.otherKeyPresses == 1)
        filter.keysWereHidden()
        #expect(filter.otherKeyPresses == 2)
    }

    @Test mutating func globeKeyIsNoTyping() {
        #expect(down(179) == passed)
        #expect(up(179) == passed)
        #expect(filter.otherKeyPresses == 0)
    }

    @Test mutating func repeatShowsThatItIsStillHeld() {
        _ = down(46, fn)
        filter.eventsWereMissed()
        #expect(down(46, fn, isRepeat: true) == swallowed)
        #expect(filter.isHeld)
    }

    @Test mutating func whileChoosingTheShortcutOnlyKeysWithFnAreTaken() {
        filter.isCapturing = true
        #expect(down(46, fn) == Verdict(isSwallowed: true, event: .captured(code: 46, modifiers: .fn)))
        #expect(down(46, fn, isRepeat: true) == swallowed)
        #expect(up(46, fn) == swallowed)
        #expect(down(0, .maskCommand) == passed)
        #expect(down(96, fn) == passed)  // F5, not fn+F5
        #expect(down(40, [fn, .maskShift]) == Verdict(isSwallowed: true, event: .captured(code: 40, modifiers: [.fn, .shift])))
        // The chosen key is still down when the choice is made.
        filter.isCapturing = false
        filter.watch(.init(code: 40, modifiers: [.fn, .shift]))
        #expect(down(40, fn, isRepeat: true) == swallowed)
        #expect(up(40).isSwallowed)
        #expect(down(40, [fn, .maskShift]).event == .pressed)
    }

    // MARK: Extra shortcuts

    private let v = ShortcutFilter.Key(code: 9, modifiers: .fn)
    private let controlM = ShortcutFilter.Key(code: 46, modifiers: [.fn, .control])
    private var fnControl: CGEventFlags { [fn, .maskControl] }

    private mutating func watchExtras(_ main: ShortcutFilter.Key? = .init(code: 46, modifiers: .fn)) {
        filter.watch(main, extras: [(.typeWaitingText, v), (.trialMode, controlM)])
    }

    @Test mutating func extraIsReportedOnceAndSwallowedToTheEnd() {
        watchExtras()
        #expect(down(9, fn) == Verdict(isSwallowed: true, event: .extra(.typeWaitingText)))
        #expect(filter.isSwallowed(9) && !filter.isHeld)
        #expect(down(9, fn, isRepeat: true) == swallowed)
        #expect(modifiers([]) == passed)
        #expect(down(9, isRepeat: true) == swallowed)
        #expect(up(9) == swallowed)
        #expect(!filter.isSwallowed(9))
        #expect(filter.otherKeyPresses == 0)
        #expect(down(9) == passed)
        #expect(up(9) == passed)
        #expect(down(9, .maskCommand) == passed)
        #expect(down(9, [fn, .maskShift]) == passed)
    }

    @Test mutating func extraThatIsNotWatchedGoesToTheApp() {
        #expect(down(9, fn) == passed)
        #expect(up(9, fn) == passed)
        #expect(filter.otherKeyPresses == 1)
        // Watched only once it is held: it was the app's from the start.
        _ = down(9, fn)
        watchExtras()
        #expect(down(9, fn, isRepeat: true) == passed)
        #expect(up(9, fn) == passed)
    }

    /// The waiting text is typed at once, and nothing waits any more while the key is still down.
    @Test mutating func extraSwitchedOffWhileHeldLeavesNoStrayLetter() {
        watchExtras()
        _ = down(9, fn)
        filter.watch(.init(code: 46, modifiers: .fn))
        #expect(down(9, isRepeat: true) == swallowed)
        #expect(up(9) == swallowed)
        #expect(down(9, fn) == passed)
    }

    @Test mutating func controlAddedWhileDictatingIsNotTheTrialMode() {
        watchExtras()
        #expect(down(46, fn).event == .pressed)
        #expect(modifiers(fnControl) == passed)
        #expect(down(46, fnControl, isRepeat: true) == swallowed)
        #expect(filter.isHeld)
        #expect(modifiers(fn) == passed)
        #expect(down(46, fn, isRepeat: true) == swallowed)
        #expect(up(46, fnControl) == Verdict(isSwallowed: true, event: .released))
    }

    @Test mutating func controlReleasedFirstDoesNotStartADictation() {
        watchExtras()
        #expect(down(46, fnControl) == Verdict(isSwallowed: true, event: .extra(.trialMode)))
        #expect(!filter.isHeld)
        #expect(modifiers(fn) == passed)
        #expect(down(46, fn, isRepeat: true) == swallowed)
        #expect(modifiers([]) == passed)
        #expect(up(46) == swallowed)
        #expect(down(46, fn).event == .pressed)
        #expect(up(46, fn).event == .released)
    }

    @Test mutating func extraDuringADictationDoesNotLoseTheRelease() {
        watchExtras()
        _ = down(46, fn)
        #expect(down(9, fn).event == .extra(.typeWaitingText))
        #expect(filter.isHeld)
        #expect(up(9, fn) == swallowed)
        #expect(up(46, fn) == Verdict(isSwallowed: true, event: .released))
    }

    @Test mutating func dictationWinsOverAnExtra() {
        watchExtras(v)
        #expect(down(9, fn).event == .pressed)
        #expect(up(9, fn).event == .released)
        watchExtras(controlM)
        #expect(down(46, fnControl).event == .pressed)
        #expect(up(46, fnControl).event == .released)
    }

    /// The shortcut for dictation has no fn and is registered with the system.
    @Test mutating func extrasWorkWithoutAMainKey() {
        filter = ShortcutFilter()
        #expect(!filter.isHeld)
        watchExtras(nil)
        #expect(!filter.isHeld)
        #expect(down(46, fn) == passed)
        #expect(up(46, fn) == passed)
        #expect(modifiers(fnControl) == passed)
        #expect(down(46, fnControl).event == .extra(.trialMode))
        #expect(modifiers([]) == passed)
        #expect(up(46) == swallowed)
        #expect(!filter.isHeld)
    }

    @Test mutating func missedReleaseOfAnExtraDoesNotSwallowTheNextLetter() {
        watchExtras()
        _ = down(9, fn)
        filter.eventsWereMissed()
        #expect(down(9) == passed)
        #expect(up(9) == passed)
    }

    @Test mutating func whileChoosingTheShortcutExtrasAreKeysToChoose() {
        watchExtras()
        filter.isCapturing = true
        #expect(down(9, fn).event == .captured(code: 9, modifiers: .fn))
        #expect(up(9, fn) == swallowed)
        #expect(down(46, fnControl).event == .captured(code: 46, modifiers: [.fn, .control]))
        #expect(up(46, fnControl) == swallowed)
    }

    @Test func extrasNeedTheTapAndDifferFromTheStandard() {
        #expect(ExtraShortcut.typeWaitingText.shortcut.name(locale: english) == "fn+V")
        #expect(ExtraShortcut.trialMode.shortcut.name(locale: english) == "fn+⌃M")
        for extra in ExtraShortcut.allCases {
            #expect(extra.shortcut.needsEventTap && extra.shortcut.isAllowed && extra.shortcut != .standard)
        }
    }
}

/// The tap's view of the keys, put through the state machine as the app does.
@Test func heldDoublePressWithRepeatsStaysHandsFree() {
    var filter = ShortcutFilter(code: 46, modifiers: .fn)
    var machine = HotkeyStateMachine()
    func send(_ kind: ShortcutFilter.Kind, _ flags: CGEventFlags = .maskSecondaryFn, isRepeat: Bool = false, at time: Double) -> [HotkeyAction] {
        switch filter.handle(kind, code: 46, flags: flags, isRepeat: isRepeat).event {
        case .pressed: machine.handle(.pressed(at: time))
        case .released: machine.handle(.released(at: time))
        case .modifierReleased: machine.handle(.modifierReleased(at: time))
        default: []
        }
    }
    #expect(send(.keyDown, at: 0) == [.start])
    #expect(send(.keyUp, at: 0.1) == [])
    #expect(send(.keyDown, at: 0.2) == [.goHandsFree])
    for index in 0..<50 { #expect(send(.keyDown, isRepeat: true, at: 0.7 + Double(index) / 30) == []) }
    #expect(send(.modifiers, [], at: 3) == [])
    #expect(send(.keyDown, [], isRepeat: true, at: 3.1) == [])
    #expect(send(.keyUp, [], at: 3.2) == [])
    #expect(machine.isHandsFree)
    #expect(send(.keyDown, at: 9) == [.finish])
    #expect(send(.keyDown, isRepeat: true, at: 9.5) == [])
    #expect(send(.keyUp, at: 9.6) == [])
}

import Testing
@testable import GlobeDictateCore

private func apply(_ edit: TextEdit, to plan: inout LiveTypingPlan) {
    for _ in 0..<edit.deletions { plan.didDelete() }
    plan.didType(edit.insertion)
}

private func plan(typed: String) -> LiveTypingPlan {
    var plan = LiveTypingPlan()
    plan.didType(typed)
    return plan
}

@Test(arguments: [
    ("", "merhaba", 0, "merhaba"),
    ("kontrol edelim", "kontrol et, sonra", 5, "t, sonra"),
    ("Hello", "Merhaba", 5, "Merhaba"),
    ("bir iki", "bir", 4, ""),
    ("aynı", "aynı", 0, ""),
    ("ışık", "işık", 4, "işık"),
    ("dağ", "dag", 1, "g"),
    ("cafe\u{301} x", "caf\u{e9} y", 1, "y"),  // é in both forms is the same letter
    ("ok 👨‍👩‍👧", "ok 👨‍👩‍👦", 1, "👨‍👩‍👦"),
    ("ok 👍🏽!", "ok 👍!", 2, "👍!"),
    ("🇹🇷", "", 1, ""),
])
func editDeletesOnlyTheDifferentTail(from: String, to: String, deletions: Int, insertion: String) {
    let edit = TextEdit(from: from, to: to)
    #expect(edit == TextEdit(deletions: deletions, insertion: insertion))
    var changed = plan(typed: from)
    apply(edit, to: &changed)
    #expect(changed.typed == to)
}

@Test func typableTextHasNoControlCharacters() {
    #expect(TypableText.clean(" a\r\nb\tc\u{1b}[31m\u{7f}\u{2028}d\u{85}e ") == "a b c[31m d e")
    #expect(TypableText.clean("S\u{327}i\u{307}s\u{327}").unicodeScalars.elementsEqual("\u{15e}i\u{307}\u{15f}".unicodeScalars))
    #expect(TypableText.clean("ok 👨‍👩‍👧 \u{202e}ters") == "ok 👨‍👩‍👧 ters")
    #expect(TypableText.clean("\n \t") == "")
}

@Test func endingCompletesTheTextWithOneSpace() {
    #expect(plan(typed: "bir iki").ending(with: "bir iki.", placeIsUnchanged: true)
        == .edit(TextEdit(deletions: 0, insertion: ". ")))
    #expect(plan(typed: "Hello").ending(with: "Merhaba.", placeIsUnchanged: true)
        == .edit(TextEdit(deletions: 5, insertion: "Merhaba. ")))
}

@Test func emptyFinalTextTakesTheGuessBack() {
    #expect(plan(typed: "you").ending(with: "", placeIsUnchanged: true) == .edit(TextEdit(deletions: 3, insertion: "")))
    #expect(plan(typed: "you").ending(with: "", placeIsUnchanged: false) == .done)
}

@Test func stoppedPlanEditsNothing() {
    var stopped = plan(typed: "bir")
    #expect(stopped.edit(toward: "bir iki") == TextEdit(deletions: 0, insertion: " iki"))
    #expect(stopped.edit(toward: "bir") == nil)
    stopped.stop()
    #expect(stopped.edit(toward: "bir iki") == nil)
}

@Test func afterAStopOnlyTheRestIsAppendedAndOnlyInTheSamePlace() {
    var stopped = plan(typed: "bir")
    stopped.stop()
    #expect(stopped.ending(with: "bir iki", placeIsUnchanged: true) == .edit(TextEdit(deletions: 0, insertion: " iki ")))
    #expect(stopped.ending(with: "bir iki", placeIsUnchanged: false) == .leaveOnClipboard)
    #expect(stopped.ending(with: "on iki", placeIsUnchanged: true) == .leaveOnClipboard)
    #expect(stopped.ending(with: "", placeIsUnchanged: true) == .done)
}

/// 13 words of 10 characters.
private let long = (10..<23).map { "sözcük\($0)" }.joined(separator: " ")

@Test func finalTextNeverRewritesALotOfTheScreen() {
    // Another word at the start: what is on the screen stays, the full text goes to the clipboard.
    #expect(plan(typed: "bir " + long).ending(with: "on " + long, placeIsUnchanged: true) == .leaveOnClipboard)
    #expect(plan(typed: "bir " + long).edit(toward: "on " + long) == nil)
    #expect(plan(typed: long).ending(with: "", placeIsUnchanged: true) == .done)
    for final in ["Bir, " + long + " son.", "on " + long, "bir", long] {
        if case .edit(let edit) = plan(typed: "bir " + long).ending(with: final, placeIsUnchanged: true) {
            #expect(edit.deletions <= LiveTypingPlan.maxDeletions)
        }
    }
}

@Test func farPunctuationStaysAndTheEndIsCompleted() {
    var changed = plan(typed: "bir " + long)
    guard case .edit(let edit) = changed.ending(with: "Bir, " + long + " son.", placeIsUnchanged: true) else {
        Issue.record("no edit")
        return
    }
    apply(edit, to: &changed)
    #expect(changed.typed == "bir " + long + " son. ")
}

@Test func completeTextIsNotRepeatedOnTheClipboard() {
    var stopped = plan(typed: "bir iki")
    stopped.stop()
    #expect(stopped.ending(with: "bir iki", placeIsUnchanged: false) == .done)
    #expect(plan(typed: "bir iki ").ending(with: "bir iki", placeIsUnchanged: true) == .done)
}

// MARK: - What the user did meanwhile

private let atStart = InputSnapshot(keyDowns: 100, keyUps: 100, clicks: 5, hotkeyPresses: 1, isHotkeyDown: true)

@Test func holdingAndReleasingTheHotkeyIsNotTyping() {
    var now = atStart
    #expect(!now.showsUserInput(since: atStart))
    now.keyDowns += 40  // in case the system counts the repeating M
    #expect(!now.showsUserInput(since: atStart))
    now.keyUps += 1
    now.isHotkeyDown = false
    #expect(!now.showsUserInput(since: atStart))
    // The next dictation starts while this one is still being finished.
    now.hotkeyPresses += 1
    now.isHotkeyDown = true
    now.keyDowns += 1
    #expect(!now.showsUserInput(since: atStart))
}

/// Hands-free, the keys are up while the text is typed.
@Test func pressThatFinishesHandsFreeIsNotTyping() {
    let before = InputSnapshot(keyDowns: 100, keyUps: 100, clicks: 5, hotkeyPresses: 2, isHotkeyDown: false)
    var now = before
    now.keyDowns += 1
    now.isHotkeyDown = true
    #expect(!now.showsUserInput(since: before))
    now.hotkeyPresses += 1
    #expect(!now.showsUserInput(since: before))
    now.keyUps += 1
    now.isHotkeyDown = false
    #expect(!now.showsUserInput(since: before))
    now.keyUps += 1
    #expect(now.showsUserInput(since: before))
}

@Test func anyOtherKeyOrClickIsUserInput() {
    var pressed = atStart
    pressed.keyDowns += 1
    pressed.isOtherKeyDown = true
    #expect(pressed.showsUserInput(since: atStart))

    var typed = atStart
    typed.keyDowns += 1
    typed.keyUps += 1
    #expect(typed.showsUserInput(since: atStart))

    var typedAfterRelease = atStart
    typedAfterRelease.keyUps += 2
    typedAfterRelease.isHotkeyDown = false
    #expect(typedAfterRelease.showsUserInput(since: atStart))

    var clicked = atStart
    clicked.clicks += 1
    #expect(clicked.showsUserInput(since: atStart))
}

@Test func countersMayWrapAround() {
    var before = atStart
    before.keyUps = .max
    var now = before
    now.keyUps = 0
    now.isHotkeyDown = false
    #expect(!now.showsUserInput(since: before))
    now.keyUps = 1
    #expect(now.showsUserInput(since: before))
}

// MARK: - Where live typing may begin

private func field() -> TargetFacts.Element {
    var element = TargetFacts.Element(role: "AXTextArea")
    element.isValueSettable = true
    element.isSelectionSettable = true
    element.selectedLength = 0
    element.isTextReadable = true
    return element
}

private func target(_ app: String?, _ element: TargetFacts.Element?) -> LiveTarget? {
    TargetFacts(bundleIdentifier: app, element: element).target
}

@Test func editableTextIsATarget() {
    for role in ["AXTextField", "AXTextArea", "AXComboBox"] {
        var element = field()
        element.role = role
        #expect(target("com.apple.TextEdit", element) == .textField)
        #expect(target(nil, element) == .textField)
    }
}

/// Each condition alone keeps live typing from beginning.
@Test(arguments: [
    { $0.role = "AXTable" }, { $0.role = "AXWebArea" }, { $0.isSecure = true }, { $0.isValueSettable = false },
    { $0.isSelectionSettable = false }, { $0.selectedLength = nil }, { $0.selectedLength = 3 }, { $0.isTextReadable = false },
] as [@Sendable (inout TargetFacts.Element) -> Void])
func anythingLessThanEditableTextIsNoTarget(change: @Sendable (inout TargetFacts.Element) -> Void) {
    var element = field()
    change(&element)
    #expect(target("com.apple.TextEdit", element) == nil)
}

@Test func appThatReportsNoElementIsNoTarget() {
    #expect(target("com.google.Chrome", nil) == nil)
    #expect(target("com.microsoft.VSCode", nil) == nil)
    #expect(target(nil, nil) == nil)
}

@Test func knownTerminalsAreTargets() {
    var element = TargetFacts.Element(role: "AXTextArea")
    element.selectedLength = 0
    for app in ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.cmuxterm.app"] {
        #expect(target(app, element) == .terminal)
        #expect(target(app, nil) == nil)
    }
    for app in ["dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "com.raphaelamorim.rio"] {
        #expect(target(app, nil) == .terminal)
        #expect(target(app, TargetFacts.Element(role: "AXWindow")) == .terminal)
    }
    element.isWebContent = true
    for app in ["co.zeit.hyper", "org.tabby"] {
        #expect(target(app, nil) == .terminal)
        #expect(target(app, element) == .terminal)
    }
}

@Test(arguments: [
    { $0.role = "AXOutline" }, { $0.role = "AXTextField" }, { $0.selectedLength = 4 }, { $0.isSecure = true },
    { $0.belongsToFrontApp = false }, { $0.isWebContent = true },
] as [@Sendable (inout TargetFacts.Element) -> Void])
func otherElementInATerminalIsNoTerminal(change: @Sendable (inout TargetFacts.Element) -> Void) {
    for app in ["com.cmuxterm.app", "net.kovidgoyal.kitty"] {
        var element = TargetFacts.Element(role: "AXTextArea")
        element.selectedLength = 0
        change(&element)
        #expect(target(app, element) == nil)
    }
}

@Test func searchFieldInATerminalIsAnOrdinaryTextField() {
    var element = field()
    element.role = "AXTextField"
    #expect(target("com.cmuxterm.app", element) == .textField)
}

private let good = LiveConditions(
    isTurnedOn: true, isModelFree: true, hasAccess: true, isSecureInput: false, isOwnAppActive: false, isEarlierTextDone: true
)

@Test func everyConditionIsNeeded() {
    #expect(good.allowGuessing && good.allowTyping)
    for change in [{ $0.isTurnedOn = false }, { $0.isModelFree = false }] as [(inout LiveConditions) -> Void] {
        var conditions = good
        change(&conditions)
        #expect(!conditions.allowGuessing)
    }
    for change in [
        { $0.hasAccess = false }, { $0.isSecureInput = true }, { $0.isOwnAppActive = true }, { $0.isEarlierTextDone = false },
        { $0.isUndecided = true },
    ] as [(inout LiveConditions) -> Void] {
        var conditions = good
        change(&conditions)
        #expect(!conditions.allowTyping)
    }
}

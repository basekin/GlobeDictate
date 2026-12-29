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
    // Another text altogether is replaced, which needs a closer look before.
    let other = "Bambaşka bir metin, neredeyse o kadar uzun: hiçbir kelimesi aynı değil."
    #expect(plan(typed: "bir " + long).ending(with: other, placeIsUnchanged: true)
        == .rewrite(TextEdit(deletions: ("bir " + long).count, insertion: other + " ")))
    #expect(plan(typed: "bir " + long).edit(toward: "on " + long) == nil)
    #expect(plan(typed: long).ending(with: "", placeIsUnchanged: true) == .done)
    #expect(plan(typed: long).ending(with: "sözcük10", placeIsUnchanged: true) == .keepLonger)
    #expect(plan(typed: long + long).ending(with: "Başka bir şey söylendi.", placeIsUnchanged: true) == .keepLonger)
    // Whisper dropped a passage of a long text, but the rest is the same.
    let speech = (0..<60).map { "söz\($0)" }, cut = Array(speech[..<30] + speech[50...])
    #expect(plan(typed: speech.joined(separator: " ")).ending(with: cut.joined(separator: " "), placeIsUnchanged: true) == .keepLonger)
    // The wrong language may need more letters than the right text.
    let wrong = (0..<60).map { "document\($0)" }.joined(separator: " "), right = (0..<60).map { "belge\($0)" }.joined(separator: " ")
    #expect(wrong.count - right.count > LiveTypingPlan.maxDeletions)
    guard case .rewrite = plan(typed: wrong).ending(with: right, placeIsUnchanged: true) else { Issue.record("kept"); return }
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

/// What the typed text becomes, nil if it is left alone and the final text goes to the clipboard.
private func ended(_ typed: String, _ final: String) -> String? {
    var changed = plan(typed: typed)
    guard case .edit(let edit) = changed.ending(with: final, placeIsUnchanged: true) else { return nil }
    #expect(edit.deletions <= LiveTypingPlan.maxDeletions)
    apply(edit, to: &changed)
    return changed.typed
}

@Test func farWordStaysAsTypedAndTheEndIsCompleted() {
    #expect(ended("bir " + long, "on " + long + " son.") == "bir " + long + " son. ")
    // One word heard as two, and two as one.
    #expect(ended("yaşay " + long + " sonr", "ya şey " + long + " sonra") == "yaşay " + long + " sonra ")
    #expect(ended("ya şey " + long + " sonr", "yaşay " + long + " sonra") == "ya şey " + long + " sonra ")
    // What can be reached is corrected.
    let words = long.split(separator: " ").map(String.init)
    let typed = (["bir"] + words[..<10] + ["yanlış"] + words[10...]).joined(separator: " ")
    #expect(ended(typed, "on " + long) == "bir " + long + " ")
}

@Test func realTextsAreCompletedInPlace() {
    #expect(ended(
        "Yaşay diyecesin, bu uygulama bazen çalışıyor, bazen çalışmıyor. Neden öyle oluyor bir bakar mısın",
        "Ya şey diyeceksin, bu uygulama bazen çalışıyor bazen çalışmıyor. Neden öyle oluyor bir bakar mısın? Sonra bana ne olduğunu kısaca anlat."
    ) == "Yaşay diyecesin, bu uygulama bazen çalışıyor bazen çalışmıyor. Neden öyle oluyor bir bakar mısın? Sonra bana ne olduğunu kısaca anlat. ")
}

/// Better on the clipboard than wrong or incomplete in the app.
@Test func misleadingBeginningIsNotKept() {
    // A sentence that the final text has and the screen has not, the other way round, and another one.
    let missing = "önce bana sor sonra yap "
    for (typed, final) in [
        ("bir " + long, "bir " + missing + long + " son"), ("bir " + missing + long, "bir " + long + " son"),
        ("bir " + missing + long, "bir sakın hiçbir şeye dokunma lütfen " + long),
    ] {
        #expect(ended(typed, final) == nil)
        #expect(rewritten(typed, final)?.text == final + " ")
    }
    // Every other word is another one.
    let words = (0..<24).map { "kelime\($0)" }
    let other = words.enumerated().map { $0.offset % 2 == 0 && $0.offset < 20 ? "x\($0.offset)" : $0.element }
    #expect(ended(words.joined(separator: " "), other.joined(separator: " ")) == nil)
    #expect(rewritten(words.joined(separator: " "), other.joined(separator: " "))?.text == other.joined(separator: " ") + " ")
}

/// What a long deletion makes of the typed text, and how much of it stays.
private func rewritten(_ typed: String, _ final: String) -> (text: String, kept: Int)? {
    var changed = plan(typed: typed)
    guard case .rewrite(let edit) = changed.ending(with: final, placeIsUnchanged: true) else { return nil }
    #expect(edit.deletions > LiveTypingPlan.maxDeletions && edit.deletions <= typed.count)
    apply(edit, to: &changed)
    return (changed.typed, typed.count - edit.deletions)
}

/// Only back to the place where the texts part, not everything.
@Test func rewritingBeginsWhereThePassageIsMissing() {
    let first = (30..<60).map { "önce\($0)" }.joined(separator: " ")
    let result = rewritten(first + " " + long, first + " önce bana sor sonra yap " + long)
    #expect(result?.text == first + " önce bana sor sonra yap " + long + " ")
    #expect((result?.kept ?? 0) >= first.count)
    // A wrong word before that place may stay, as at any other end.
    #expect(rewritten("bir " + first + " " + long, "on " + first + " önce bana sor sonra yap " + long)?.text
        == "bir " + first + " önce bana sor sonra yap " + long + " ")
}

@Test func anotherLanguageIsReplacedAltogether() {
    let english = "Now, the test of this report is done, then the journal of the document, the document document, and the document. You can see the changes."
    let final = "Şimdi bu reponun içindeki testleri çalıştır. Sonra commit at ama push etme."
    #expect(rewritten(english, final)?.text == final + " ")
    #expect(rewritten(english, final)?.kept == 0)
}

@Test func afterAStopOrInAnotherPlaceNothingIsRewritten() {
    #expect(plan(typed: "bir " + long).ending(with: "on iki", placeIsUnchanged: false) == .leaveOnClipboard)
    var stopped = plan(typed: "bir " + long)
    stopped.stop()
    #expect(stopped.ending(with: "on iki", placeIsUnchanged: true) == .leaveOnClipboard)
    stopped.resume()
    #expect(stopped.ending(with: "on " + long + " son", placeIsUnchanged: true) != .leaveOnClipboard)
}

@Test func farWordAfterAStopStillMeansTheClipboard() {
    var stopped = plan(typed: "bir " + long)
    stopped.stop()
    #expect(stopped.ending(with: "on " + long + " son", placeIsUnchanged: true) == .leaveOnClipboard)
    #expect(plan(typed: "bir " + long).ending(with: "on " + long + " son", placeIsUnchanged: false) == .leaveOnClipboard)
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

/// A mistake far back waits for a pause; the new words follow what is typed, also after half a word.
@Test func newWordsFollowWhatIsTypedWhileAMistakeFarBackWaits() {
    let middle = (1...20).map { "word\($0)" }.joined(separator: " ")
    var plan = LiveTypingPlan()
    plan.didType("wrong start here \(middle) las")
    let target = "the right beginning \(middle) last one"
    #expect(plan.isFarBehind(target))
    #expect(plan.edit(toward: target) == nil)
    #expect(plan.appended(toward: target) == "wrong start here \(middle) last one")
    #expect(!plan.isFarBehind("wrong start here \(middle) last one"))
    plan.stop()
    #expect(!plan.isFarBehind(target) && plan.appended(toward: target) == nil)
}

/// A mistake that is too far back for good: what is behind it is corrected from the first place within
/// the limit where both texts have the same words, so that none is doubled or lost.
@Test func textBehindAMistakeTooFarBackIsCorrectedWithoutIt() {
    let early = (1...40).map { "early\($0)" }.joined(separator: " "), late = (1...20).map { "late\($0)" }.joined(separator: " ")
    var plan = LiveTypingPlan()
    plan.didType("wrong start here \(early) a bad middle \(late) las")
    let target = "the right beginning \(early) one good center \(late) last one"
    // Nothing within 80 letters but the end; within 300, the middle as well.
    #expect(plan.appended(toward: target) == "wrong start here \(early) a bad middle \(late) last one")
    #expect(plan.appended(toward: target, limit: 300) == "wrong start here \(early) one good center \(late) last one")
    #expect(plan.appended(toward: target, limit: 2_000) == "wrong start here \(early) one good center \(late) last one")
}


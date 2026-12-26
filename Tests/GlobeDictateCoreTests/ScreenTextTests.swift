import Testing
@testable import GlobeDictateCore

private func shows(_ typed: String, on screen: String) -> Bool {
    if case .whole = ScreenText.view(of: typed, on: screen) { true } else { false }
}

private let typed = "Şimdi bu reponun içindeki testleri çalıştır, sonra bana kısaca ne olduğunu anlat."

@Test(arguments: [
    "~/git % Şimdi bu reponun içindeki testleri çalıştır, sonra bana kısaca ne olduğunu anlat.",
    // Wrapped by the terminal, or by a program that draws a box and indents.
    "% Şimdi bu reponun içindeki testleri çalı\nştır, sonra bana kısaca ne olduğunu anlat.\n",
    "╭──────────────╮\n│ > Şimdi bu reponun içindeki      │\n│   testleri çalıştır, sonra bana  │\n│   kısaca ne olduğunu anlat.█     │\n╰──────────────╯\n  ? for shortcuts",
    "% S\u{327}imdi bu reponun içindeki testleri çalıştır,\u{a0}sonra bana kısaca ne olduğunu anlat.",
])
func typedTextIsFoundHoweverItIsWrapped(screen: String) {
    #expect(shows(typed, on: screen))
}

@Test func anyLostOrChangedLetterIsNoticed() {
    #expect(!shows(typed, on: ""))
    // Spaces as well.
    for index in typed.indices {
        var lost = typed
        lost.remove(at: index)
        #expect(!shows(typed, on: "% " + lost))
    }
    #expect(!shows(typed, on: "% " + typed.replacingOccurrences(of: "testleri", with: "test leri")))
    #expect(!shows(typed, on: "% " + typed.replacingOccurrences(of: "ş", with: "s")))
    // Its beginning has scrolled out of sight.
    #expect(!shows(typed, on: String(typed.dropFirst(10))))
}

/// So little could be anywhere on the screen by chance; ours is at the end of a line.
@Test func shortTextMustEndItsLine() {
    #expect(shows("bir iki", on: "% bir iki"))
    #expect(shows("bir iki", on: "│ > bir iki█   │\n╰───╯\n? help"))
    #expect(!shows("bir iki", on: "% bir iki üç\n% bir ik"))
    #expect(!shows("", on: "%"))
}

/// The same words from an earlier dictation prove nothing about the new ones.
@Test func onlyTheLastCopyCounts() {
    #expect(!shows(typed, on: "% " + typed + "\n% " + typed.replacingOccurrences(of: "bana ", with: "ba")))
    #expect(shows(typed, on: "% " + typed.replacingOccurrences(of: "bana ", with: "ba") + "\n% " + typed))
    // A text may repeat its own beginning.
    let twice = "önce testleri çalıştır, önce testleri çalıştır, sonra anlat"
    #expect(shows(twice, on: "% " + twice))
}

/// Some terminal programs take one backspace for each scalar.
@Test func oneBackspaceMustBeOneScalar() {
    #expect(ScreenText.isDeletableBlindly("Işık, “ğ” é €5 – 👍"))
    for text in ["👨‍👩‍👧", "👍🏽", "🇹🇷", "x\u{323}\u{307}"] { #expect(!ScreenText.isDeletableBlindly("a " + text)) }
}

// MARK: - Layouts of Claude Code 2.1.358, captured from a pseudo terminal

private let rule = String(repeating: "─", count: 60)
private let status = "  ⏵⏵ auto mode on (shift+tab to cycle)  ◐ medium · /effort"
private func numbered(_ range: Range<Int>) -> String { range.map { "kelime\($0)" }.joined(separator: " ") }

/// Rows as Claude Code wraps them: the sign before the first one, an indent before the others.
private func rows(_ range: Range<Int>, _ perRow: Int, first: String = "  ") -> [String] {
    stride(from: range.lowerBound, to: range.upperBound, by: perRow).enumerated().map { index, start in
        (index == 0 ? first : "  ") + numbered(start..<min(range.upperBound, start + perRow))
    }
}

struct ClaudeCodeLayoutTests {
    private let wrapped = [
        rule,
        "❯ Şimdi bu reponun içindeki testleri çalıştır, sonra bana",
        "  kısaca ne olduğunu anlat. Önce uygulamanın kayıtlarına",
        "  bakman lazım, orada her tahminin ne kadar sürdüğü",
        "  yazıyor. Sonra bunları alt alta koyup hangi saniyede",
        "  yavaşladığını bulman gerekiyor.", rule, status, "",
    ].joined(separator: "\n")
    private let long = "Şimdi bu reponun içindeki testleri çalıştır, sonra bana kısaca ne olduğunu anlat. Önce uygulamanın kayıtlarına bakman lazım, orada her tahminin ne kadar sürdüğü yazıyor. Sonra bunları alt alta koyup hangi saniyede yavaşladığını bulman gerekiyor."

    /// The upper edge of the box has scrolled out of the window; the first row has no sign.
    private let scrolled = (rows(25..<90, 6) + [rule, status, ""]).joined(separator: "\n")
    /// The full-screen renderer keeps the box small.
    private let fullscreen = ([
        " ▐▛███▛█   Claude Code", "                                        ◐ medium · /effort",
        "─── ↑ 12 more ──────────────────────────────────────────────",
    ] + rows(73..<90, 6) + [rule, "  ⏵⏵ auto mode on (shift+tab to cycle)"]).joined(separator: "\n")
    /// So much text at once is shown as a sign that a single backspace removes.
    private let pasted = ([rule, "❯ [Pasted text #1]lime113 " + numbered(114..<120)] + rows(120..<150, 9)
        + [rule, "  paste again to expand"]).joined(separator: "\n")

    @Test func wrappedTextIsFound() {
        #expect(shows(long, on: wrapped))
        #expect(ScreenText.contradiction(of: long, on: wrapped) == nil)
    }

    @Test func scrolledTextIsFoundAsFarAsItIsInSight() {
        for (screen, first) in [(scrolled, 25), (fullscreen, 73)] {
            let text = numbered(0..<90)
            guard case .end(let count, _) = ScreenText.view(of: text, on: screen) else {
                Issue.record("not found")
                continue
            }
            #expect(count == ScreenText.length(numbered(first..<90)))
            #expect(ScreenText.contradiction(of: text, on: screen) == nil)
        }
    }

    /// The hidden row ends with the same letter as "↑ 1 more", which is no part of the text.
    @Test func signAboveTheVisibleRowsIsNotOurs() {
        let hidden = "Now, the test of this report is done, then the "
        let visible = ["journal of the document, the document document, and the", "document. You can see the changes. This program", "sometimes works and sometimes it does not work at all."]
        let screen = (["─── ↑ 1 more ─────────"] + visible.map { "  " + $0 } + [rule, "  ⏵⏵ auto mode on"]).joined(separator: "\n")
        guard case .end(let count, _) = ScreenText.view(of: hidden + visible.joined(separator: " "), on: screen) else {
            Issue.record("not found")
            return
        }
        #expect(count == ScreenText.length(visible.joined()))
        // A word that is missing in the middle of a row is not hidden above.
        let lost = screen.replacingOccurrences(of: "document document, and the", with: "document and the")
        #expect(ScreenText.view(of: hidden + visible.joined(separator: " "), on: lost) == .otherwise)
    }

    /// Nothing may be deleted, but nothing says that the text is incomplete either.
    @Test func pastedTextIsNeitherFoundNorWrong() {
        let text = numbered(0..<150)
        #expect(ScreenText.view(of: text, on: pasted) == .otherwise)
        #expect(ScreenText.contradiction(of: text, on: pasted) == nil)
        #expect(ScreenText.contradiction(of: text, on: "❯ [Pasted text #1]\n" + rule) == nil)
    }

    /// Letters that did not arrive are noticed at the beginning, in the middle and at the end.
    @Test func missingLettersAreAContradiction() {
        guard case .whole(let earlier) = ScreenText.view(of: long, on: wrapped) else { Issue.record("not found"); return }
        for (part, other) in [
            ("Şimdi bu reponun içindeki testleri çalıştır, sonra bana\n  kısaca ne ", ""), ("orada her tahminin ne kadar sürdüğü\n  ", ""),
            ("lazım, ", ""), ("bakman lazım", "bakmanlazım"), ("hangi saniyede\n  yavaşladığını bulman gerekiyor.", ""), ("uygulamanın", "uygulaman"),
            ("orada her tahminin", "orada her orada her tahminin"),
        ] {
            let screen = wrapped.replacingOccurrences(of: part, with: other)
            #expect(screen != wrapped)
            #expect(ScreenText.contradiction(of: long, on: screen, earlier: earlier) != nil, "\(part)")
            // Also if it was never seen whole.
            #expect(ScreenText.contradiction(of: long, on: screen) != nil, "\(part)")
        }
    }
}

/// Screens that show the text in a way this does not understand. None of them says that it is wrong.
@Test func unfamiliarScreensAreNoContradiction() {
    let left = ["Şimdi bu reponun içindeki", "testleri çalıştır, sonra", "bana kısaca ne olduğunu", "anlat."]
    let right = ["$ ls -la /tmp", "total 48", "drwxr-xr-x 3 root wheel", "-rw-r--r-- 1 root wheel"]
    let panes = zip(left, right).map { $0.padding(toLength: 30, withPad: " ", startingAt: 0) + "│ " + $1 }
    let swapped = zip(left, right).map { $1.padding(toLength: 30, withPad: " ", startingAt: 0) + "│ " + $0 }
    for screen in [
        panes.joined(separator: "\n"), swapped.joined(separator: "\n"), "", "Speichern  Öffnen",
        left.map { "| " + $0.padding(toLength: 30, withPad: " ", startingAt: 0) + " |" }.joined(separator: "\n"),
        "% " + left.joined(separator: " ") + "      14:32:07 main ✓",
    ] { #expect(ScreenText.contradiction(of: typed, on: screen) == nil, "\(screen)") }
    #expect(ScreenText.contradiction(of: "bir iki", on: "% bir iki      14:32:07 main ✓") == nil)
}

/// A terminal may be half a second behind while letters flow.
@Test func screenThatIsOnlyBehindIsToldFromOneThatLostLetters() {
    let behind = String(typed.dropLast(20))
    #expect(ScreenText.contradiction(of: typed, on: "% " + behind) == .cutOff(ScreenText.length(behind)))
    #expect(ScreenText.contradiction(of: typed, on: "% " + typed.replacingOccurrences(of: "testleri ", with: "")) == .letters)
}

/// Much is lost, and only the last word or two arrived: fewer letters than are needed to find it.
@Test(arguments: ["sor.", "kısaca sor.", "or."])
func lossShortlyBeforeTheEndIsNoticed(end: String) {
    let text = "Önce testleri çalıştır, sonra kayıtlara bak ve hangi saniyede yavaşladığını bul, bitince bana kısaca sor."
    #expect(text.hasSuffix(end))
    for shown in ["Önce testleri çalıştır, " + end, "Önce testleri çalıştır, sonra kayıtlara bak\n  " + end] {
        #expect(ScreenText.contradiction(of: text, on: "────\n❯ " + shown + "\n────\n  ? for shortcuts") == .letters, "\(shown)")
    }
}

/// Texts that repeat words are not taken for incomplete ones: complete, wrapped anywhere, or with a
/// screen that is only behind.
@Test func repeatedWordsAreNoLoss() {
    for text in [
        "evet evet evet evet evet evet", "bana sor sonra bana sor sonra bana sor", "önce bak sonra sor, sonra yine bak ve yine sor",
        "tamam tamam, tamam mı tamam mı", "ha ha ha ha ha ha ha ha ha ha ha ha",
    ] {
        let words = text.split(separator: " ").map(String.init)
        for wrap in 1...words.count {
            let screen = "❯ " + words[..<wrap].joined(separator: " ") + "\n  " + words[wrap...].joined(separator: " ") + "\n────\n  ? for shortcuts"
            #expect(ScreenText.contradiction(of: text, on: screen) == nil, "\(screen)")
        }
        for count in 12..<text.count {
            let behind = String(text.prefix(count))
            guard ScreenText.length(behind) >= 12, ScreenText.length(behind) < ScreenText.length(text) else { continue }
            let found = ScreenText.contradiction(of: text, on: "❯ " + behind + "\n────\n  ? for shortcuts")
            #expect(found == nil || found == .cutOff(ScreenText.length(behind)), "\(behind): \(String(describing: found))")
        }
    }
}

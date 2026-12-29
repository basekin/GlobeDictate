import Foundation
import Testing
@testable import GlobeDictateCore

@Suite struct MagicPhraseTests {
    @Test(arguments: [
        "Open sesame", "open sesame.", "OPEN SESAME!", "Open, Sesame", "Open Sosame", "Open says me", "Open, says me.",
        "Opensesame", "Open sussame", "Open sesam", "Open Sesami", "Opens sesame", "  Open sesame  ",
        "Açıl susam açıl", "Açıl susam, açıl!", "AÇIL SUSAM AÇIL", "Acil susam acil", "Açıl Susan açıl", "Açılsusam açıl",
        "Açıl susamaçıl", "Açil susam açil", "Asıl susam açıl", "Ac\u{327}ıl susam ac\u{327}ıl",
    ])
    func opens(_ text: String) {
        #expect(MagicPhrase(text) == .open)
    }

    @Test(arguments: [
        "Close sesame", "close sesame.", "CLOSE SESAME", "Close, sesame!", "Closed sesame", "Close Sosame", "Close says me",
        "Clothes sesame", "Closesesame",
        "Kapan susam kapan", "Kapan susam, kapan.", "KAPAN SUSAM KAPAN", "Kapan susan kapan", "Kapat susam kapan", "Kapansusam kapan",
    ])
    func closes(_ text: String) {
        #expect(MagicPhrase(text) == .close)
    }

    @Test(arguments: [
        "", " ", "...", "Open", "Close", "Sesame", "Açıl", "Susam", "Kapan",
        // Neither one nor the other.
        "Açıl susam kapan", "Kapan susam açıl", "Open close sesame", "Close open sesame", "Pose sesame", "Open sesame close sesame",
        // Parts of the Turkish phrase.
        "Açıl susam", "Susam açıl", "Kapan susam", "Açıl açıl", "Kapan kapan",
        // Inside a sentence.
        "I said open sesame", "I open sesame", "Open sesame please", "Please close sesame", "The door opens when you say open sesame",
        "Sonra açıl susam açıl dedi", "Açıl susam açıl dedim", "Kapan susam kapan diye bağırdı", "Ali açıl susam açıl",
        // Something else that sounds a little like it.
        "Open the door", "Open the same", "Open some", "Open settings", "Close the window", "Close the same", "Close some", "Those sesame seeds",
        "Open sesame seeds", "Kapıyı aç", "Kapan artık", "Açıl sofram açıl", "Nasıl susam nasıl", "Simit susamlı olsun", "Aç kapa aç",
    ])
    func isNothingElse(_ text: String) {
        #expect(MagicPhrase(text) == nil)
    }

    /// One wrong letter anywhere may cost the phrase, but never turns one into the other.
    @Test func oneWrongLetterNeverMeansTheOther() {
        let phrases: [(String, MagicPhrase)] = [
            ("open sesame", .open), ("acil susam acil", .open), ("close sesame", .close), ("kapan susam kapan", .close),
        ]
        for (text, phrase) in phrases {
            for index in text.indices where text[index] != " " {
                for letter in "abcdefghijklmnopqrstuvwxyz" {
                    var heard = text
                    heard.replaceSubrange(index...index, with: String(letter))
                    #expect(MagicPhrase(heard) == phrase, "\(heard)")
                }
            }
        }
    }

    @Test func longTextIsNoPhrase() {
        #expect(MagicPhrase(String(repeating: "open sesame ", count: 500)) == nil)
    }
}

@Suite struct PhraseEndTests {
    private func sound(_ level: Float, _ seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { $0 % 2 == 0 ? level : -level }
    }

    @Test func aPauseAfterSpeechEndsIt() {
        let speech = sound(0, 0.5) + sound(0.1, 1)
        #expect(!PhraseEnd.isReached(in: speech))
        #expect(!PhraseEnd.isReached(in: speech + sound(0, 0.5)))
        #expect(PhraseEnd.isReached(in: speech + sound(0, 1.1)))
        // As at a comma, and it goes on.
        #expect(!PhraseEnd.isReached(in: speech + sound(0, 0.6) + sound(0.1, 0.5)))
    }

    @Test func withoutSpeechItGoesOn() {
        #expect(!PhraseEnd.isReached(in: []))
        #expect(!PhraseEnd.isReached(in: sound(0, 4)))
        #expect(!PhraseEnd.isReached(in: sound(0.002, 4)))
        // The click of the keys.
        #expect(!PhraseEnd.isReached(in: sound(0.1, 0.2) + sound(0, 3)))
    }

    @Test func noiseInTheRoomIsAPause() {
        #expect(PhraseEnd.isReached(in: sound(0.01, 0.5) + sound(0.1, 1) + sound(0.01, 1.1)))
    }
}

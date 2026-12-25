import Testing
@testable import GlobeDictateCore

/// What is on the screen after each guess.
private func shown(_ guesses: String...) -> [String] {
    var transcript = LiveTranscript()
    return guesses.map {
        transcript.add($0)
        return transcript.text
    }
}

@Test func lastWordShowsTheLettersThatTwoGuessesAgreeOn() {
    #expect(shown("Proje", "Proje klasörün", "Proje klasöründeki", "Proje klasöründeki testleri")
        == ["", "Proje", "Proje klasörün", "Proje klasöründeki"])
}

@Test func wordsFollowedByAnotherAreShownAtOnce() {
    #expect(shown("bir", "bir", "bir iki üç dört.") == ["", "bir", "bir iki üç"])
}

/// Whisper marks speech that stops in the middle of a word: these letters were heard.
@Test func unfinishedWordRunsAlongWithTheSpeech() {
    #expect(shown("önce", "önce veri...", "önce veritaba...", "önce veritabanın-", "önce veritabanındaki tabloları")
        == ["", "önce veri", "önce veritaba", "önce veritabanın", "önce veritabanındaki"])
}

/// "özellikler." for "özelliği"
@Test func madeUpEndOfAWordIsNotShown() {
    #expect(shown("yeni", "yeni", "yeni özellikler.", "yeni özel...", "yeni özelliğidir.", "yeni özelliği deniyor.")
        == ["", "yeni", "yeni", "yeni özel", "yeni özel", "yeni özelliği"])
}

@Test func lastWordIsCorrectedWhenAGuessHasMoreToSay() {
    #expect(shown("ignore it", "ignore it", "ignore the time.", "ignore the time zone")
        == ["", "ignore it", "ignore the", "ignore the time"])
}

@Test func lastWordDoesNotGoBackAndForth() {
    #expect(shown("the text", "the text", "the test.", "the text.", "the test.", "the test.")
        == ["", "the text", "the text", "the text", "the text", "the test"])
}

@Test func wordsFurtherBackStayCalm() {
    #expect(shown("sen de uygun olduğun", "sen de uygun olduğun", "sende uygun olduğun", "sende uygun olduğun",
                  "sen de uygun olduğun", "sende uygun olduğun").last == "sen de uygun olduğun")
}

@Test func wordsWrittenTogetherOrApartAreNotCorrected() {
    #expect(shown("sen de uygun", "sen de uygun", "sende uygun olduğun haf...", "sende uygun olduğun haftaları bana",
                  "sende uygun olduğun haftaları bana yaz")
        == ["", "sen de uygun", "sen de uygun olduğun haf", "sen de uygun olduğun haftaları",
            "sen de uygun olduğun haftaları bana"])
}

/// "veri tabağına" for "veritabanındaki", which three guesses hear while it is being spoken.
@Test func growingWordReplacesTwoWrongOnes() {
    #expect(shown("önce veri tabağına", "önce veri tabağına", "önce veritaban...", "önce veritabanın...",
                  "önce veritabanında...", "önce veritabanındaki...")
        == ["", "önce veri tabağına", "önce veri tabağına", "önce veri tabağına",
            "önce veritabanında", "önce veritabanındaki"])
}

/// Different every time, so that nothing is ever agreed: what follows is shown all the same.
@Test func disputedWordDoesNotHoldUpTheRest() {
    #expect(shown("bir build iki üç", "bir build iki üç", "bir bildi iki üç dört beş", "bir bild iki üç dört beş altı").last
        == "bir build iki üç dört beş")
}

@Test func punctuationIsTypedOnceAWordFollows() {
    // Not deleted for: it is part of what comes next.
    #expect(shown("tests.", "tests.", "tests. I think...") == ["", "tests", "tests. I think"])
}

/// Whisper takes a breath for a word now and then.
@Test func nothingIsShownOnASingleGuessAfterAPause() {
    #expect(shown("Thank you so much for...", "Merhaba", "Merhaba bugün yeni") == ["", "", "Merhaba bugün"])
    var t = LiveTranscript()
    t.add("Kontrol et.")
    t.add("Kontrol et.")
    t.add("Kontrol et.", inPause: true)
    t.add("Kontrol et. Teşekkür ederim...")
    #expect(t.text == "Kontrol et")
    t.add("Kontrol et.")
    #expect(t.text == "Kontrol et")
    t.add("Kontrol et. Sonra bak...")
    t.add("Kontrol et. Sonra bak...")
    t.add("Kontrol et. Sonra bak ve bana...")
    #expect(t.text == "Kontrol et. Sonra bak ve bana")
}

@Test func punctuationAfterTheLastWordWaitsForTheNextWord() {
    #expect(shown("kontrol et.", "kontrol et,", "kontrol et, sonra", "kontrol et, sonra")
        == ["", "kontrol et", "kontrol et", "kontrol et, sonra"])
}

@Test func laterAgreementCorrectsAWord() {
    #expect(shown("kontrol edelim.", "kontrol edelim.", "kontrol et, sonra", "kontrol et, sonra eksik")
        == ["", "kontrol edelim", "kontrol et", "kontrol et, sonra"])
}

@Test func correctionMayReachTheFirstWord() {
    #expect(shown("Hello this", "Hello this", "Merhaba bugün", "Merhaba bugün", "Merhaba bugün yeni")
        == ["", "Hello this", "Hello this", "Hello this", "Merhaba bugün"])
}

@Test func shorterOrEmptyGuessTakesNothingBack() {
    #expect(shown("bir iki üç", "bir iki üç", "bir", "bir", "", "bir iki üç dört", "bir iki üç dört")
        == ["", "bir iki üç", "bir iki üç", "bir iki üç", "bir iki üç", "bir iki üç", "bir iki üç dört"])
}

@Test func emptyGuessDoesNotBreakAnAgreement() {
    #expect(shown("merhaba", "", "merhaba") == ["", "", "merhaba"])
}

@Test func oneOddGuessChangesNothing() {
    #expect(shown("bir iki", "bir iki", "on iki yıl", "bir iki üç", "bir iki üç")
        == ["", "bir iki", "bir iki", "bir iki", "bir iki üç"])
}

@Test func caseAndTurkishLettersOfTheSameWordAreNoCorrection() {
    // İ/i/I/ı, and a capital that comes and goes, are not worth deleting a long tail for.
    let tail = " ve bundan sonra gelen oldukça uzun bir cümle"
    #expect(shown("İzmir" + tail, "İzmir" + tail, "izmir" + tail, "izmir" + tail + " daha")[3] == "İzmir" + tail)
    #expect(shown("Işık söndü", "ışık söndü").last == "ışık söndü")
}

@Test func earlyPunctuationIsCorrectedOnlyWhileThatIsCheap() {
    #expect(shown("bir. iki", "bir. iki", "bir, iki", "bir, iki").last == "bir, iki")
    let tail = " iki üç dört beş altı"
    #expect(shown("bir." + tail, "bir." + tail, "bir," + tail, "bir," + tail).last == "bir." + tail)
}

@Test func signsWithoutLettersAreWordsToo() {
    #expect(shown("a & b", "a & b", "a + b c", "a + b c", "a + b c").last == "a + b c")
}

@Test func settledTextStaysWhileTheNextSegmentIsGuessed() {
    var t = LiveTranscript()
    t.add("Bir iki.")
    t.add("Bir iki.")
    #expect(t.text == "Bir iki")
    t.settle("Bir iki üç.", atPause: true)
    #expect(t.text == "Bir iki üç.")
    t.add("Dört")
    #expect(t.text == "Bir iki üç.")
    t.add("Dört beş")
    #expect(t.text == "Bir iki üç. Dört")
    t.add("On")
    t.add("On")
    #expect(t.text == "Bir iki üç. On")
}

/// The cut lies in the past: the user has gone on speaking, and that is already shown.
@Test func wordsAfterTheCutBelongToTheNextSegment() {
    var t = LiveTranscript()
    t.add("Dosyaya yaz. Son olarak")
    t.add("Dosyaya yaz. Son olarak")
    t.settle("Dosyaya yaz.", atPause: true)
    #expect(t.text == "Dosyaya yaz. Son olarak")
    t.add("Son olarak kaydet")
    t.add("Son olarak kaydet")
    #expect(t.text == "Dosyaya yaz. Son olarak kaydet")
    t.add("Sonra kaydet")
    t.add("Sonra kaydet")
    t.add("Sonra kaydet")
    #expect(t.text == "Dosyaya yaz. Sonra kaydet")
}

@Test func settlingCorrectsAWordAndKeepsWhatFollowsTheCut() {
    var t = LiveTranscript()
    t.add("Dosyaya yar geç. Son olarak")
    t.add("Dosyaya yar geç. Son olarak")
    t.settle("Dosyaya yaz geç.", atPause: true)
    #expect(t.text == "Dosyaya yaz geç. Son olarak")
}

@Test func pauseCorrectsPunctuationFurtherBack() {
    let tail = " iki üç dört beş altı"
    var t = LiveTranscript()
    t.add("bir." + tail)
    t.add("bir." + tail)
    t.add("Bir," + tail)
    t.add("Bir," + tail, inPause: true)
    #expect(t.text == "Bir," + tail)
    // Two different guesses prove nothing, even in a pause.
    t.add("Bir;" + tail, inPause: true)
    #expect(t.text == "Bir," + tail)
}

@Test func noCorrectionDeletesMoreThanTheLimit() {
    let long = (1...30).map { "kelime\($0)" }.joined(separator: " ")
    var t = LiveTranscript()
    t.add("bir " + long)
    t.add("bir " + long)
    // Another first word: it stays, and what follows is still shown.
    t.add("on " + long + " son")
    #expect(t.text == "bir " + long)
    t.add("on " + long + " son")
    #expect(t.text == "bir " + long + " son")
    t.add("on " + long + " son")
    #expect(t.text == "bir " + long + " son")
    t.settle("on " + long + " son.", atPause: true)
    #expect(t.text == "bir " + long + " son.")
    t.add("Yeni")
    t.add("Yeni")
    #expect(t.text == "bir " + long + " son. Yeni")
}

/// What follows the cut is neither lost nor shown twice.
@Test func cutIsFoundAlsoIfWordsAreWrittenTogether() {
    for tail in ["", String(repeating: " kelime", count: 15)] {
        var t = LiveTranscript()
        t.add("sen de" + tail + " uygun musun, bana yaz")
        t.add("sen de" + tail + " uygun musun, bana yaz")
        t.settle("Sende" + tail + " uygun musun?", atPause: true)
        t.add("Bana yaz ve")
        t.add("Bana yaz ve")
        #expect(t.text == (tail.isEmpty ? "Sende" : "sen de") + tail + " uygun musun, bana yaz ve")
    }
}

@Test func settlingCorrectsPunctuationWithinTheLimit() {
    var t = LiveTranscript()
    t.add("bir iki üç dört beş altı")
    t.add("bir iki üç dört beş altı")
    t.settle("Bir, iki üç dört beş altı.", atPause: true)
    #expect(t.text == "Bir, iki üç dört beş altı.")
}

@Test func settlingDoesNotRetypeALongTextForItsPunctuation() {
    let tail = String(repeating: " kelime", count: 15)
    var t = LiveTranscript()
    t.add("bir" + tail)
    t.add("bir" + tail)
    t.settle("Bir," + tail + ".", atPause: true)
    #expect(t.text == "bir" + tail + ".")
}

@Test func settlingWithoutAPauseLeavesTheEndOpen() {
    var t = LiveTranscript()
    t.settle("Bir iki...", atPause: false)
    #expect(t.text == "Bir iki")
}

/// The segment on its own ends with a full stop, and the next one begins with a capital.
@Test func sentenceGoesOnAcrossTheCut() {
    var t = LiveTranscript()
    t.add("kontrol et, sonra eksik")
    t.add("kontrol et, sonra eksik")
    t.settle("Kontrol et.", atPause: true)
    #expect(t.text == "Kontrol et, sonra eksik")
    t.add("Sonra eksik olan")
    t.add("Sonra eksik olan", inPause: true)
    t.add("Sonra eksik olan", inPause: true)
    #expect(t.text == "Kontrol et, sonra eksik olan")
    t.settle("Sonra eksik olan.", atPause: true)
    #expect(t.text == "Kontrol et, sonra eksik olan.")
}

/// Otherwise it gets out of reach for the final text, which deletes only so much.
@Test func punctuationThatStaysIsCorrectedBeforeItIsFarBack() {
    let texts = ["tests I think the problem", "tests I think the problem", "tests. I think the problem",
                 "tests. I think the problem is...", "tests. I think the problem is in..."]
    var t = LiveTranscript()
    let seen = texts.map { t.add($0); return t.text }
    #expect(seen[3] == "tests I think the problem is")
    #expect(seen[4] == "tests. I think the problem is in")
}

@Test func heldBackPunctuationComesWithTheNextAgreedWord() {
    #expect(shown("ilk testler.", "ilk testler.", "ilk testler. Bence", "ilk testler. Bence bu...").last
        == "ilk testler. Bence bu")
    var t = LiveTranscript()
    t.add("ilk testler.")
    t.add("ilk testler.", inPause: true)
    t.add("ilk testler. Bence", inPause: true)
    t.add("ilk testler. Bence", inPause: true)
    #expect(t.text == "ilk testler. Bence")
}

@Test func failedSettlingKeepsWhatIsShown() {
    var t = LiveTranscript()
    t.add("bir iki")
    t.add("bir iki")
    t.settle("", atPause: true)
    #expect(t.text == "bir iki")
    t.add("üç")
    t.add("üç")
    #expect(t.text == "bir iki üç")
}

@Test func guessesAreMadeTypable() {
    #expect(shown("satır\nbir\tiki\u{7}", "satır\nbir\tiki\u{7}").last == "satır bir iki")
}

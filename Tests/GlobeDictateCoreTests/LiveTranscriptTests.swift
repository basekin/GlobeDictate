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

// MARK: - A word too far back to correct

/// Fast speech without a pause, as Whisper guessed it: once "lızı" has become "hızlı" more than 80
/// characters back, the text must still go on.
@Test(arguments: [("lızı lızı", "hızlı hızlı"), ("yaşay", "ya şey"), ("ya şey", "yaşay")])
func textGoesOnAfterAWordTooFarBack(old: String, new: String) {
    let words = "konuşuyorum ki sen de bunu ölçebilesin çünkü uzun konuşmalarda bir yerden sonra yazmayı bırakıyor ve bunun neden olduğunu anlamak istiyorum önce uygulamanın kayıtlarına bakman lazım orada her tahminin ne kadar sürdüğü yazıyor sonra bunları alt alta koyup hangi saniyede yavaşladığını bulman gerekiyor"
        .split(separator: " ").map(String.init)
    var transcript = LiveTranscript(), shown = "", mostDeletions = 0
    for count in 1...words.count {
        let begin = count < 14 ? old : new
        transcript.add("Şimdi ben \(begin) " + words[..<count].joined(separator: " ") + "...")
        mostDeletions = max(mostDeletions, TextEdit(from: shown, to: transcript.text).deletions)
        shown = transcript.text
        // Three guesses must agree on the new word; until then the text may wait.
        if count > 17 { #expect(shown.contains(words[..<(count - 1)].joined(separator: " ")), "\(count): \(shown)") }
    }
    #expect(shown.hasPrefix("Şimdi ben \(old) "))
    // Calmly: nothing is taken back to correct what is not in reach.
    #expect(mostDeletions < 20)
    let final = "Şimdi ben \(new) " + words.joined(separator: " ")
    transcript.settle(final, atPause: false)
    #expect(transcript.text == "Şimdi ben \(old) " + words.joined(separator: " "))
}

/// The segment ends while the text on the screen is behind: what is missing comes with its end.
@Test func endOfASegmentAddsWhatIsMissing() {
    let long = (10..<24).map { "sözcük\($0)" }.joined(separator: " ")
    var transcript = LiveTranscript()
    transcript.add("Neko'nun " + long)
    transcript.add("Neko'nun " + long)
    transcript.settle("Reponun " + long + " bir iki üç", atPause: true)
    #expect(transcript.text == "Neko'nun " + long + " bir iki üç")
}

/// A sentence that Whisper makes up for a moment does not replace the text.
@Test func anotherSentenceDoesNotReplaceTheText() {
    let long = (10..<24).map { "sözcük\($0)" }.joined(separator: " ")
    var transcript = LiveTranscript()
    transcript.add(long)
    transcript.add(long)
    let shown = transcript.text
    for _ in 0..<5 { transcript.add("İzlediğiniz için teşekkür ederim.") }
    #expect(transcript.text == shown)
}

/// A segment ends in the middle of what is shown, and its last word turns out to be another one:
/// the words after it belong to the next segment, and must not come twice.
@Test(arguments: ["düzelt", "güzel", "düzelt onu"])
func wordsAfterAnUnclearEndAreNotRepeated(end: String) {
    let first = "orada kısayolu yanlış yazmışsın galiba onu da", second = "sonra bana ne olduğunu kısaca anlat ve testleri"
    var transcript = LiveTranscript()
    for _ in 0..<2 { transcript.add("Bir de Neko dosyasını güncelle \(first) güzel \(second) çalıştır") }
    transcript.settle("Bir de readme dosyasını güncelle \(first) \(end).", atPause: true)
    for _ in 0..<3 { transcript.add("Sonra bana ne olduğunu kısaca anlat ve testleri çalıştır hemen şimdi") }
    #expect(transcript.text.lowercased().components(separatedBy: "sonra bana").count == 2, "\(transcript.text)")
    #expect(transcript.text.lowercased().contains(second))
}

/// A word far back changes from guess to guess, and the last word shown turns out to be another one.
@Test func textGoesOnWhenAlsoTheLastShownWordChanges() {
    let middle = "konuşmalarda bir yerden sonra yazmayı bırakıyor ve bunun neden olduğunu anlamak istiyorum sonra bunları alt alta koyup yavaşladığını"
    let rest = "bulman gerekiyor bence sorun ya ekran kartında ya da cümleler hiç bitmediği için".split(separator: " ").map(String.init)
    var transcript = LiveTranscript()
    for _ in 0..<2 { transcript.add("Sen de bunu ölçebilesin uzun \(middle) bulmam") }
    transcript.add("Sen de bunu ölçebilesin uzun \(middle) bulmam ge")
    for count in 2...rest.count {
        let far = count % 2 == 0 ? "ölçebilirsin" : "ölçesin"
        transcript.add("Sen de bunu \(far) uzun \(middle) " + rest[..<count].joined(separator: " ") + "...")
    }
    #expect(transcript.text == "Sen de bunu ölçebilesin uzun \(middle) " + rest.joined(separator: " "))
}

// MARK: - A beginning with many other words

private let tail = ["güneş", "batınca", "herkes", "eve", "döndü", "ve", "ışıkları", "yaktı", "sonra", "uzun", "uzun", "sohbet", "edip", "çay", "içti"]
private let wrongStart = "17-3 kervan yola çıkmış Dağ-Taşı'yı aşıyormuş hepsi birlikte neşeyle uzaktaki köye doğru gidiyormuş akşam olurken"
private let rightStart = "on yedi üç kervan yola koyulmuş dağları taşları aşarken hep beraber neşeyle uzaktaki şehre doğru gitmiş akşam olurken"

/// More than a third of the words shown are others in every later guess, too far back to correct.
/// The place where the text goes on is still certain.
@Test func textGoesOnAfterABeginningWithManyOtherWords() {
    var transcript = LiveTranscript(), before = "", deleted = 0
    for count in 1...tail.count {
        transcript.add((count < 4 ? wrongStart : rightStart) + " " + tail[..<count].joined(separator: " ") + "...")
        deleted = max(deleted, TextEdit(from: before, to: transcript.text).deletions)
        before = transcript.text
        if count > 6 { #expect(transcript.text.hasSuffix(tail[..<count].joined(separator: " ")), "\(count)") }
    }
    #expect(transcript.text == wrongStart + " " + tail.joined(separator: " "))
    #expect(deleted < 20)
    #expect(transcript.held == nil)
}

/// The same with a pair of common words that comes twice, before, in or after what is shown: no
/// passage twice, and none left out.
@Test(arguments: [
    "sonra bir de elma aldı ve eve doğru yürüdü sonra bir de süt aldı",
    "ve bir de baktı ki kapı açık ve bir de pencere kırık ve bir de çatı akıyor",
    "bir de ben bir de sen bir de o geldi bir de kardeşi geldi",
])
func commonWordsThatComeTwiceDoNotMisleadTheText(rest: String) {
    let words = rest.split(separator: " ").map(String.init)
    for change in 2..<words.count {
        var transcript = LiveTranscript()
        for count in 1...words.count {
            transcript.add((count < change ? wrongStart : rightStart) + " " + words[..<count].joined(separator: " ") + "...")
            // Behind for a while perhaps, but never anything else than the words in their order.
            let shown = transcript.text.split(separator: " ").map(String.init)
            for start in [wrongStart, rightStart] where transcript.text.hasPrefix(start + " ") {
                let mine = Array(shown.dropFirst(start.split(separator: " ").count))
                #expect(mine == Array(words.prefix(mine.count)), "changed at \(change), word \(count)")
            }
            #expect([wrongStart, rightStart].contains { transcript.text.hasPrefix($0) || $0.hasPrefix(transcript.text) }, "changed at \(change), word \(count)")
        }
        #expect(transcript.text.hasSuffix(rest) || transcript.held != nil, "changed at \(change)")
    }
}

/// A pair that comes twice in the guess, once of them where only the wrong words are shown.
@Test func pairWithTwoPlacesIsNoPlaceToGoOn() {
    let typed = "yanlış duyulmuş kelimeler burada duruyor hepsi de bambaşka şeyler söylüyor gibi sanki değil mi acaba bir de"
    let guess = "doğrusu şuydu bir de elma toplandı köydeki bahçeden sabahın erken saatinde kimse uyanmadan bir de süt alındı"
    #expect(LiveTypingPlan.joined(typed, with: guess, isCalm: true, isLive: true) == nil)
    // A longer stretch that comes only once is.
    #expect(LiveTypingPlan.joined(typed, with: guess.replacingOccurrences(of: "uyanmadan", with: "acaba"), isCalm: true, isLive: true)
        == typed + " süt alındı")
    // At the end of a dictation the strict rule stays.
    #expect(LiveTypingPlan.joined(typed, with: guess.replacingOccurrences(of: "uyanmadan", with: "acaba"), isCalm: true, limit: .max) == nil)
}

@Test func reasonIsKnownWhenNothingNewIsShown() {
    var transcript = LiveTranscript()
    for _ in 0..<2 { transcript.add(wrongStart + " " + tail[..<4].joined(separator: " ")) }
    #expect(transcript.held == nil)
    // Nothing in common: a sentence that Whisper has made up, longer than what is shown.
    let other = (0..<40).map { "başka\($0)" }
    for count in [36, 38, 40] { transcript.add(other[..<count].joined(separator: " ")) }
    #expect(transcript.held?.reason == .rejectedNoJoint)
    #expect((transcript.held?.behind ?? 0) > 100)
    transcript.add(other.joined(separator: " "))
    #expect(transcript.held?.reason == .guessNotGrowing)
    transcript.add(wrongStart + " " + tail[..<5].joined(separator: " "))
    transcript.add(wrongStart + " " + tail[..<6].joined(separator: " "))
    #expect(transcript.held == nil)
}

// MARK: - The final text of the beginning

private func settledTranscript() -> LiveTranscript {
    var transcript = LiveTranscript()
    transcript.settle("one two three four five six.", atPause: true, at: 100)
    transcript.settle("seven eight nine ten.", atPause: true, at: 200)
    return transcript
}

@Test func finalTextOfTheBeginningReplacesTheSegmentsFromTheFirstOtherWord() {
    var transcript = settledTranscript()
    transcript.fix("One two tree for five six. Seven eight", upTo: 150)
    // Case before the first other word stays as it was shown, and nothing is lost or doubled where it ends.
    #expect(transcript.text == "one two tree for five six. Seven eight nine ten.")
    transcript.add("eleven")
    transcript.add("eleven twelve")
    #expect(transcript.text == "one two tree for five six. Seven eight nine ten. eleven")
}

@Test func caseAndPunctuationAloneCorrectNothingFarBack() {
    var transcript = settledTranscript()
    transcript.fix("One, two three four five six! Seven eight", upTo: 150)
    #expect(transcript.text == "one two three four five six. seven eight nine ten.")
}

@Test func finalTextWaitsUntilTheSegmentsAreSettledThatFar() {
    var transcript = settledTranscript()
    transcript.fix("One two tree four five six. Seven eight nine ten. Eleven twelve", upTo: 250)
    #expect(transcript.text == "one two three four five six. seven eight nine ten.")
    transcript.settle("eleven twelve thirteen.", atPause: true, at: 300)
    #expect(transcript.text == "one two tree four five six. Seven eight nine ten. Eleven twelve thirteen.")
}

@Test func laterFinalTextKeepsWhatTheEarlierOneMade() {
    var transcript = settledTranscript()
    transcript.fix("One two tree for five six. Seven eight", upTo: 150)
    transcript.settle("eleven twelve thirteen.", atPause: true, at: 300)
    // Its last word is another one, so it ends one word earlier; "Eleven" alone is no reason to delete.
    transcript.fix("One two tree for five six. Seven eight nine ten. Eleven twelf", upTo: 250)
    #expect(transcript.text == "one two tree for five six. Seven eight nine ten. eleven twelve thirteen.")
}

@Test func endOfTheFinalTextIsNotTakenForTheSameWordsElsewhere() {
    var transcript = LiveTranscript()
    transcript.settle("alpha beta gamma", atPause: true, at: 100)
    transcript.settle("we go on and we go on then", atPause: true, at: 200)
    transcript.fix("alfa beta gamma we go on", upTo: 150)
    #expect(transcript.text == "alfa beta gamma we go on and we go on then")
}

@Test func withoutACommonEndNothingIsCorrected() {
    var transcript = settledTranscript()
    transcript.fix("something else entirely was said here and there", upTo: 150)
    #expect(transcript.text == "one two three four five six. seven eight nine ten.")
}

/// After a change of language the guesses have other words; the silence tells where the final text ends.
@Test func withoutEqualWordsTheSegmentThatEndsInTheSilenceIsTheEnd() {
    func corrected(quietFrom: Int?) -> String {
        var transcript = LiveTranscript()
        transcript.settle("one two three four five six.", atPause: true, at: 160_000)
        transcript.settle("seven eight nine ten.", atPause: true, at: 320_000)
        transcript.fix("uno dos tres cuatro", upTo: 170_000, quietFrom: quietFrom)
        return transcript.text
    }
    #expect(corrected(quietFrom: 155_000) == "uno dos tres cuatro seven eight nine ten.")
    // Nothing is taken for the end without the silence, or with a segment that ends outside it.
    #expect(corrected(quietFrom: nil) == "one two three four five six. seven eight nine ten.")
    #expect(corrected(quietFrom: 165_000) == "one two three four five six. seven eight nine ten.")
}

/// The piece may be settled before the next segment is: the one that ends in the silence is enough.
@Test func segmentThatEndsInTheSilenceNeedsNoLaterOne() {
    var transcript = LiveTranscript()
    transcript.settle("one two three.", atPause: true, at: 160_000)
    transcript.add("vier")
    transcript.add("vier fünf")
    transcript.fix("uno dos", upTo: 170_000, quietFrom: 150_000)
    #expect(transcript.text == "uno dos vier")
}

@Test func doubtedFinalTextIsNotUsedLater() {
    var transcript = settledTranscript()
    transcript.fix("One two tree four five six. Seven eight nine ten. Eleven twelve", upTo: 250)
    transcript.doubt()
    transcript.settle("eleven twelve thirteen.", atPause: true, at: 300)
    #expect(transcript.text == "one two three four five six. seven eight nine ten. eleven twelve thirteen.")
}

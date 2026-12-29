import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from filters import (
    clean_text, is_said, may_become_hallucination, repeats_itself, squeezes, within, without_credits,
    without_foreign_words, without_inventions, without_loops,
)


def seg(text, no_speech_prob, avg_logprob):
    return {"text": text, "no_speech_prob": no_speech_prob, "avg_logprob": avg_logprob}


class CleanTextTests(unittest.TestCase):
    def test_drops_no_speech_segments(self):
        segments = [seg("Merhaba", 0.1, -0.2), seg("Altyazı M.K.", 0.9, -1.5)]
        self.assertEqual(clean_text(segments), "Merhaba")

    def test_hallucination_only_returns_empty(self):
        self.assertEqual(clean_text([seg("Altyazı M.K.", 0.2, -0.5)]), "")

    def test_every_listed_hallucination_returns_empty(self):
        for text in (
            "ALTYAZI M.K.",
            "İzlediğiniz için teşekkürler!",
            "Abone olmayı unutmayın.",
            " Thank you.",
            "Thanks for watching!",
            "you",
        ):
            with self.subTest(text=text):
                self.assertEqual(clean_text([seg(text, 0.2, -0.5)]), "")

    def test_real_sentence_with_thank_you_kept(self):
        segments = [seg("Thank you for the review", 0.1, -0.3)]
        self.assertEqual(clean_text(segments), "Thank you for the review")

    def test_whitespace_collapsed(self):
        segments = [seg("  ls   -la  ", 0.1, -0.2), seg(" yap ", 0.1, -0.2)]
        self.assertEqual(clean_text(segments), "ls -la yap")

    def test_punctuation_alone_returns_empty(self):
        for text in (".", " ... ", "!", "- -"):
            self.assertEqual(clean_text([seg(text, 0.0, -0.5)]), "")
        self.assertEqual(clean_text([seg("3.", 0.0, -0.5)]), "3.")

    def test_no_segments_returns_empty(self):
        self.assertEqual(clean_text([]), "")

    def test_a_beginning_that_may_still_be_dropped_is_known(self):
        for text in ("Thank you.", "Thank", "Altyazı", "- -", "İzlediğiniz için"):
            self.assertTrue(may_become_hallucination(text), text)
        for text in ("", "Thank you for it", "Than", "Merhaba.", "3."):
            self.assertFalse(may_become_hallucination(text), text)


class CreditTests(unittest.TestCase):
    def test_credits_at_the_end_are_dropped(self):
        speech = seg(" Kontrol et.", 0.1, -0.2)
        self.assertEqual(without_credits([speech, seg(" Altyazı M.K.", 0.2, -0.5)]), [speech])
        self.assertEqual(without_credits([]), [])

    def test_credits_instead_of_unclear_speech_are_dropped(self):
        for text in ("İzlediğiniz için teşekkür ederim.", "Bu videoyu izlediğiniz için teşekkür ederim."):
            self.assertEqual(without_credits([seg(text, 0.0, -0.5)]), [])
        kept = without_credits([seg("Klima sesi ve kornalar İzlediğiniz için teşekkür ederim.", 0.0, -0.5)])
        self.assertEqual([segment["text"] for segment in kept], ["Klima sesi ve kornalar"])

    def test_thanks_that_somebody_dictates_are_in_the_final_text(self):
        self.assertTrue(clean_text([seg("İzlediğiniz için teşekkür ederim.", 0.0, -0.2)]))

    def test_what_people_say_is_kept(self):
        segments = [seg(" Altyazı M.K.", 0.1, -0.2), seg(" Kontrol et.", 0.1, -0.2), seg(" Thank you.", 0.1, -0.2)]
        self.assertEqual(without_credits(segments), segments)


class InventionTests(unittest.TestCase):
    """`speech` is what the detector heard in the window of a segment, in seconds."""

    def kept(self, text, speech):
        said = dict(seg(" Kontrol et.", 0.0, -0.2), seek=0)
        last = dict(seg(text, 0.0, -0.5), seek=2272)
        return len(without_inventions([said, last], lambda seek: 9.0 if seek == 0 else speech)) == 2

    def test_nothing_is_said_in_a_window_without_speech(self):
        for text in (" Altyazı M.K.", " Bunu da yaz."):
            self.assertFalse(self.kept(text, 0.0))

    def test_the_end_of_the_last_word_is_no_thank_you(self):
        for text in (" Altyazı M.K.", " Thank you.", " İzlediğiniz için teşekkür ederim."):
            self.assertFalse(self.kept(text, 0.2))
            self.assertTrue(self.kept(text, 0.6))

    def test_thanks_have_to_fit_the_speech(self):
        thanks = "İzlediğiniz için teşekkür ederim."
        self.assertEqual([is_said(thanks, speech, 0.9) for speech in (0.2, 1.6, 9)], [False, True, False])
        self.assertFalse(is_said(thanks, 2.0, 0.02))  # a hum
        self.assertTrue(is_said("Thank you.", 0.5, 0.6))
        self.assertTrue(is_said("Kontrol et.", 9, 0.0))

    def test_a_short_last_word_is_kept(self):
        self.assertTrue(self.kept(" Evet.", 0.1))


class LoopTests(unittest.TestCase):
    def test_a_loop_is_cut_down_to_its_first_round(self):
        for text, kept in (
            ("Kapıyı açtım ve baktım" + " kar" * 60, "Kapıyı açtım ve baktım kar"),
            ("We bought bread." + " The shop is open." * 20 + " The shop", "We bought bread. The shop is open."),
            ("Kapıda" + " kar" * 60 + " var mı", "Kapıda kar var mı"),
        ):
            self.assertEqual(without_loops(text, 4.0), kept)

    def test_what_can_have_been_said_is_never_shortened(self):
        for text, speech in (
            ("Hayır hayır hayır hayır, öyle değil.", 2.0),
            ("Kod 0 0 0 0 7", 1.5),
            ("0 0 0 0 0 0 0 0 0 0", 2.0),
            ("evet evet evet evet evet evet evet evet", 1.2),
            ("The shop is open. " * 9, 9.0),
            # Too many words for the time, but no loop of many rounds.
            ("0 5 3 2 0 0 0 0 1 1 1 1 7 7 7 7", 0.5),
        ):
            self.assertEqual(without_loops(text, speech), " ".join(text.split()))

    def test_squeezing(self):
        self.assertTrue(squeezes("and the shop is open every day, " * 9))
        self.assertFalse(squeezes("Önce tabloları kontrol et, sonra eksik satırları bul."))

    def test_segments_after_the_end_of_the_audio_are_dropped(self):
        segments = [dict(seg("a", 0, 0), start=0.0), dict(seg("b", 0, 0), start=4.7), dict(seg("c", 0, 0), start=5.2)]
        self.assertEqual([s["text"] for s in within(segments, 5.0)], ["a", "b"])


class ScriptTests(unittest.TestCase):
    def kept(self, text, languages=("tr", "en")):
        return without_foreign_words(text, languages)

    def test_signs_are_no_foreign_letters(self):
        for text in (
            "Gecikme 5 µs.", "Sıcaklık 20 ºC oldu.", "1ª sınıf", "π sayısı 3,14.", "10 kΩ ve 5 Ω", "α ile β", "Δt küçük",
            "Hawaiʻi", "Saat 06.30, 5 € ve %3!", "Straße, naïve", "", "→ …", "x² №5",
        ):
            self.assertEqual(self.kept(text), (text, True), text)

    def test_a_single_foreign_word_costs_only_itself(self):
        text = "Önce tabloları kontrol et, привет sonra satırları bul."
        self.assertEqual(self.kept(text), ("Önce tabloları kontrol et, sonra satırları bul.", True))

    def test_many_foreign_letters_are_not_to_be_trusted(self):
        for text, rest in (("уд", ""), ("Bugün привет мир", "Bugün"), ("我们", ""), ("ok 안녕하세요", "ok"), ("Καλημέρα", "")):
            self.assertEqual(self.kept(text), (rest, False), text)

    def test_other_scripts_of_the_user_are_not_foreign(self):
        self.assertEqual(self.kept("привет", ("en", "ru")), ("привет", True))


class RepetitionTests(unittest.TestCase):
    def test_three_words_said_twice(self):
        self.assertTrue(repeats_itself("Kontrol et, sonra bak. kontrol et sonra"))
        self.assertTrue(repeats_itself("ve ... ... ... ... ..."))
        self.assertTrue(repeats_itself("bana sor. A- A- A- A-"))

    def test_ordinary_text(self):
        for text in ("", "bir", "bir iki", "bir bir bir", "the rest of the report and the rest", "çok çok iyi"):
            self.assertFalse(repeats_itself(text), text)


if __name__ == "__main__":
    unittest.main()

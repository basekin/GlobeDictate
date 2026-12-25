import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from filters import choose_language, clean_text, without_credits, repeats_itself


def seg(text, no_speech_prob, avg_logprob):
    return {"text": text, "no_speech_prob": no_speech_prob, "avg_logprob": avg_logprob}


class ChooseLanguageTests(unittest.TestCase):
    def test_choose_language_prefers_higher_of_tr_en(self):
        self.assertEqual(choose_language({"tr": .2, "en": .5, "az": .9}), "en")

    def test_choose_language_defaults_tr(self):
        self.assertEqual(choose_language({"ja": .9}), "tr")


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

    def test_no_segments_returns_empty(self):
        self.assertEqual(clean_text([]), "")


class CreditTests(unittest.TestCase):
    def test_credits_at_the_end_are_dropped(self):
        speech = seg(" Kontrol et.", 0.1, -0.2)
        self.assertEqual(without_credits([speech, seg(" Altyazı M.K.", 0.2, -0.5)]), [speech])
        self.assertEqual(without_credits([]), [])

    def test_what_people_say_is_kept(self):
        segments = [seg(" Altyazı M.K.", 0.1, -0.2), seg(" Kontrol et.", 0.1, -0.2), seg(" Thank you.", 0.1, -0.2)]
        self.assertEqual(without_credits(segments), segments)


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

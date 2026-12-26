import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from languages import clear_language, languages_of, likeliest

THREE = ("tr", "en", "de")


class LanguageTests(unittest.TestCase):
    def test_only_allowed_languages_count(self):
        self.assertEqual(likeliest({"tr": 0.2, "en": 0.5, "az": 0.9}), "en")
        self.assertEqual(likeliest({"ja": 0.9}), "tr")
        self.assertEqual(likeliest({"en": 0.1, "de": 0.9}), "en")
        self.assertEqual(likeliest({"en": 0.1, "de": 0.9}, THREE), "de")

    def test_a_hum_or_a_short_sound_is_not_clear(self):
        self.assertIsNone(clear_language({"en": 0.65, "tr": 0.01}, 4))
        self.assertIsNone(clear_language({"en": 0.99}, 1.5))
        self.assertEqual(clear_language({"en": 0.99}, 2), "en")

    def test_two_likely_languages_are_not_clear(self):
        self.assertIsNone(clear_language({"en": 0.88, "tr": 0.11}, 5))
        self.assertIsNone(clear_language({"en": 0.88, "de": 0.11}, 5, THREE))
        self.assertEqual(clear_language({"en": 0.88, "de": 0.11}, 5), "en")

    def test_a_language_that_is_not_allowed_is_never_clear(self):
        self.assertIsNone(clear_language({"de": 0.98, "en": 0.01}, 5))

    def test_unclear_stretches_follow_their_neighbours(self):
        hum, turkish, english, german = ({"en": 0.6}, 1), ({"tr": 1.0}, 5), ({"en": 1.0}, 5), ({"de": 1.0}, 5)
        accent = ({"tr": 0.6, "en": 0.35}, 5)
        for given, before, allowed, expected in (
            ([hum, turkish, hum, turkish, english, accent, english], None, ("tr", "en"), (["tr"] * 4 + ["en"] * 3, 7)),
            # Between two languages the likelier one of them counts.
            ([turkish, hum, english, accent, turkish], None, ("tr", "en"), (["tr", "en", "en", "tr", "tr"], 5)),
            ([hum, turkish], "en", ("tr", "en"), (["en", "tr"], 2)),
            ([turkish, hum, accent], None, ("tr", "en"), (["tr"] * 3, 1)),
            ([hum, ({"tr": 0.5}, 9)], None, ("tr", "en"), (["tr", "tr"], 0)),
            ([hum], "tr", ("tr", "en"), (["tr"], 0)),
            ([german, hum, english], None, THREE, (["de", "en", "en"], 3)),
            ([], None, THREE, ([], 0)),
        ):
            self.assertEqual(languages_of(given, before, allowed), expected)


if __name__ == "__main__":
    unittest.main()

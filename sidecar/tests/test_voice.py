import sys
import tempfile
import unittest
import unittest.mock
import wave
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import numpy as np

from voice import FRAME, LONGEST_PAUSE, LONGEST_PIECE, LONGEST_STRETCH, MARGIN, SAMPLE_RATE, SHORTEST_SPEECH, WEIGHTS, VoiceDetector, pieces, spoken_part, spoken_parts, stretches

FIXTURES = Path(__file__).resolve().parent / "fixtures"


def fixture(name):
    with wave.open(str(FIXTURES / name)) as wav:
        return np.frombuffer(wav.readframes(wav.getnframes()), "<i2").astype(np.float32) / 32768


def noise(seconds, level, slope=0.0):
    """White noise, or with a slope of 1 pink and of 2 brown noise."""
    count = int(seconds * SAMPLE_RATE)
    spectrum = np.fft.rfft(np.random.default_rng(1).normal(size=count))
    spectrum *= np.maximum(np.fft.rfftfreq(count, 1 / SAMPLE_RATE), 20) ** (-slope / 2)
    samples = np.fft.irfft(spectrum, count)
    return (samples * level / np.sqrt(np.mean(samples**2))).astype(np.float32)


class DetectorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.detector = VoiceDetector()

    def test_agrees_with_the_original(self):
        # The same file in onnxruntime with silero_vad.onnx: the first and the last frames.
        original = [0.4571, 0.9933, 0.9932, 0.9916, 1.0, 1.0, 0.9999, 0.9998, 0.9994, 0.9981, 0.9866, 0.8668]
        ours = self.detector.raw_probabilities(fixture("tr.wav"))
        self.assertEqual(len(ours), 88)
        np.testing.assert_allclose([*ours[:4], *ours[-8:]], original, atol=1e-4)

    def test_noise_is_no_speech(self):
        for slope in (0, 1, 2):
            for level in (0.005, 0.04):
                with self.subTest(slope=slope, level=level):
                    self.assertIsNone(spoken_part(self.detector.probabilities(noise(4, level, slope))))

    def test_the_middle_of_a_sound_is_no_speech(self):
        # Chords with an echo of a voice in their sound: heard from the middle, some passed for speech.
        time = np.arange(6 * SAMPLE_RATE) / SAMPLE_RATE
        alarms = 0
        for base in (330, 370, 415, 460):
            tones = sum(np.sin(2 * np.pi * f * k * time) / k**0.8 / (1 + (f * k / 700) ** 2)
                        for f in (base, base * 1.26) for k in range(1, 12))
            horn = (0.01 * tones * (time % 1.5 < 1)).astype(np.float32) + noise(6, 0.0015, 2)
            for start in range(0, len(horn) - 8000, 3200):
                alarms += spoken_part(self.detector.probabilities(horn[start : start + 8000])) is not None
        self.assertEqual(alarms, 0)

    def test_speech_is_found_within_noise(self):
        speech = fixture("en.wav")
        speech = speech * 0.05 / np.sqrt(np.mean(speech**2))
        audio = np.concatenate([np.zeros(2 * SAMPLE_RATE), speech, np.zeros(2 * SAMPLE_RATE)])
        audio = (audio + noise(len(audio) / SAMPLE_RATE, 0.015, 1)).astype(np.float32)
        found = spoken_part(self.detector.probabilities(audio))
        start, end = found.start * FRAME / SAMPLE_RATE, found.stop * FRAME / SAMPLE_RATE
        margin = MARGIN * FRAME / SAMPLE_RATE
        self.assertTrue(-0.1 <= start + margin - 2 <= 0.1, start)
        self.assertTrue(-0.2 <= end - margin - 2 - len(speech) / SAMPLE_RATE <= 0.2, end)

    def test_any_length(self):
        for count, frames in ((0, 0), (1, 1), (512, 1), (513, 2)):
            self.assertEqual(len(self.detector.probabilities(np.zeros(count, np.float32))), frames)

    def test_long_recordings_are_heard_as_a_whole(self):
        audio = np.tile(fixture("tr.wav"), 14)  # over 1000 frames
        whole = self.detector.probabilities(audio)
        with unittest.mock.patch("voice._PART", 10_000):
            np.testing.assert_allclose(whole, self.detector.probabilities(audio), atol=1e-5)

    def test_changed_weights_are_refused(self):
        with tempfile.TemporaryDirectory() as folder:
            copy = Path(folder) / "weights"
            copy.write_bytes(WEIGHTS.read_bytes()[:-1] + b"x")
            with self.assertRaises(ValueError):
                VoiceDetector(copy)


class SpokenPartTests(unittest.TestCase):
    def frames(self, *runs):
        return np.concatenate([np.full(count, value, np.float32) for value, count in runs])

    def test_short_sounds_are_no_speech(self):
        knock = (0.9, SHORTEST_SPEECH - 1)
        self.assertIsNone(spoken_part(self.frames((0, 20), knock, (0, 5), knock, (0, 20))))
        self.assertIsNone(spoken_part(self.frames((0.9, 1))))
        self.assertIsNone(spoken_part(np.zeros(0)))

    def test_noise_around_the_speech_is_left_out(self):
        audio = self.frames((0, 50), (0.9, 10), (0, 30), (0.9, SHORTEST_SPEECH), (0, 50))
        self.assertEqual(spoken_part(audio), range(50 - MARGIN, 90 + SHORTEST_SPEECH + MARGIN))

    def test_nothing_is_kept_beyond_the_recording(self):
        self.assertEqual(spoken_part(self.frames((0.9, 10))), range(0, 10))

    def test_long_stretches_without_speech_are_left_out(self):
        long, short = LONGEST_PAUSE + 1, LONGEST_PAUSE
        audio = self.frames((0, 40), (0.9, 10), (0, short), (0.9, 10), (0, long), (0.9, 10), (0, 40))
        second = 40 + 10 + short + 10 + long
        self.assertEqual(
            spoken_parts(audio), [range(40 - MARGIN, second - long + MARGIN), range(second - MARGIN, second + 10 + MARGIN)]
        )
        self.assertEqual(spoken_parts(np.zeros(500)), [])


class StretchTests(unittest.TestCase):
    def check(self, probabilities, found, longest):
        self.assertEqual(found[0].start, 0)
        self.assertEqual(found[-1].stop, len(probabilities))
        for one, next in zip(found, found[1:]):
            self.assertEqual(one.stop, next.start)
        self.assertTrue(all(0 < len(piece) <= longest for piece in found))

    def test_cuts_lie_in_the_middle_of_pauses(self):
        audio = np.concatenate([np.full(200, 0.9), np.zeros(20)] * 12)
        found = stretches(audio)
        self.check(audio, found, LONGEST_STRETCH)
        self.assertEqual({piece.stop % 220 for piece in found[:-1]}, {210})

    def test_the_last_seconds_are_cut_as_well(self):
        audio = np.full(230, 0.9)  # under 8 s
        audio[100:112] = 0
        self.assertEqual(stretches(audio), [range(0, 106), range(106, 230)])
        audio[100:] = 0  # the end is no pause between two sentences
        self.assertEqual(stretches(audio), [range(0, 230)])
        audio = np.full(150, 0.9)
        audio[120:130] = 0  # what follows is too short for a stretch
        self.assertEqual(stretches(audio), [range(0, 150)])

    def test_steady_speech_is_cut_where_it_is_least_likely(self):
        self.assertEqual(stretches(np.full(100, 0.9)), [range(0, 100)])
        audio = np.full(1000, 0.9)
        audio[200] = 0.4
        self.check(audio, stretches(audio), LONGEST_STRETCH)
        self.assertTrue(abs(stretches(audio)[0].stop - 200) < 10)

    def test_what_comes_later_does_not_move_the_first_cuts(self):
        audio = np.random.default_rng(1).random(3000)
        whole = stretches(audio)
        for end in (900, 1700, 2600):
            some = stretches(audio[:end])
            self.assertEqual(some[:-2], whole[: len(some) - 2])

    def test_stretches_of_one_language_are_joined(self):
        audio = np.concatenate([np.full(200, 0.9), np.zeros(20)] * 12)
        found = stretches(audio)
        one = pieces(found, ["tr"] * len(found), audio)
        self.check(audio, [piece for piece, _ in one], LONGEST_PIECE)
        self.assertEqual(len(one), 4)
        self.assertEqual(pieces(found[:3], ["tr"] * 3, audio), [(range(0, found[2].stop), "tr")])

    def test_a_change_of_language_ends_a_piece(self):
        audio = np.concatenate([np.full(200, 0.9), np.zeros(20)] * 5)
        found = stretches(audio)
        self.assertEqual(len(found), 5)
        joined = pieces(found, ["tr", "tr", "en", "tr", "tr"], audio)
        self.assertEqual([(piece.start, piece.stop, language) for piece, language in joined],
                         [(0, 430, "tr"), (430, 650, "en"), (650, 1100, "tr")])

    def test_a_long_piece_ends_in_its_longest_pause(self):
        audio = np.concatenate([np.full(200, 0.9), np.zeros(20)] * 5)
        audio[600:660] = 0
        found = stretches(audio)
        joined = pieces(found, ["tr"] * len(found), audio)
        self.assertTrue(600 < joined[0][0].stop < 660, joined)


if __name__ == "__main__":
    unittest.main()

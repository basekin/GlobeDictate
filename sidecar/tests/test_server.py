import ctypes
import importlib.util
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
import wave
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

SERVER = Path(__file__).resolve().parent.parent / "whisper_server.py"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
MODEL = "mlx-community/whisper-large-v3-turbo"
READY_TIMEOUT = 90
REPLY_TIMEOUT = 30
# The packaged app has no ffmpeg on PATH, so neither does the server under test.
ENVIRONMENT = {**os.environ, "PATH": "/usr/bin:/bin"}


def server_command(model):
    return [sys.executable, "-I", str(SERVER), "--model", model]


def footprint(pid):
    """The memory that Activity Monitor shows, with that of the graphics card, in bytes."""
    usage = (ctypes.c_uint64 * 64)()
    if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(pid, 4, ctypes.byref(usage)) != 0:
        raise OSError("no such process")
    return usage[9]


class ServerProcess:
    def __init__(self):
        self.stderr = tempfile.TemporaryFile()
        self.process = subprocess.Popen(
            server_command(MODEL),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self.stderr,
            env=ENVIRONMENT,
        )
        self.lines = queue.Queue()
        self.reader = threading.Thread(target=self._read_lines, daemon=True)
        self.reader.start()

    def _read_lines(self):
        for line in self.process.stdout:
            self.lines.put(line)

    def next_reply(self, timeout=REPLY_TIMEOUT):
        return json.loads(self.lines.get(timeout=timeout).decode("utf-8"))

    def send_raw(self, line):
        self.process.stdin.write(line + b"\n")
        self.process.stdin.flush()
        return self.next_reply()

    def transcribe(self, wav, request_id=1):
        return self.send_raw(json.dumps({"id": request_id, "wav": str(wav)}).encode())

    def log(self):
        self.stderr.seek(0)
        return self.stderr.read().decode("utf-8")

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()
        self.reader.join()
        self.process.stdin.close()
        self.process.stdout.close()
        self.stderr.close()


@unittest.skipUnless(importlib.util.find_spec("mlx_whisper"), "needs the sidecar venv")
class WhisperServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ServerProcess()
        cls.addClassCleanup(cls.server.close)
        assert cls.server.next_reply(READY_TIMEOUT) == {"ready": True}

    def assert_still_answers(self):
        self.assertEqual(self.server.transcribe(FIXTURES / "silence.wav")["text"], "")

    def test_turkish_speech(self):
        reply = self.server.transcribe(FIXTURES / "tr.wav", 42)
        self.assertEqual(set(reply), {"id", "text", "lang", "ms"})
        self.assertEqual(reply["id"], 42)
        self.assertEqual(reply["lang"], "tr")
        self.assertIn("test", reply["text"].lower())
        self.assertIs(type(reply["ms"]), int)
        self.assertLess(reply["ms"], 2000)

    def test_english_speech(self):
        reply = self.server.transcribe(FIXTURES / "en.wav")
        self.assertEqual(reply["lang"], "en")
        self.assertIn("tests", reply["text"].lower())

    def test_languages_do_not_leak_into_each_other(self):
        replies = [
            self.server.transcribe(FIXTURES / f"{name}.wav") for name in ("tr", "en", "tr")
        ]
        self.assertEqual([reply["lang"] for reply in replies], ["tr", "en", "tr"])
        self.assertEqual(replies[0]["text"], replies[2]["text"])
        self.assertNotEqual(replies[0]["text"], replies[1]["text"])

    def test_partial_request_is_quick_and_keeps_the_given_language(self):
        request = {"id": 5, "wav": str(FIXTURES / "tr.wav"), "partial": True, "lang": "tr"}
        reply = self.server.send_raw(json.dumps(request).encode())
        self.assertEqual(set(reply), {"id", "text", "lang", "ms", "clear"})
        self.assertEqual((reply["id"], reply["lang"], reply["clear"]), (5, "tr", True))
        self.assertIn("test", reply["text"].lower())
        self.assertLess(reply["ms"], 1000)

    def test_final_request_right_after_a_guess_gets_its_full_answer(self):
        wav = str(FIXTURES / "tr.wav")
        expected = self.server.transcribe(wav)["text"]
        for request in ({"id": 21, "wav": wav, "partial": True}, {"id": 22, "wav": wav}):
            self.server.process.stdin.write(json.dumps(request).encode() + b"\n")
        self.server.process.stdin.flush()
        guess, final = self.server.next_reply(), self.server.next_reply()
        self.assertEqual((guess["id"], final["id"], final["text"]), (21, 22, expected))
        self.assertEqual(guess["text"], "")

    def test_unknown_hint_is_ignored(self):
        request = {"id": 5, "wav": str(FIXTURES / "en.wav"), "partial": True, "lang": "de"}
        self.assertEqual(self.server.send_raw(json.dumps(request).encode())["lang"], "en")

    def test_silence_returns_empty_text(self):
        self.assertEqual(self.server.transcribe(FIXTURES / "silence.wav")["text"], "")

    def test_noise_returns_no_text_and_a_guess_says_that_nobody_speaks(self):
        import numpy as np

        with tempfile.TemporaryDirectory() as folder:
            wav = Path(folder) / "noise.wav"
            # Without the voice detector Whisper hears "so" and "Let's ..." in it.
            samples = np.random.default_rng(1).normal(scale=0.012, size=4 * 16000) * 32768
            with wave.open(str(wav), "wb") as file:
                file.setparams((1, 2, 16000, 0, "NONE", ""))
                file.writeframes(samples.astype("<i2").tobytes())
            final = self.server.transcribe(wav)
            request = {"id": 6, "wav": str(wav), "partial": True, "lang": "tr"}
            guess = self.server.send_raw(json.dumps(request).encode())
        self.assertEqual((final["text"], final["lang"]), ("", None))
        self.assertEqual((guess["text"], guess["lang"]), (" ", None))
        self.assertLess(guess["ms"], 40)

    def test_memory_does_not_grow_with_every_new_length(self):
        import numpy as np

        with wave.open(str(FIXTURES / "tr.wav")) as wav:
            speech = np.frombuffer(wav.readframes(wav.getnframes()), "<i2")
        # Each number of samples and of words needs buffers of other sizes, and MLX keeps them all.
        with tempfile.TemporaryDirectory() as folder:
            wav = Path(folder) / "growing.wav"
            for index in range(1, 31):
                with wave.open(str(wav), "wb") as file:
                    file.setparams((1, 2, 16000, 0, "NONE", ""))
                    file.writeframes(np.resize(speech, index * 7000).tobytes())
                request = {"id": index, "wav": str(wav), "partial": True, "lang": "tr"}
                self.server.send_raw(json.dumps(request).encode())
            speaking = footprint(self.server.process.pid)
            self.server.transcribe(wav)
            time.sleep(1)
        self.assertLess(speaking, 2.8e9)
        self.assertLess(footprint(self.server.process.pid), 2.3e9)

    def test_missing_file_returns_error_and_server_survives(self):
        reply = self.server.transcribe("/nonexistent/missing.wav", 7)
        self.assertEqual(reply["id"], 7)
        self.assertIn("error", reply)
        self.assert_still_answers()

    def test_malformed_requests_each_get_one_error(self):
        for line, expected_id in (
            (b"{not json", None),
            (b"", None),
            (b"\xff\xfe\xff", None),
            (b"[1]", None),
            (b'{"wav": "/x.wav"}', None),
            (b'{"id": 3}', 3),
            (b'{"id": "\\ud800", "wav": 5}', "\ud800"),
        ):
            with self.subTest(line=line):
                reply = self.server.send_raw(line)
                self.assertEqual(reply["id"], expected_id)
                self.assertIn("error", reply)
        self.assert_still_answers()

    def test_other_audio_formats_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            for channels, width, rate in ((2, 2, 16000), (1, 1, 16000), (1, 2, 44100)):
                with self.subTest(channels=channels, width=width, rate=rate):
                    path = Path(directory) / "other.wav"
                    with wave.open(str(path), "wb") as wav:
                        wav.setnchannels(channels)
                        wav.setsampwidth(width)
                        wav.setframerate(rate)
                        wav.writeframes(bytes(channels * width * 1600))
                    self.assertIn("error", self.server.transcribe(path))

    def test_empty_recording_returns_empty_text(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "empty.wav"
            with wave.open(str(path), "wb") as wav:
                wav.setnchannels(1)
                wav.setsampwidth(2)
                wav.setframerate(16000)
            self.assertEqual(self.server.transcribe(path)["text"], "")

    def test_transcript_is_not_logged(self):
        reply = self.server.transcribe(FIXTURES / "en.wav")
        self.assertTrue(reply["text"])
        self.assertNotIn(reply["text"], self.server.log())


class RequestsTests(unittest.TestCase):
    def requests(self, *lines):
        import io

        from whisper_server import Requests

        requests = Requests(io.BytesIO(b"".join(json.dumps(line).encode() + b"\n" for line in lines)))
        requests._thread.join()
        return requests

    def test_only_a_guess_that_is_next_is_taken_out_of_turn(self):
        guess, preparation, final = {"id": 1, "partial": True}, {"id": 2, "prepare": 0}, {"id": 3}
        requests = self.requests(preparation, guess, guess, final, guess)
        lines = iter(requests)
        self.assertEqual(json.loads(next(lines)), preparation)
        self.assertTrue(requests.is_final_waiting())
        self.assertEqual([json.loads(requests.take_guess()) for _ in range(2)], [guess, guess])
        self.assertIsNone(requests.take_guess())
        self.assertEqual(json.loads(next(lines)), final)
        self.assertFalse(requests.is_final_waiting())
        self.assertEqual(json.loads(next(lines)), guess)
        self.assertEqual(list(lines), [])
        self.assertIsNone(requests.take_guess())


@unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the sidecar venv")
class TranscriberTests(unittest.TestCase):
    """The rules around Whisper, with a stand-in for it. The samples tell their frame, so that it is
    known what Whisper hears; `speech` is what the detector hears, and `heard` the languages."""

    def setUp(self):
        import numpy as np
        from whisper_server import CachedEncoder, InterruptibleDecoder, Transcriber

        self.encoded = []
        self.requests = []
        self.speech = np.ones(4000)
        self.heard = lambda first, last: {"tr": 1.0}
        self.text = lambda first, last, options: "bir iki"
        self.window = np.ones((1, 3000, 1))

        def encode(mel):
            # As mlx_whisper: one position for every two frames.
            assert mel.shape[1] == 2 * len(encode._positional_embedding)
            self.encoded.append(mel)
            return mel * 2

        encode._positional_embedding = np.zeros((1500, 1))
        self.encoder = CachedEncoder(encode, lambda a, b: np.all(a == b))
        # Without __init__, which loads the model.
        self.transcriber = Transcriber.__new__(Transcriber)
        self.transcriber._model = types.SimpleNamespace(
            encoder=self.encoder, decoder=InterruptibleDecoder(lambda: None)
        )
        self.transcriber._model_name = "fake"
        self.transcriber._allowed = ("tr", "en")
        self.transcriber._prepared = []
        self.transcriber._voice = types.SimpleNamespace(probabilities=self.detect)
        self.transcriber._language_probabilities = self.language
        self.transcriber._languages_heard = lambda stretches: [self.heard(*self.frames(one)) for one in stretches]
        self.transcriber._mlx_whisper = types.SimpleNamespace(transcribe=self.decode)

    def audio(self, frames, first=0):
        import numpy as np

        return np.repeat(np.arange(first, first + frames) + 1, 512)  # 0 is silence that was put before

    def frames(self, samples):
        real = samples[samples > 0]
        return int(real[0]) - 1, int(real[-1])

    def detect(self, samples):
        first, last = self.frames(samples)
        return self.speech[first:last]

    def language(self, samples):
        self.encoder(self.window)
        return self.heard(*self.frames(samples))

    def decode(self, samples, language, **options):
        first, last = self.frames(samples)
        self.requests.append((first, last, language, options))
        self.encoder(self.window)
        self.transcriber._model.decoder()
        text = self.text(first, last, options)
        while text is None:
            self.encoder(self.window)
        segment = {"seek": 0, "start": 0.0, "end": 1.0, "no_speech_prob": 0.0, "avg_logprob": -0.2}
        return {"segments": [segment | {"text": text}]}

    def assert_forgotten(self):
        self.assertIsNone(self.encoder._mel)
        self.assertIsNone(self.encoder._features)

    # Guesses

    def test_a_guess_decodes_once_with_a_limit(self):
        guess = self.transcriber.guess(self.audio(60))
        self.assertEqual(guess, ("bir iki", "tr", False))  # under 2 s of speech
        self.assertEqual(self.transcriber.guess(self.audio(80)), ("bir iki", "tr", True))
        (_, _, _, options), _ = self.requests
        self.assertEqual(options["temperature"], 0.0)
        self.assertLess(options["sample_len"], 100)
        self.assert_forgotten()

    def test_the_language_changes_only_if_another_is_clear(self):
        audio = self.audio(80)
        for heard, language, is_clear in (
            ({"tr": 0.02, "en": 0.65}, "tr", False),  # a hum
            ({"tr": 0.6, "en": 0.35}, "tr", False),
            ({"tr": 0.01, "en": 0.98}, "en", True),
            ({"tr": 0.01, "en": 0.02, "de": 0.97}, "tr", False),
        ):
            self.heard = lambda first, last: heard
            self.assertEqual(self.transcriber.guess(audio, "tr")[1:], (language, is_clear))
        self.transcriber._allowed = ("tr", "en", "de")
        self.assertEqual(self.transcriber.guess(audio, "tr")[1:], ("de", True))
        self.assertEqual(self.transcriber.guess(self.audio(30), "xx")[1:], ("de", False))

    def test_a_short_guess_uses_the_short_window_and_a_loop_gets_the_long_one(self):
        self.text = lambda first, last, options: "The shop is open on Monday. But the shop is open today."
        self.assertTrue(self.transcriber.guess(self.audio(100)).text)
        self.assertEqual([mel.shape[1] for mel in self.encoded], [1500, 3000])
        self.encoded.clear()
        self.transcriber.guess(self.audio(300))
        self.assertEqual([mel.shape[1] for mel in self.encoded], [3000])

    def test_a_loop_at_the_end_does_not_cost_the_words_before(self):
        self.text = lambda first, last, options: "Kapıyı açtım ve baktım" + " kar" * 90
        self.assertEqual(self.transcriber.guess(self.audio(100)).text, "Kapıyı açtım ve baktım kar")

    def test_foreign_letters_are_never_shown(self):
        self.text = lambda first, last, options: "Şimdi перевод"
        self.assertEqual(self.transcriber.guess(self.audio(100)).text, "")
        # But what else there is of a final text is not lost.
        self.assertEqual(self.transcriber.final(self.audio(100))[0], "Şimdi")
        self.text = lambda first, last, options: "Şimdi перевод" if options["without_timestamps"] else "Şimdi çeviri"
        self.assertEqual(self.transcriber.final(self.audio(100))[0], "Şimdi çeviri")
        self.text = lambda first, last, options: "Gecikme 5 µs."
        self.assertEqual(self.transcriber.final(self.audio(100))[0], "Gecikme 5 µs.")

    def test_repeated_words_and_digits_stay(self):
        for text in ("Hayır hayır hayır hayır, öyle değil.", "Kod 0 0 0 0 7"):
            self.text = lambda first, last, options: text
            self.assertEqual(self.transcriber.final(self.audio(80))[0], text)
            self.assertEqual(self.transcriber.guess(self.audio(80)).text, text)

    def test_only_the_beginning_of_a_long_recording_is_looked_at_while_preparing(self):
        import numpy as np

        self.speech = np.ones(9000)
        audio = self.sentences(40)
        looked = []
        self.heard = lambda first, last: looked.append(last) or {"tr": 1.0}
        self.assertGreater(self.transcriber.prepare(audio, 0), 0)
        self.assertLess(max(looked), 71 * 16000 / 512)
        # A long silence before the speech does not count.
        looked.clear()
        self.speech[:3000] = 0
        self.assertGreater(self.transcriber.prepare(audio, 0), 3000 * 512)

    def test_short_words_are_judged_together(self):
        """Alone, "evet" and "tamam" sound English to the model."""
        self.speech[:200] = 0
        self.speech[20:35] = self.speech[150:165] = 1
        self.heard = lambda first, last: {"tr": 0.9} if last - first > 150 else {"en": 0.5, "tr": 0.3}
        self.transcriber.final(self.audio(200))
        self.assertEqual({language for _, _, language, _ in self.requests}, {"tr"})

    def test_only_a_guess_is_given_up(self):
        self.assertEqual(self.transcriber.guess(self.audio(100), "en", lambda: True).text, "")
        self.assert_forgotten()
        self.assertEqual(self.transcriber.final(self.audio(100)), ("bir iki", "tr"))

    def test_a_guess_that_stands_still_ends(self):
        """mlx_whisper starts the same window again for ever if a decoded text ends at its start."""
        self.text = lambda first, last, options: None
        self.assertEqual(self.transcriber.guess(self.audio(100)).text, "")
        self.assert_forgotten()

    def test_a_whisper_is_left_to_the_final_text(self):
        self.speech[:] = 0.4
        self.assertEqual(self.transcriber.guess(self.audio(20)), (" ", None, False))
        self.assertEqual(self.transcriber.final(self.audio(20))[0], "bir iki")

    def test_whisper_hears_only_the_part_with_speech(self):
        from voice import MARGIN

        self.speech[:] = 0
        self.transcriber.guess(self.audio(200))
        self.assertEqual(self.transcriber.final(self.audio(200)), ("", None))
        self.assertEqual(self.requests, [])
        self.speech[90:100] = 1
        self.transcriber.guess(self.audio(200))
        self.transcriber.final(self.audio(200))
        self.assertEqual([request[:2] for request in self.requests], [(90 - MARGIN, 100 + MARGIN)] * 2)

    # Final texts

    def sentences(self, count, length=200, pause=20):
        for index in range(1, count + 1):
            self.speech[index * length - pause : index * length] = 0
        return self.audio(count * length)

    def test_a_final_text_is_decoded_in_pieces_that_fit_a_window(self):
        audio = self.sentences(9)
        self.text = lambda first, last, options: f"{first}-{last}"
        self.assertEqual(self.transcriber.final(audio), ("0-790 790-1590 1590-1800", "tr"))
        self.assertTrue(all(options["without_timestamps"] for _, _, _, options in self.requests))
        self.assert_forgotten()

    def test_each_stretch_has_its_language(self):
        audio = self.sentences(9)
        self.heard = lambda first, last: {"tr": 1.0} if last <= 800 else {"en": 1.0} if last > 1000 else {"en": 0.5, "tr": 0.5}
        self.transcriber.final(audio)
        self.assertEqual([(first, last, language) for first, last, language, _ in self.requests],
                         [(0, 790, "tr"), (790, 990, "tr"), (990, 1800, "en")])

    def test_a_long_pause_is_not_heard(self):
        from voice import MARGIN

        self.speech[:2000] = 0
        self.speech[100:200] = self.speech[1800:1900] = 1
        decoded = []
        self.transcriber._mlx_whisper.transcribe = lambda samples, **options: decoded.append(samples) or {"segments": []}
        self.transcriber.final(self.audio(2000))
        kept = [*range(100 - MARGIN, 200 + MARGIN), *range(1800 - MARGIN, 1900 + MARGIN)]
        self.assertEqual([frame - 1 for frame in decoded[0][::512].tolist()], kept)

    def test_a_piece_without_a_text_gets_a_second_try_with_timestamps(self):
        for useless in ("", "你好", "İzlediğiniz için teşekkür ederim."):
            self.requests.clear()
            self.text = lambda first, last, options: useless if options["without_timestamps"] else "bir iki"
            self.assertEqual(self.transcriber.final(self.audio(200))[0], "bir iki")
            self.assertEqual([options["without_timestamps"] for *_, options in self.requests], [True, False])

    def test_a_piece_that_stands_still_costs_only_itself(self):
        audio = self.sentences(9)
        self.text = lambda first, last, options: "" if first == 790 and options["without_timestamps"] else None if first == 790 else "bir"
        self.assertEqual(self.transcriber.final(audio)[0], "bir bir")
        self.assert_forgotten()

    def test_a_piece_that_begins_in_speech_gets_silence_before_it(self):
        decoded = []
        self.transcriber._mlx_whisper.transcribe = lambda samples, **options: decoded.append(samples) or {"segments": []}
        self.transcriber.final(self.audio(100))
        self.assertTrue((decoded[0][: 16 * 512] == 0).all())
        self.speech[:40] = 0
        decoded.clear()
        self.transcriber.final(self.audio(100))
        self.assertGreater(decoded[0][0], 0)

    def test_nothing_is_decoded_for_a_piece_without_speech(self):
        audio = self.sentences(4, length=210)
        self.speech[840:] = 0
        self.transcriber.final(self.audio(900))
        self.assertTrue(all((self.speech[first:last] > 0).any() for first, last, *_ in self.requests))

    def test_after_some_seconds_each_piece_has_one_try_only(self):
        from unittest import mock

        with mock.patch("whisper_server.RETRY_SECONDS", -1):
            self.transcriber.final(self.audio(100))
        self.transcriber.final(self.audio(100))
        self.assertEqual([options["temperature"] for *_, options in self.requests], [0.0, (0.0, 0.2, 0.4)])

    # Working ahead

    def test_prepared_pieces_are_not_decoded_again(self):
        audio = self.sentences(9)
        self.text = lambda first, last, options: f"{first}-{last}"
        expected = self.transcriber.final(audio)
        self.requests.clear()
        self.assertEqual(self.transcriber.prepare(audio[: 700 * 512], 0), 0)  # not a whole piece yet
        self.assertEqual(self.requests, [])
        end = self.transcriber.prepare(audio[: 1000 * 512], 0)
        self.assertEqual(end, 790 * 512)
        end = self.transcriber.prepare(audio[end:], end)
        self.assertEqual(end, 1590 * 512)
        self.requests.clear()
        self.assertEqual(self.transcriber.final(audio), expected)
        self.assertEqual([request[:2] for request in self.requests], [(1590, 1800)])
        self.assertEqual(self.transcriber._prepared, [])

    def test_guesses_come_first_while_a_piece_is_prepared(self):
        audio = self.sentences(9)
        answers, waiting = [], [self.audio(300, first=2000), self.audio(80, first=3000)]

        def meanwhile():
            while waiting:
                answers.append(self.transcriber.guess(waiting.pop(0)).text)

        self.text = lambda first, last, options: f"{first}-{last}"
        end = self.transcriber.prepare(audio, 0, meanwhile=meanwhile)
        self.assertEqual(answers, ["2000-2300", "3000-3080"])
        self.assertEqual(end, 790 * 512)
        self.assertEqual(self.transcriber._prepared[0].text, "0-790")
        self.assert_forgotten()
        # And only then.
        waiting.append(self.audio(80))
        self.transcriber.guess(self.audio(100))
        self.transcriber.final(audio)
        self.assertEqual(len(answers), 2)

    def test_the_final_text_begins_with_the_settled_one(self):
        audio = self.sentences(9)
        self.text = lambda first, last, options: f" {first}  bis {last}. "
        self.assertEqual(self.transcriber.prepare(audio[: 700 * 512], 0), 0)
        self.assertIsNone(self.transcriber.settled(0))
        settled = []
        end = 0
        for _ in range(2):
            end = self.transcriber.prepare(audio[end:], end)
            settled.append(self.transcriber.settled(end))
        self.assertEqual(settled, ["0 bis 790.", "0 bis 790. 790 bis 1590."])
        # No further piece: the same text for the same end.
        self.assertEqual(self.transcriber.prepare(audio[end:], end), end)
        self.assertEqual(self.transcriber.settled(end), settled[1])
        self.assertTrue(self.transcriber.final(audio)[0].startswith(settled[1] + " "))
        self.assertIsNone(self.transcriber.settled(end))

    def test_nothing_is_settled_that_may_still_change(self):
        audio = self.sentences(9)
        end = self.transcriber.prepare(audio, 0)
        self.assertIsNone(self.transcriber.settled(self.transcriber.prepare(audio, end + 512)))  # a gap
        # Alone it would be dropped from the final text.
        self.transcriber._prepared[0] = self.transcriber._prepared[0]._replace(text="Thank you.")
        self.assertIsNone(self.transcriber.settled(end))
        self.transcriber._prepared[0] = self.transcriber._prepared[0]._replace(text="")
        self.assertEqual(self.transcriber.settled(end), "")

    def test_the_answer_to_a_preparation_has_the_settled_text(self):
        from whisper_server import answer

        fake = types.SimpleNamespace(prepare=lambda *arguments: 640, settled=lambda end: f"up to {end}")
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "a.wav"
            with wave.open(str(path), "wb") as wav:
                wav.setnchannels(1)
                wav.setsampwidth(2)
                wav.setframerate(16000)
                wav.writeframes(bytes(3200))
            reply = answer(json.dumps({"id": 1, "wav": str(path), "prepare": 0}).encode(), fake)
        self.assertEqual((reply["text"], reply["end"], reply["settled"]), ("", 640, "up to 640"))

    def test_pieces_of_another_recording_are_not_used(self):
        audio = self.sentences(9)
        self.transcriber.prepare(audio, 0)
        other = audio.copy()
        other[1000] += 1
        self.requests.clear()
        self.transcriber.final(other)
        self.assertEqual(self.requests[0][:2], (0, 790))

    def test_a_gap_is_not_accepted(self):
        audio = self.sentences(9)
        # As after a restart: the answer asks for the beginning.
        self.assertEqual(self.transcriber.prepare(audio, 512), 0)
        end = self.transcriber.prepare(audio, 0)
        self.assertEqual(self.transcriber.prepare(audio, end + 512), 0)
        self.assertEqual(len(self.transcriber._prepared), 1)

    def test_the_language_goes_on_from_a_prepared_piece(self):
        audio = self.sentences(9)
        self.heard = lambda first, last: {"en": 1.0} if last <= 790 else {"tr": 0.5}
        end = self.transcriber.prepare(audio, 0)
        self.transcriber.final(audio)
        self.assertEqual({language for _, _, language, _ in self.requests}, {"en"})

    # The encoder

    def test_all_retries_of_one_window_are_allowed(self):
        for _ in range(7):  # the language and six temperatures
            self.encoder(self.window)

    def test_window_is_encoded_once_per_guess(self):
        for request in (1, 2):
            self.transcriber.guess(self.audio(300))
            self.assertEqual(len(self.encoded), request)
            self.assert_forgotten()

    def test_forgets_after_a_failure(self):
        def fail(samples, **options):
            self.encoder(self.window)
            raise RuntimeError("decoding failed")

        self.transcriber._mlx_whisper.transcribe = fail
        for request in (self.transcriber.guess, self.transcriber.final):
            with self.assertRaises(RuntimeError):
                request(self.audio(100))
            self.assert_forgotten()
        self.assertIsNone(self.encoder.frames)


@unittest.skipUnless(importlib.util.find_spec("mlx_whisper"), "needs the sidecar venv")
class WhisperServerLifecycleTests(unittest.TestCase):
    def run_until_eof(self, model):
        """Start a server whose stdin is already closed and wait for it to exit."""
        return subprocess.run(
            server_command(model),
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=READY_TIMEOUT,
            env=ENVIRONMENT,
        )

    def test_exits_cleanly_when_stdin_closes(self):
        result = self.run_until_eof(MODEL)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b'{"ready": true}\n')

    def test_uncached_model_reports_error_and_fails(self):
        result = self.run_until_eof("globe-dictate/not-a-real-model")
        self.assertNotEqual(result.returncode, 0)
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), 1)
        self.assertIn("error", json.loads(lines[0]))


if __name__ == "__main__":
    unittest.main()

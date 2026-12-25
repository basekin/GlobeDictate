import importlib.util
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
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
        self.assertEqual(set(reply), {"id", "text", "lang", "ms"})
        self.assertEqual((reply["id"], reply["lang"]), (5, "tr"))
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


@unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the sidecar venv")
class EncoderCacheTests(unittest.TestCase):
    """The recording must not stay in memory once it is transcribed."""

    def setUp(self):
        import numpy as np
        from whisper_server import CachedEncoder, InterruptibleDecoder, Transcriber

        self.encoded = []
        self.segments = []
        self.options = {}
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
        self.transcriber._language_probabilities = self.detect
        self.transcriber._mlx_whisper = types.SimpleNamespace(transcribe=self.decode)

    def detect(self, samples):
        self.encoder(self.window)
        return {"tr": 1.0}

    def decode(self, samples, **options):
        self.encoder(self.window)
        self.transcriber._model.decoder()
        self.options = options
        return {"segments": self.segments}

    def segment(self, compression_ratio):
        return {
            "text": "bir iki", "no_speech_prob": 0.0, "avg_logprob": -0.2,
            "compression_ratio": compression_ratio,
        }

    def test_partial_decodes_once_with_a_limit_and_keeps_the_hint(self):
        import numpy as np

        self.segments = [self.segment(1.0)]
        samples = np.zeros(16000 * 2)
        reply = self.transcriber.transcribe(samples, language="en", partial=True)
        self.assertEqual(reply, ("bir iki", "en"))
        self.assertEqual(self.options["temperature"], 0.0)
        self.assertLess(self.options["sample_len"], 100)
        self.assert_forgotten()

    def test_partial_that_repeats_itself_counts_as_no_guess(self):
        import numpy as np

        self.segments = [self.segment(1.0), self.segment(3.0)]
        self.assertEqual(self.transcriber.transcribe(np.zeros(9), partial=True), ("", "tr"))
        self.assertEqual(self.transcriber.transcribe(np.zeros(9)), ("bir iki bir iki", "tr"))

    def test_short_guess_that_says_the_same_again_is_no_guess(self):
        import numpy as np

        self.segments = [dict(self.segment(1.5), text="Önce tabloları kontrol et. Önce tabloları kontrol.")]
        short, long = np.zeros(16000 * 3), np.zeros(16000 * 9)
        self.assertEqual(self.transcriber.transcribe(short, partial=True)[0], "")
        self.assertNotEqual(self.transcriber.transcribe(long, partial=True)[0], "")
        self.assertNotEqual(self.transcriber.transcribe(short)[0], "")

    def test_only_a_guess_is_given_up(self):
        import numpy as np

        self.segments = [self.segment(1.0)]
        samples = np.zeros(16000 * 2)
        self.assertEqual(
            self.transcriber.transcribe(samples, "en", partial=True, is_outdated=lambda: True), ("", "en")
        )
        self.assert_forgotten()
        self.assertEqual(self.transcriber.transcribe(samples, is_outdated=lambda: True), ("bir iki", "tr"))

    def test_final_request_decodes_as_before(self):
        self.transcriber.transcribe(None)
        self.assertNotIn("temperature", self.options)
        self.assertNotIn("sample_len", self.options)

    def test_only_a_short_guess_uses_the_short_window(self):
        import numpy as np

        short, long = np.zeros(16000 * 3), np.zeros(16000 * 9)
        self.transcriber.transcribe(short, partial=True)
        self.transcriber.transcribe(short)
        self.transcriber.transcribe(long, partial=True)
        self.assertEqual([mel.shape[1] for mel in self.encoded], [1500, 3000, 3000])

        def fail(samples, **options):
            self.encoder(self.window)
            raise RuntimeError("decoding failed")

        self.transcriber._mlx_whisper.transcribe = fail
        with self.assertRaises(RuntimeError):
            self.transcriber.transcribe(short, language="tr", partial=True)
        self.transcriber._mlx_whisper.transcribe = self.decode
        self.transcriber.transcribe(short)
        self.assertEqual([mel.shape[1] for mel in self.encoded[3:]], [1500, 3000])

    def assert_forgotten(self):
        self.assertIsNone(self.encoder._mel)
        self.assertIsNone(self.encoder._features)

    def test_window_is_encoded_once_per_request_and_then_forgotten(self):
        for request in (1, 2):
            self.assertEqual(self.transcriber.transcribe(None), ("", "tr"))
            self.assertEqual(len(self.encoded), request)
            self.assert_forgotten()

    def test_forgets_after_a_failure(self):
        def fail(samples, **options):
            raise RuntimeError("decoding failed")

        self.transcriber._mlx_whisper.transcribe = fail
        with self.assertRaises(RuntimeError):
            self.transcriber.transcribe(None)
        self.assert_forgotten()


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

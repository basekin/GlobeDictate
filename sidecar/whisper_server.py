"""Long-lived Whisper transcription server for Globe Dictate.

Run as `python -I whisper_server.py --model <repo>`. Prints {"ready": true} once the
model is loaded, then answers each {"id", "wav"} line on stdin with one line on stdout:
{"id", "text", "lang", "ms"} or {"id", "error"}. Exits when stdin closes.

Optional in a request: "partial": true for a quick guess at a recording that is still going
on, and "lang": "tr" or "en" to skip the detection. A guess still under way when a final text is
asked for is given up and answered with "".
"""

import os

# Must be set before huggingface_hub is imported: models are never downloaded.
os.environ["HF_HUB_OFFLINE"] = "1"

import argparse
import json
import logging
import queue
import sys
import threading
import time
import wave
from pathlib import Path

# `python -I` leaves the script's directory out of sys.path.
sys.path.insert(0, str(Path(__file__).resolve().parent))

import numpy as np

from filters import choose_language, clean_text, repeats_itself, without_credits

DEFAULT_MODEL = "mlx-community/whisper-large-v3-turbo"
SAMPLE_RATE = 16000
LANGUAGES = ("tr", "en")

# A guess decodes once, without mlx_whisper's retries, which can take seconds. The token limit
# is well above fast speech and stops a decoder that repeats itself; so does the ratio.
PARTIAL_TOKENS = 30
PARTIAL_TOKENS_PER_SECOND = 12
MAX_TOKENS = 224  # Whisper's own limit
MAX_COMPRESSION_RATIO = 2.4

# Whisper always hears a window of 30 s, mostly silence in a guess. Half of it nearly halves the
# time of a guess at a few seconds of speech. Longer speech needs the silence after it: without
# it the decoder tends to repeat itself, so that is checked for as well.
SHORT_GUESS_SECONDS = 6
SHORT_WINDOW_FRAMES = 1500  # 15 s

log = logging.getLogger("whisper_server")


class ReplyWriter:
    """Owns the real stdout; everything else that prints is sent to stderr."""

    def __init__(self):
        self._stream = os.fdopen(os.dup(1), "wb")
        os.dup2(2, 1)
        sys.stdout = sys.stderr

    def send(self, message: dict):
        line = json.dumps(message, ensure_ascii=False) + "\n"
        # A lone surrogate cannot be UTF-8; backslashreplace writes its JSON escape.
        self._stream.write(line.encode("utf-8", "backslashreplace"))
        self._stream.flush()


class CachedEncoder:
    """Remembers the last window it encoded.

    Language detection, decoding and decoding retries each encode the same window, and
    the encoder is the slowest step of a short dictation.

    `frames` shortens the window until the next `forget`.
    """

    def __init__(self, encoder, array_equal):
        self._encoder = encoder
        self._array_equal = array_equal
        self._mel = None
        self._features = None
        self.frames = None

    def __call__(self, mel):
        if self._mel is None or not self._array_equal(mel, self._mel).item():
            self._features = self._encode(mel)
            self._mel = mel
        return self._features

    def _encode(self, mel):
        if self.frames is None:
            return self._encoder(mel)
        # mlx_whisper insists on one position for every two frames.
        positions = self._encoder._positional_embedding
        self._encoder._positional_embedding = positions[: self.frames // 2]
        try:
            return self._encoder(mel[:, : self.frames])
        finally:
            self._encoder._positional_embedding = positions

    def forget(self):
        self._mel = None
        self._features = None
        self.frames = None


class GivenUp(Exception):
    """A guess that nobody waits for any more."""


class InterruptibleDecoder:
    """Ends a guess between two words of its text as soon as a final text is asked for."""

    def __init__(self, decoder):
        self._decoder = decoder
        self.is_outdated = None

    def __call__(self, *arguments, **options):
        if self.is_outdated is not None and self.is_outdated():
            raise GivenUp
        return self._decoder(*arguments, **options)


class Requests:
    """Reads the requests ahead of their processing, to know of a final one early."""

    def __init__(self, stream):
        self._stream = stream
        self._lines = queue.SimpleQueue()
        # Each is written by one thread only.
        self._finals_read = 0
        self._finals_taken = 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self._stream:
            is_final = not is_partial(line)
            if is_final:
                self._finals_read += 1
            self._lines.put((line, is_final))
        self._lines.put(None)

    def is_final_waiting(self) -> bool:
        return self._finals_read > self._finals_taken

    def __iter__(self):
        while (request := self._lines.get()) is not None:
            line, is_final = request
            if is_final:
                self._finals_taken += 1
            yield line


def is_partial(line: bytes) -> bool:
    try:
        request = json.loads(line)
    except (ValueError, RecursionError):
        return False
    return isinstance(request, dict) and request.get("partial") is True


class Transcriber:
    def __init__(self, model_name: str):
        # Imported here so that a broken environment is reported as an {"error"} line.
        import mlx.core as mx
        import mlx_whisper
        from mlx_whisper import audio
        from mlx_whisper.transcribe import ModelHolder

        self._mx = mx
        self._mlx_whisper = mlx_whisper
        self._audio = audio
        self._model_name = model_name
        # transcribe() looks the model up in the same holder, so it is loaded once.
        self._model = ModelHolder.get_model(model_name, mx.float16)
        self._model.encoder = CachedEncoder(self._model.encoder, mx.array_equal)
        self._model.decoder = InterruptibleDecoder(self._model.decoder)

    def transcribe(
        self,
        samples: np.ndarray,
        language: str | None = None,
        partial: bool = False,
        is_outdated=lambda: False,
    ) -> tuple[str, str]:
        """Return the cleaned text and its language, "tr" or "en".

        A partial result is "" if it is unreliable, or given up because `is_outdated`.
        """
        options = {}
        is_short = partial and len(samples) < SHORT_GUESS_SECONDS * SAMPLE_RATE
        if partial:
            seconds = len(samples) / SAMPLE_RATE
            options = {
                "temperature": 0.0,
                "sample_len": min(
                    int(PARTIAL_TOKENS + PARTIAL_TOKENS_PER_SECOND * seconds), MAX_TOKENS
                ),
            }
            self._model.decoder.is_outdated = is_outdated
            if is_short:
                self._model.encoder.frames = SHORT_WINDOW_FRAMES
        try:
            # Choosing the language up front replaces mlx_whisper's own detection, and never
            # needs a second decode when that would have picked a third language.
            if language not in LANGUAGES:
                language = choose_language(self._language_probabilities(samples))
            result = self._mlx_whisper.transcribe(
                samples,
                path_or_hf_repo=self._model_name,
                language=language,
                condition_on_previous_text=False,
                word_timestamps=False,
                **options,
            )
        except GivenUp:
            return "", language or "tr"
        finally:
            self._model.decoder.is_outdated = None
            # The recording must not stay in memory until the next one.
            self._model.encoder.forget()
        segments = result["segments"]
        if partial and any(s["compression_ratio"] > MAX_COMPRESSION_RATIO for s in segments):
            return "", language
        text = clean_text(without_credits(segments) if partial else segments)
        return ("" if is_short and repeats_itself(text) else text), language

    def _language_probabilities(self, samples: np.ndarray) -> dict[str, float]:
        mel = self._audio.log_mel_spectrogram(
            samples, n_mels=self._model.dims.n_mels, padding=self._audio.N_SAMPLES
        )
        # Cut the padding off again, as transcribe() does, so that its first window is
        # identical to this one and CachedEncoder can reuse the result.
        speech = mel[: -self._audio.N_FRAMES]
        window = self._audio.pad_or_trim(speech, self._audio.N_FRAMES, axis=-2)
        _, probabilities = self._model.detect_language(window.astype(self._mx.float16))
        return probabilities


def read_wav(path: str) -> np.ndarray:
    """Load 16 kHz mono 16-bit PCM, the only format the app writes."""
    with wave.open(path, "rb") as wav:
        actual = (wav.getframerate(), wav.getnchannels(), wav.getsampwidth() * 8)
        if actual != (SAMPLE_RATE, 1, 16):
            raise ValueError(
                "expected 16000 Hz, 1 channel, 16-bit; got %d Hz, %d channel, %d-bit" % actual
            )
        pcm = wav.readframes(wav.getnframes())
    return np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0


def answer(line: bytes, transcriber: Transcriber, is_outdated=lambda: False) -> dict:
    """Turn one request line into its reply. Never raises for a bad request."""
    started = time.perf_counter()
    request_id = None
    try:
        request = json.loads(line)
        if not isinstance(request, dict):
            raise ValueError("request must be a JSON object")
        if not isinstance(request.get("id"), (int, str)):
            raise ValueError('request needs an integer or string "id"')
        request_id = request["id"]
        if not isinstance(request.get("wav"), str):
            raise ValueError('request needs a string "wav"')
        text, language = transcriber.transcribe(
            read_wav(request["wav"]), request.get("lang"), request.get("partial") is True, is_outdated
        )
    except Exception as error:
        log.error("request failed: %s", type(error).__name__)
        return {"id": request_id, "error": describe(error)}
    elapsed_ms = round((time.perf_counter() - started) * 1000)
    log.info("transcribed in %d ms", elapsed_ms)
    return {"id": request_id, "text": text, "lang": language, "ms": elapsed_ms}


def describe(error: Exception) -> str:
    return f"{type(error).__name__}: {error}"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default=DEFAULT_MODEL)
    arguments = parser.parse_args()

    replies = ReplyWriter()
    logging.basicConfig(level=logging.WARNING, stream=sys.stderr)
    log.setLevel(logging.INFO)

    started = time.perf_counter()
    try:
        transcriber = Transcriber(arguments.model)
        loaded = time.perf_counter()
        transcriber.transcribe(np.zeros(SAMPLE_RATE, dtype=np.float32))
    except Exception as error:
        log.exception("could not load the model")
        replies.send({"error": describe(error)})
        return 1
    log.info(
        "model loaded in %.1f s, warmed up in %.1f s",
        loaded - started,
        time.perf_counter() - loaded,
    )
    replies.send({"ready": True})

    requests = Requests(sys.stdin.buffer)
    for line in requests:
        replies.send(answer(line, transcriber, requests.is_final_waiting))
    return 0


if __name__ == "__main__":
    sys.exit(main())

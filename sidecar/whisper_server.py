"""Long-lived Whisper transcription server for Globe Dictate.

Run as `python -I whisper_server.py --model <repo>`. Prints {"ready": true} once the
model is loaded, then answers each {"id", "wav"} line on stdin with one line on stdout:
{"id", "text", "lang", "ms"} or {"id", "error"}. Exits when stdin closes.

"partial": true asks for a quick guess at a recording that is still going on. "lang" may give the
language of the guess before; the reply has the one that was used, and "clear": true if it was heard
clearly, so that it is worth to be given on. A guess still under way when a final text is asked for
is given up and answered with "". Without any speech in the audio the text of a guess is one blank,
that of a final request "", and "lang" is null.

"prepare": <position> hands over a recording that is still going on from that position on, in
samples. The server finds the final text of its next piece, if there is one of some 20 s, and
remembers it for the final request. Guesses that come meanwhile are answered before it. "end" is where
the next "prepare" has to begin. It is 0 if the server does not know what came before. "settled" is
the text of everything before "end", exactly as the final text will begin; null if that is not certain.
"""

import os

# Must be set before huggingface_hub is imported: models are never downloaded.
os.environ["HF_HUB_OFFLINE"] = "1"

import argparse
import collections
import contextlib
import hashlib
import json
import logging
import sys
import threading
import time
import wave
from pathlib import Path
from typing import NamedTuple

# `python -I` leaves the script's directory out of sys.path.
sys.path.insert(0, str(Path(__file__).resolve().parent))

import numpy as np

from filters import (
    clean_text,
    is_said,
    may_become_hallucination,
    repeats_itself,
    squeezes,
    within,
    without_hallucination,
    without_credits,
    without_foreign_words,
    without_inventions,
    without_loops,
)
from languages import ALLOWED, clear_language, languages_of, likeliest
from voice import FRAME, POSSIBLE_SPEECH, SPEECH, VoiceDetector, pieces, spoken_part, spoken_parts, stretches, with_lead

DEFAULT_MODEL = "mlx-community/whisper-large-v3-turbo"
SAMPLE_RATE = 16000

# A guess decodes once, without mlx_whisper's retries, which can take seconds. The token limit
# is well above fast speech and stops a decoder that repeats itself; so does the ratio.
PARTIAL_TOKENS = 30
PARTIAL_TOKENS_PER_SECOND = 12
MAX_TOKENS = 224  # Whisper's own limit

# Whisper always hears a window of 30 s, mostly silence in a guess. Half of it nearly halves the
# time of a guess at a few seconds of speech. Longer speech needs the silence after it: without
# it the decoder tends to repeat itself, so that is checked for as well.
SHORT_GUESS_SECONDS = 6
SHORT_WINDOW_FRAMES = 1500  # 15 s

# As in PartialSchedule.swift. Unlike "", it tells the app that the audio need not be kept.
NOBODY_SPEAKS = " "

# In a final text a window that comes out badly is decoded again, less strictly, but not for ever:
# after so many seconds each window has one try. Higher temperatures only make up words.
TEMPERATURES = (0.0, 0.2, 0.4)
RETRY_SECONDS = 3.0
# The window in which the language of a stretch is looked for, 10 s.
LANGUAGE_FRAMES = 1000
LANGUAGES_AT_ONCE = 8
# Seconds of a recording that wait for a clear language before a piece of them is prepared anyway.
LONGEST_DOUBT = 60
# After a restart all of a long recording may come at once. So much of its speech is enough for a piece.
LONGEST_AT_ONCE = 70 * SAMPLE_RATE // FRAME

# One window is encoded once for the language and once for each of mlx_whisper's six temperatures.
# If its text ends with the timestamp 0.00, mlx_whisper starts the same window again, for ever.
MOST_DECODINGS_OF_A_WINDOW = 7
HOP = 160  # samples for one of mlx_whisper's frames
FRAMES_OF_A_WINDOW = 3000  # 30 s

# MLX keeps the memory of every buffer for the next one of that size. Each guess has other sizes, so
# without a limit there were 9 GB after some hours. In bytes; less makes the guesses slower.
MOST_SPARE_MEMORY = 512 * 10**6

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


class StandingStill(Exception):
    """Whisper decodes the same window again and again."""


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
        self._uses = 0
        self.frames = None

    def __call__(self, mel):
        if self._mel is None or not self._array_equal(mel, self._mel).item():
            self._features = self._encode(mel)
            self._mel = mel
            self._uses = 0
        self._uses += 1
        if self._uses > MOST_DECODINGS_OF_A_WINDOW:
            raise StandingStill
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

    @contextlib.contextmanager
    def lent(self):
        """For another request in between."""
        state = self._mel, self._features, self._uses, self.frames
        self.forget()
        try:
            yield
        finally:
            self._mel, self._features, self._uses, self.frames = state


class GivenUp(Exception):
    """A guess that nobody waits for any more."""


class InterruptibleDecoder:
    """Lets something else happen between two words of a text: a guess ends there as soon as a final text
    is asked for, and guesses come before the preparation of a final text."""

    def __init__(self, decoder):
        self._decoder = decoder
        self.is_outdated = None
        self.meanwhile = None

    def __call__(self, *arguments, **options):
        if self.is_outdated is not None and self.is_outdated():
            raise GivenUp
        if self.meanwhile is not None:
            self.meanwhile()
        return self._decoder(*arguments, **options)


class Requests:
    """Reads the requests ahead of their processing, to know early of a final one or a guess."""

    def __init__(self, stream):
        self._stream = stream
        self._waiting = collections.deque()  # the line and its kind; None at the end
        self._changed = threading.Condition()
        self._thread = threading.Thread(target=self._read, daemon=True)
        self._thread.start()

    def _read(self):
        for line in self._stream:
            self._add((line, kind_of(line)))
        self._add(None)

    def _add(self, request):
        with self._changed:
            self._waiting.append(request)
            self._changed.notify()

    def is_final_waiting(self) -> bool:
        with self._changed:
            return any(request and request[1] == "final" for request in self._waiting)

    def take_guess(self) -> bytes | None:
        """The next request, if it is a guess."""
        with self._changed:
            if self._waiting and self._waiting[0] and self._waiting[0][1] == "guess":
                return self._waiting.popleft()[0]
            return None

    def __iter__(self):
        while True:
            with self._changed:
                self._changed.wait_for(lambda: self._waiting)
                request = self._waiting.popleft()
            if request is None:
                return
            yield request[0]


def kind_of(line: bytes) -> str:
    try:
        request = json.loads(line)
    except (ValueError, RecursionError):
        request = None
    if isinstance(request, dict) and "prepare" in request:
        return "preparation"
    return "guess" if isinstance(request, dict) and request.get("partial") is True else "final"


class Guess(NamedTuple):
    text: str
    language: str | None
    is_clear: bool = False  # the language, which then holds for what follows


class Prepared(NamedTuple):
    """A piece of a recording that is still going on, with its final text."""
    start: int
    end: int
    digest: bytes
    text: str
    language: str


class Piece(NamedTuple):
    frames: np.ndarray
    language: str
    probability: float  # the highest one of that language in it


class Transcriber:
    def __init__(self, model_name: str, allowed=ALLOWED):
        # Imported here so that a broken environment is reported as an {"error"} line.
        import mlx.core as mx
        import mlx_whisper
        from mlx_whisper import audio
        from mlx_whisper.transcribe import ModelHolder

        mx.set_cache_limit(MOST_SPARE_MEMORY)
        self._mx = mx
        self._mlx_whisper = mlx_whisper
        self._audio = audio
        self._model_name = model_name
        # transcribe() looks the model up in the same holder, so it is loaded once.
        self._model = ModelHolder.get_model(model_name, mx.float16)
        self._model.encoder = CachedEncoder(self._model.encoder, mx.array_equal)
        self._model.decoder = InterruptibleDecoder(self._model.decoder)
        self._voice = VoiceDetector()
        self._allowed = allowed
        self._prepared: list[Prepared] = []

    def warm_up(self):
        """The first use of the model is slow, and silence would not reach it."""
        silence = np.zeros(SAMPLE_RATE, dtype=np.float32)
        self._language_probabilities(silence)
        self._decode(silence, self._allowed[0], {})
        self._model.encoder.forget()

    def rest(self):
        """After a dictation: gives back the memory that only the next one needs."""
        self._mx.clear_cache()

    # Guesses

    def guess(self, samples: np.ndarray, hint: str | None = None, is_outdated=lambda: False) -> Guess:
        """A quick text for a recording that is still going on.

        `hint` is the language of the last clear guess. The text is "" if it is unreliable, or given
        up because `is_outdated`.
        """
        probabilities = self._voice.probabilities(samples)
        spoken = spoken_part(probabilities)
        if spoken is None:
            return Guess(NOBODY_SPEAKS, None)
        # Whisper makes up words for the noise before and after the speech.
        speech = seconds_of(probabilities > SPEECH)
        samples, _ = with_lead(
            samples[spoken.start * FRAME : spoken.stop * FRAME], probabilities[spoken.start : spoken.stop]
        )
        is_short = len(samples) < SHORT_GUESS_SECONDS * SAMPLE_RATE
        language = hint if hint in self._allowed else None
        self._model.decoder.is_outdated = is_outdated
        self._model.encoder.frames = SHORT_WINDOW_FRAMES if is_short else None
        try:
            heard = self._language_probabilities(samples)
            clear = clear_language(heard, speech, self._allowed)
            language = clear or language or likeliest(heard, self._allowed)
            text = self._guess_text(samples, speech, language)
            if is_short and (not text or repeats_itself(text)):
                # The short window is quick, but Whisper goes round in circles there more often. What
                # it still says twice now may well have been said twice.
                self._model.encoder.forget()
                text = self._guess_text(samples, speech, language) or text
            return Guess("" if squeezes(text) else text, language, clear is not None)
        except GivenUp:
            return Guess("", language)
        finally:
            self._model.decoder.is_outdated = None
            # The recording must not stay in memory until the next one.
            self._model.encoder.forget()

    def _guess_text(self, samples: np.ndarray, speech: float, language: str) -> str:
        seconds = len(samples) / SAMPLE_RATE
        limit = min(int(PARTIAL_TOKENS + PARTIAL_TOKENS_PER_SECOND * seconds), MAX_TOKENS)
        try:
            segments = self._decode(samples, language, {"temperature": 0.0, "sample_len": limit})
        except StandingStill:
            log.warning("whisper stood still")
            return ""
        text = without_loops(clean_text(without_credits(within(segments, seconds))), speech)
        text, is_trusted = without_foreign_words(text, self._allowed)
        return text if is_trusted else ""

    # Final texts

    def final(self, samples: np.ndarray) -> tuple[str, str | None]:
        """The text of a whole recording and the language it begins with."""
        prepared, self._prepared = self._prepared, []
        if any(digest_of(samples[piece.start : piece.end]) != piece.digest for piece in prepared):
            prepared = []  # of another recording
        texts = [piece.text for piece in prepared]
        languages = [piece.language for piece in prepared]
        rest = samples[prepared[-1].end :] if prepared else samples
        retry_until = time.perf_counter() + RETRY_SECONDS
        try:
            for piece, audio, probabilities in self._pieces(rest, languages[-1] if languages else None)[0]:
                texts.append(self._final_text(piece, audio, probabilities, retry_until))
                languages.append(piece.language)
        finally:
            self._model.encoder.forget()
        return without_hallucination(" ".join(texts)), languages[0] if languages else None

    def prepare(self, samples: np.ndarray, start: int, is_outdated=lambda: False, meanwhile=lambda: None) -> int:
        """Finds the final text of the next piece of a recording that is still going on, and returns
        its end. `samples` begin at `start`, which is the end of the last piece, or 0. Without such a
        last piece the answer is 0.

        `meanwhile` is called between two words at the latest and may answer guesses.

        Without a piece that is certainly complete, `start` is returned.
        """
        if start == 0:
            self._prepared = []
        elif not self._prepared or self._prepared[-1].end != start:
            return 0  # this server is new, so the recording has to come from its beginning
        before = self._prepared[-1].language if self._prepared else None
        try:
            self._model.decoder.meanwhile = lambda: self._lend(meanwhile)
            return self._prepare(samples, start, before, is_outdated)
        finally:
            self._model.decoder.meanwhile = None
            self._model.encoder.forget()

    def settled(self, end: int) -> str | None:
        """What the final text of this recording begins with: that of everything before `end`, the
        answer of `prepare`. None if nothing is prepared up to there or it may still change."""
        if not self._prepared or self._prepared[-1].end != end:
            return None
        # Joined as in `final`.
        text = " ".join(" ".join(piece.text for piece in self._prepared).split())
        return None if may_become_hallucination(text) else text

    def _lend(self, meanwhile):
        """The model to another request, which is not interrupted in turn."""
        decoder = self._model.decoder
        ours, decoder.meanwhile = decoder.meanwhile, None
        try:
            with self._model.encoder.lent():
                meanwhile()
        finally:
            decoder.meanwhile = ours

    def _prepare(self, samples: np.ndarray, start: int, before: str | None, is_outdated) -> int:
        found, certain = self._pieces(samples, before, LONGEST_AT_ONCE)
        if len(found) < 2 or is_outdated():
            return start
        # The language of what was said last may still turn out to be another.
        if found[1][0].frames[0] > certain and len(samples) < LONGEST_DOUBT * SAMPLE_RATE:
            return start
        piece, audio, probabilities = found[0]
        end = int(found[1][0].frames[0]) * FRAME
        text = self._final_text(piece, audio, probabilities, time.perf_counter() + RETRY_SECONDS)
        self._prepared.append(Prepared(start, start + end, digest_of(samples[:end]), text, piece.language))
        return start + end

    def _pieces(self, samples: np.ndarray, before: str | None, most: int | None = None) -> tuple[list[tuple], int]:
        """What Whisper gets at once: speech of one language, without long pauses. For each its `Piece`,
        audio and probabilities; and the frame up to which the languages are certain. `most` limits the
        frames that are looked at."""
        probabilities = self._voice.probabilities(samples)
        parts = spoken_parts(probabilities, POSSIBLE_SPEECH)
        if not parts:
            return [], 0
        frames = np.concatenate([np.arange(part.start, part.stop) for part in parts])[:most]
        audio = np.concatenate([samples[part.start * FRAME : part.stop * FRAME] for part in parts])
        audio = audio[: len(frames) * FRAME]
        probabilities = probabilities[frames]
        found = stretches(probabilities)
        # With the same silence before it as in `_final_text`, a short text needs the encoder only once.
        heard = self._languages_heard([
            with_lead(audio[one.start * FRAME : one.stop * FRAME], probabilities[one.start : one.stop])[0]
            for one in found
        ])
        speech = [seconds_of(probabilities[one.start : one.stop] > SPEECH) for one in found]
        languages, certain = languages_of(list(zip(heard, speech)), before, self._allowed)
        if before is None and not certain and len(found) > 1:
            # Short words alone sound English to the model; together they tell more.
            heard = [self._language_probabilities(with_lead(audio, probabilities)[0])] * len(found)
            languages = [likeliest(heard[0], self._allowed)] * len(found)
        # A piece may be nothing but the margin at the end.
        return [
            (Piece(frames[piece.start : piece.stop], language, max(
                likely.get(language, 0.0) for one, likely in zip(found, heard) if piece.start <= one.start < piece.stop
             )),
             audio[piece.start * FRAME : piece.stop * FRAME], probabilities[piece.start : piece.stop])
            for piece, language in pieces(found, languages, probabilities)
            if (probabilities[piece.start : piece.stop] > POSSIBLE_SPEECH).any()
        ], int(frames[found[certain - 1].stop - 1]) + 1 if certain else 0

    def _final_text(self, piece: Piece, samples, probabilities, retry_until: float) -> str:
        """The text of one piece, which fits into one window.

        So it needs no timestamps. Without them Whisper writes more punctuation, is quicker and cannot
        stand still. With them it has another try if the text cannot be right.
        """
        speech = seconds_of(probabilities > POSSIBLE_SPEECH)
        samples, probabilities = with_lead(samples, probabilities)
        rest = ""
        temperature = TEMPERATURES if time.perf_counter() < retry_until else 0.0
        for without_timestamps in (True, False):
            try:
                segments = self._decode(
                    samples, piece.language, {"temperature": temperature, "without_timestamps": without_timestamps}
                )
            except StandingStill:
                log.warning("whisper stood still")
                self._model.encoder.forget()
                break
            if not without_timestamps:
                segments = within(segments, len(samples) / SAMPLE_RATE)
                segments = without_inventions(segments, speech_from(probabilities))
            text = without_loops(" ".join(segment["text"] for segment in segments), speech)
            text, is_trusted = without_foreign_words(text, self._allowed)
            if text and is_said(text, speech, piece.probability):
                if is_trusted:
                    return text
                rest = max(rest, text, key=len)
            # Otherwise the encoder may still know the window from the search for the language.
            self._model.encoder.forget()
        # What can be read of a bad text is better than a gap that nobody notices.
        return rest

    def _decode(self, samples: np.ndarray, language: str, options: dict) -> list[dict]:
        return self._mlx_whisper.transcribe(
            samples,
            path_or_hf_repo=self._model_name,
            language=language,
            condition_on_previous_text=False,
            word_timestamps=False,
            **options,
        )["segments"]

    def _languages_heard(self, stretches: list[np.ndarray]) -> list[dict[str, float]]:
        """The probabilities of the languages, for all stretches at once."""
        if len(stretches) == 1:
            return [self._language_probabilities(stretches[0])]
        windows = [self._window(samples, LANGUAGE_FRAMES) for samples in stretches]
        self._model.encoder.forget()
        self._model.encoder.frames = LANGUAGE_FRAMES
        found = []
        # In between, guesses have their turn.
        at_once = 2 if self._model.decoder.meanwhile else LANGUAGES_AT_ONCE
        for start in range(0, len(windows), at_once):
            batch = self._mx.stack(windows[start : start + at_once])
            found += self._model.detect_language(batch)[1]
        self._model.encoder.forget()
        return found

    def _language_probabilities(self, samples: np.ndarray) -> dict[str, float]:
        _, probabilities = self._model.detect_language(self._window(samples, self._audio.N_FRAMES))
        return probabilities

    def _window(self, samples: np.ndarray, frames: int):
        padding = min(frames, self._audio.N_FRAMES)
        mel = self._audio.log_mel_spectrogram(samples, n_mels=self._model.dims.n_mels, padding=padding * HOP)
        # Cut the padding off again, as transcribe() does, so that its first window is
        # identical to this one and CachedEncoder can reuse the result.
        speech = mel[:-padding]
        return self._audio.pad_or_trim(speech, frames, axis=-2).astype(self._mx.float16)


def digest_of(samples: np.ndarray) -> bytes:
    return hashlib.sha256(samples.tobytes()).digest()


def seconds_of(frames: np.ndarray) -> float:
    return float(np.count_nonzero(frames)) * FRAME / SAMPLE_RATE


def speech_from(probabilities: np.ndarray):
    """For `without_inventions`. mlx_whisper counts in hundredths of a second."""

    def seconds(seek: int) -> float:
        window = slice(seek * HOP // FRAME, (seek + FRAMES_OF_A_WINDOW) * HOP // FRAME)
        return seconds_of(probabilities[window] > POSSIBLE_SPEECH)

    return seconds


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


def answer(line: bytes, transcriber: Transcriber, is_outdated=lambda: False, meanwhile=lambda: None) -> dict:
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
        samples = read_wav(request["wav"])
        reply = {}
        if "prepare" in request:
            if not isinstance(request["prepare"], int) or request["prepare"] < 0:
                raise ValueError('"prepare" needs a position')
            reply["end"] = transcriber.prepare(samples, request["prepare"], is_outdated, meanwhile)
            reply["settled"] = transcriber.settled(reply["end"])
            text, language = "", None
        elif request.get("partial") is True:
            text, language, reply["clear"] = transcriber.guess(samples, request.get("lang"), is_outdated)
        else:
            text, language = transcriber.final(samples)
    except Exception as error:
        log.error("request failed: %s", type(error).__name__)
        return {"id": request_id, "error": describe(error)}
    elapsed_ms = round((time.perf_counter() - started) * 1000)
    # In steady noise a guess comes twenty times a second.
    if text != NOBODY_SPEAKS:
        log.info("transcribed in %d ms", elapsed_ms)
    return {"id": request_id, "text": text, "lang": language, "ms": elapsed_ms} | reply


def describe(error: Exception) -> str:
    return f"{type(error).__name__}: {error}"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default=DEFAULT_MODEL)
    parser.add_argument("--languages", default=",".join(ALLOWED), help="those that the user speaks, the first one if in doubt")
    arguments = parser.parse_args()

    replies = ReplyWriter()
    logging.basicConfig(level=logging.WARNING, stream=sys.stderr)
    log.setLevel(logging.INFO)

    started = time.perf_counter()
    try:
        transcriber = Transcriber(arguments.model, tuple(arguments.languages.split(",")))
        loaded = time.perf_counter()
        transcriber.warm_up()
    except Exception as error:
        log.exception("could not load the model")
        replies.send({"error": describe(error)})
        return 1
    log.info(
        "model loaded in %.1f s, warmed up in %.1f s",
        loaded - started,
        time.perf_counter() - loaded,
    )
    transcriber.rest()
    replies.send({"ready": True})

    requests = Requests(sys.stdin.buffer)

    def answer_guesses():
        while guess := requests.take_guess():
            replies.send(answer(guess, transcriber, requests.is_final_waiting))

    for line in requests:
        replies.send(answer(line, transcriber, requests.is_final_waiting, answer_guesses))
        if kind_of(line) == "final":
            transcriber.rest()
    return 0


if __name__ == "__main__":
    sys.exit(main())

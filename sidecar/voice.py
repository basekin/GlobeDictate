"""Tells speech from noise: the Silero voice activity detector, in NumPy.

Whisper makes up words for noise, with good marks for itself. This small network only answers
whether somebody speaks, for frames of 32 ms, and takes about 0.6 ms per second of audio.
"""

import hashlib
import json
from pathlib import Path

import numpy as np

SAMPLE_RATE = 16000
FRAME = 512  # 32 ms

# silero_vad_16k.safetensors of https://github.com/snakers4/silero-vad (MIT), commit 446da2a.
WEIGHTS = Path(__file__).resolve().parent / "silero_vad_16k.safetensors"
WEIGHTS_SHA256 = "64cf7fecff23d5f1c4053940a94290b21959efae78b32b6e535f69758591797d"

# Above this a frame is speech.
SPEECH = 0.5
# Above this it may be: a whisper, or somebody far from the Mac. The final text must not lose them.
POSSIBLE_SPEECH = 0.3
# So many frames of speech in a row are a voice; a knock or the start of a hum is shorter.
SHORTEST_SPEECH = 3
# Kept on both sides of the speech, a second: words begin and end softly, and with less Whisper goes
# back and forth between capitals and small letters while the text is typed.
MARGIN = 31

# Longer pauses are left out of the final audio, but for the margins: Whisper hears 30 s at once and
# makes up a sentence for a window in which nobody speaks. 10 s.
LONGEST_PAUSE = 312
# The rest is cut into stretches of 1.3 to 8 s, each with a language, in the middle of a pause of at
# least 0.2 s, if there is one. Whisper gets as many of them as fit into a window of 30 s, with a
# little to spare: 27 s.
SHORTEST_STRETCH = 40
LONGEST_STRETCH = 250
LONGEST_PIECE = 843
PAUSE = 6
LEAD = 16
LEAD_WITHIN = 5

# Without anything before it, the detector takes the middle of a horn or of music for a voice.
SECONDS_BEFORE = 1

# Each frame also hears the end of the one before it, and its own end mirrored.
_BEFORE = 64
_MIRRORED = 64
_WINDOW = 256
_HOP = 128
_CELLS = 128
_PART = 1000


def spoken_part(probabilities: np.ndarray, threshold: float = SPEECH) -> range | None:
    """The frames from the first speech to the last with a margin, or None if nobody speaks."""
    parts = spoken_parts(probabilities, threshold)
    return range(parts[0].start, parts[-1].stop) if parts else None


def spoken_parts(probabilities: np.ndarray, threshold: float = SPEECH) -> list[range]:
    """The frames with speech and pauses up to `LONGEST_PAUSE`, each part with a margin."""
    is_speech = probabilities > threshold
    if len(is_speech) < SHORTEST_SPEECH:
        return []
    starts = np.flatnonzero(_sliding(is_speech, SHORTEST_SPEECH).all(axis=-1))
    if len(starts) == 0:
        return []
    groups = np.split(starts, np.flatnonzero(np.diff(starts) > LONGEST_PAUSE + SHORTEST_SPEECH) + 1)
    return [
        range(max(0, int(group[0]) - MARGIN), min(len(probabilities), int(group[-1]) + SHORTEST_SPEECH + MARGIN))
        for group in groups
    ]


def stretches(probabilities: np.ndarray, threshold: float = POSSIBLE_SPEECH) -> list[range]:
    """All of the frames in stretches, cut in pauses. Those before the last do not depend on what
    comes more than a stretch later."""
    found, start = [], 0
    while len(probabilities) - start >= 2 * SHORTEST_STRETCH:
        window = probabilities[start + SHORTEST_STRETCH : start + LONGEST_STRETCH]
        edges = np.flatnonzero(np.diff(np.concatenate([[0], window <= threshold, [0]])))
        begins, ends = edges[::2], edges[1::2]
        # The first one: the language may change in it.
        pauses = np.flatnonzero(ends - begins >= PAUSE)
        is_last = len(probabilities) - start <= LONGEST_STRETCH
        if len(pauses) and not (is_last and len(window) - ends[pauses[0]] < SHORTEST_STRETCH):
            cut = int(begins[pauses[0]] + ends[pauses[0]]) // 2
        elif is_last:
            break
        else:
            cut = int(np.argmin(np.convolve(window, np.ones(PAUSE), "valid"))) + PAUSE // 2
        found.append(range(start, start + SHORTEST_STRETCH + cut))
        start = found[-1].stop
    return found + [range(start, len(probabilities))]


def pieces(found: list[range], languages: list[str], probabilities: np.ndarray) -> list[tuple[range, str]]:
    """Joins neighbouring stretches of one language, up to `LONGEST_PIECE`. Longer ones are cut
    in a long pause of the second half."""
    joined, first = [], 0
    while first < len(found):
        start, last = found[first].start, first + 1
        while last < len(found) and languages[last] == languages[first] and found[last].stop - start <= LONGEST_PIECE:
            last += 1
        if last < len(found) and languages[last] == languages[first]:
            cuts = [i for i in range(first + 1, last + 1) if found[i].start - start > LONGEST_PIECE // 2] or [last]
            pauses = [_pause_at(found[i].start, probabilities) for i in cuts]
            last = [i for i, pause in zip(cuts, pauses) if pause * 2 >= max(pauses)][-1]
        joined.append((range(start, found[last - 1].stop), languages[first]))
        first = last
    return joined


def with_lead(samples: np.ndarray, probabilities: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Puts half a second of silence before audio that begins in the middle of speech. Without it
    Whisper sometimes has nothing but the end of a video for all that follows."""
    if not (probabilities[:LEAD_WITHIN] > POSSIBLE_SPEECH).any():
        return samples, probabilities
    return (
        np.concatenate([np.zeros(LEAD * FRAME, samples.dtype), samples]),
        np.concatenate([np.zeros(LEAD, probabilities.dtype), probabilities]),
    )


def _pause_at(frame: int, probabilities: np.ndarray) -> int:
    """The length of the pause around a frame."""
    is_quiet = probabilities <= POSSIBLE_SPEECH
    before, after = is_quiet[max(0, frame - LONGEST_PAUSE) : frame][::-1], is_quiet[frame : frame + LONGEST_PAUSE]
    return sum(len(side) if side.all() else int(np.argmin(side)) for side in (before, after))


class VoiceDetector:
    def __init__(self, path: Path = WEIGHTS):
        data = Path(path).read_bytes()
        if hashlib.sha256(data).hexdigest() != WEIGHTS_SHA256:
            raise ValueError(f"{Path(path).name} is damaged")
        self._weights = _tensors(data)

    def probabilities(self, samples: np.ndarray) -> np.ndarray:
        """How likely somebody speaks in each frame, 0 to 1.

        A guess begins in the middle of what the microphone hears. So the detector first hears the
        beginning backwards.
        """
        count = SECONDS_BEFORE * SAMPLE_RATE // FRAME
        if len(samples) == 0:
            return self.raw_probabilities(samples)
        return self.raw_probabilities(np.pad(samples, (count * FRAME, 0), "symmetric"))[count:]

    def raw_probabilities(self, samples: np.ndarray) -> np.ndarray:
        """The same with silence before the recording, as in the original."""
        count = -(-len(samples) // FRAME)
        if count == 0:
            return np.zeros(0, np.float32)
        padded = np.zeros(_BEFORE + count * FRAME, np.float32)
        padded[_BEFORE : _BEFORE + len(samples)] = samples
        frames = _sliding(padded, _BEFORE + FRAME)[::FRAME]
        # In parts, or a dictation of half an hour would need a gigabyte.
        features = np.concatenate([self._features(frames[i : i + _PART]) for i in range(0, count, _PART)])
        states = np.maximum(self._remember(features), 0)
        return _sigmoid(states @ self._weights["final_conv.weight"][0, :, 0] + self._weights["final_conv.bias"])

    def _features(self, frames: np.ndarray) -> np.ndarray:
        frames = np.pad(frames, ((0, 0), (0, _MIRRORED)), "reflect")
        # Frames, time, features from here on.
        spectrum = _sliding(frames, _WINDOW)[:, ::_HOP] @ self._weights["stft_conv.weight"][:, 0].T
        half = spectrum.shape[-1] // 2
        features = np.hypot(spectrum[..., :half], spectrum[..., half:])
        for name, stride in (("conv1", 1), ("conv2", 2), ("conv3", 2), ("conv4", 1)):
            features = self._convolve(name, features, stride)
        return features[:, 0]

    def _convolve(self, name: str, features: np.ndarray, stride: int) -> np.ndarray:
        weight = self._weights[f"{name}.weight"]
        windows = _sliding(np.pad(features, ((0, 0), (1, 1), (0, 0))), 3)[:, ::stride]
        flat = windows.reshape(*windows.shape[:2], -1)
        return np.maximum(flat @ weight.reshape(len(weight), -1).T + self._weights[f"{name}.bias"], 0)

    def _remember(self, features: np.ndarray) -> np.ndarray:
        """The LSTM, the only part that goes from frame to frame."""
        weights = self._weights
        inputs = features @ weights["lstm_cell.weight_ih"].T
        inputs += weights["lstm_cell.bias_ih"] + weights["lstm_cell.bias_hh"]
        recurrent = weights["lstm_cell.weight_hh"]
        output = cell = np.zeros(_CELLS, np.float32)
        outputs = np.empty_like(features)
        for index, frame in enumerate(inputs):
            enter, keep, new, leave = (frame + recurrent @ output).reshape(4, _CELLS)
            cell = _sigmoid(keep) * cell + _sigmoid(enter) * np.tanh(new)
            output = outputs[index] = _sigmoid(leave) * np.tanh(cell)
        return outputs


def _sliding(array: np.ndarray, length: int) -> np.ndarray:
    """All windows along the second axis (or the only one)."""
    return np.lib.stride_tricks.sliding_window_view(array, length, axis=min(1, array.ndim - 1))


def _sigmoid(values: np.ndarray) -> np.ndarray:
    return 1 / (1 + np.exp(-values))


def _tensors(data: bytes) -> dict[str, np.ndarray]:
    """The safetensors format: the length of a JSON header, the header, the numbers."""
    start = 8 + int.from_bytes(data[:8], "little")
    header = json.loads(data[8:start])
    header.pop("__metadata__", None)
    return {
        name: np.frombuffer(
            data, "<f4", int(np.prod(tensor["shape"])), start + tensor["data_offsets"][0]
        ).reshape(tensor["shape"])
        for name, tensor in header.items()
    }

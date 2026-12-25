"""Pure text and language rules applied to Whisper output."""

import unicodedata

NO_SPEECH_THRESHOLD = 0.6
LOW_CONFIDENCE_LOGPROB = -1.0

# Phrases Whisper invents for silence or noise. Compared without case or punctuation.
CREDITS = (
    "altyazı mk",
    "izlediğiniz için teşekkürler",
    "abone olmayı unutmayın",
    "thanks for watching",
)
HALLUCINATIONS = CREDITS + ("thank you", "you")


def choose_language(probs: dict[str, float]) -> str:
    """Return the likelier of Turkish and English, ignoring every other language."""
    return "en" if probs.get("en", 0.0) > probs.get("tr", 0.0) else "tr"


def clean_text(segments: list[dict]) -> str:
    """Join the spoken segments, or return "" if all that is left is a hallucination."""
    text = " ".join(" ".join(s["text"] for s in segments if not _is_silence(s)).split())
    return "" if _comparison_key(text) in _HALLUCINATION_KEYS else text


def without_credits(segments: list[dict]) -> list[dict]:
    """Drop the end of a video that Whisper hears in the silence after the speech."""
    if segments and _comparison_key(segments[-1]["text"]) in _CREDIT_KEYS:
        return segments[:-1]
    return segments


def repeats_itself(text: str) -> bool:
    """Whether three words in a row occur twice, as when Whisper goes round in circles."""
    words = [_comparison_key(word) or word for word in text.split()]
    runs = [tuple(words[i : i + 3]) for i in range(len(words) - 2)]
    return len(set(runs)) < len(runs)


def _is_silence(segment: dict) -> bool:
    return (
        segment["no_speech_prob"] > NO_SPEECH_THRESHOLD
        and segment["avg_logprob"] < LOW_CONFIDENCE_LOGPROB
    )


def _comparison_key(text: str) -> str:
    # str.lower() has no Turkish rules, so all four forms of the letter i become "i".
    lowered = text.replace("İ", "i").lower().replace("ı", "i")
    kept = "".join(c for c in lowered if not unicodedata.category(c).startswith("P"))
    return " ".join(kept.split())


_CREDIT_KEYS = frozenset(_comparison_key(phrase) for phrase in CREDITS)
_HALLUCINATION_KEYS = frozenset(_comparison_key(phrase) for phrase in HALLUCINATIONS)

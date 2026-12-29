"""Pure text and language rules applied to Whisper output."""

import unicodedata
import zlib

NO_SPEECH_THRESHOLD = 0.6
LOW_CONFIDENCE_LOGPROB = -1.0

# Phrases Whisper invents for silence or noise. Compared without case or punctuation.
CREDITS = (
    "altyazı mk",
    "çeviri ve altyazı mk",
    "izlediğiniz için teşekkürler",
    "abone olmayı unutmayın",
    "thanks for watching",
)
HALLUCINATIONS = CREDITS + ("thank you", "you")
# Somebody may really say these, so only guesses are kept free of them.
GUESSED_CREDITS = CREDITS + (
    "izlediğiniz için teşekkür ederim",
    "izlediğiniz için teşekkür ederiz",
    "bu videoyu izlediğiniz için teşekkür ederim",
)

# A text that zlib makes this much smaller says the same again and again.
MAX_COMPRESSION_RATIO = 2.4
# So many rounds may be a loop, if there are more words than fit into the time. Very fast speech has 7
# words a second. The longest round has so many words.
ROUNDS_OF_A_LOOP = 6
MOST_WORDS_PER_SECOND = 9
LONGEST_ROUND = 12

# Languages whose words Whisper writes in Latin letters. For others nothing is taken for foreign.
LATIN = frozenset("tr en de fr es it pt nl sv da no fi pl cs sk hu ro hr sl et lv lt id ms vi az sq ca gl eu is".split())

SIGNS = "µºª\u2126"
LONGEST_SYMBOL = 2
MOST_FOREIGN = 0.3  # of the letters

# Seconds. Even "thank you" takes longer; the end of the word before is shorter. Nobody needs longer
# for the longest of these phrases.
SHORTEST_THANKS = 0.35
LONGEST_THANKS = 4.0
# So likely the language of the phrase has to be: for a hum it is not.
LIKELY_LANGUAGE = 0.3


def clean_text(segments: list[dict]) -> str:
    """Join the spoken segments, or return "" if all that is left is a hallucination."""
    return without_hallucination(" ".join(s["text"] for s in segments if not _is_silence(s)))


def without_hallucination(text: str) -> str:
    text = " ".join(text.split())
    key = _comparison_key(text)
    # A single full stop is no speech either.
    return "" if not key or key in _HALLUCINATION_KEYS else text


def may_become_hallucination(text: str) -> bool:
    """Whether `without_hallucination` drops the text, or might once more words follow it."""
    if not text:
        return False
    words = _comparison_key(text).split()
    return any(phrase.split()[: len(words)] == words for phrase in _HALLUCINATION_KEYS)


def without_credits(segments: list[dict]) -> list[dict]:
    """Drop the end of a video that Whisper hears after the speech, or instead of unclear speech."""
    if not segments:
        return segments
    *others, last = segments
    words = last["text"].split()
    for start in range(len(words)):
        if _comparison_key(" ".join(words[start:])) in _CREDIT_KEYS:
            return others + ([{**last, "text": " ".join(words[:start])}] if start else [])
    return segments


def without_inventions(segments: list[dict], speech_in) -> list[dict]:
    """Drop what Whisper made up for a rest of the recording after the last word.

    `speech_in` gives the seconds of speech in the window that begins at a segment's "seek".
    """
    def is_real(segment):
        speech = speech_in(segment["seek"])
        if _comparison_key(segment["text"]) in _INVENTION_KEYS:
            return speech >= SHORTEST_THANKS
        return speech > 0

    return [segment for segment in segments if is_real(segment)]


def is_said(text: str, speech: float, probability: float) -> bool:
    """False for a phrase that Whisper likes to invent, if it does not fit the seconds of speech or if
    its language is unlikely."""
    if _comparison_key(text) not in _INVENTION_KEYS:
        return True
    return SHORTEST_THANKS <= speech <= LONGEST_THANKS and probability >= LIKELY_LANGUAGE


def within(segments: list[dict], seconds: float) -> list[dict]:
    """Drop segments that begin after the end of the audio, where Whisper goes on in the silence."""
    return [segment for segment in segments if segment["start"] < seconds - 0.1]


def without_loops(text: str, speech: float) -> str:
    """Keep the first round of a decoder's loop, and what follows it. `speech` is in seconds.

    People repeat themselves, and codes have many zeros. So nothing is cut unless there are more words
    than anybody can say in that time.
    """
    words = text.split()
    if len(words) <= MOST_WORDS_PER_SECOND * speech:
        return " ".join(words)
    keys = [_comparison_key(word) or word for word in words]
    start = 0
    while start < len(keys):
        for length in range(1, min(LONGEST_ROUND, (len(keys) - start) // 2) + 1):
            end = start + length
            while end < len(keys) and keys[end] == keys[end - length]:
                end += 1
            if (end - start) // length >= ROUNDS_OF_A_LOOP:
                # A round that is not complete belongs to the loop only if the text ends in it.
                rest = end if end == len(keys) else end - (end - start) % length
                del words[start + length : rest], keys[start + length : rest]
                break
        start += 1
    return " ".join(words)


def squeezes(text: str) -> bool:
    data = text.encode()
    return len(data) > MAX_COMPRESSION_RATIO * len(zlib.compress(data))


def without_foreign_words(text: str, languages) -> tuple[str, bool]:
    """The text without words in letters that none of the languages is written in, and whether the rest
    can be trusted: with many of them Whisper has lost its way."""
    if not LATIN.issuperset(languages):
        return text, True
    words = text.split()
    foreign = [word for word in words if _is_foreign(word)]
    if not foreign:
        return text, True
    letters, others = (sum(c.isalpha() for word in some for c in word) for some in (words, foreign))
    kept = " ".join(word for word in words if not _is_foreign(word))
    return kept, others <= MOST_FOREIGN * letters


def _is_foreign(word: str) -> bool:
    """Signs such as µ and º and a Greek letter or two, as in Δt, are at home in every language."""
    names = [unicodedata.name(c, "LATIN") for c in word if c.isalpha() and c not in SIGNS and unicodedata.category(c) != "Lm"]
    others = [name for name in names if "LATIN" not in name]
    return len(others) > LONGEST_SYMBOL or any(not name.startswith("GREEK") for name in others)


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


_CREDIT_KEYS = frozenset(_comparison_key(phrase) for phrase in GUESSED_CREDITS)
_HALLUCINATION_KEYS = frozenset(_comparison_key(phrase) for phrase in HALLUCINATIONS)
_INVENTION_KEYS = _CREDIT_KEYS | _HALLUCINATION_KEYS

"""Which language is spoken, among those that the user speaks."""

ALLOWED = ("tr", "en")

# A stretch decides for itself only if it is long and the model is sure. Before, and with an accent,
# the language of what came before is the better guess: a hum passes for English.
CLEAR_SECONDS = 2.0
CLEAR_SECONDS_LATER = 1.2  # if what follows is known as well
CLEAR_PROBABILITY = 0.85
CLEAR_SHARE = 0.95  # among the allowed languages


def likeliest(probabilities: dict[str, float], allowed=ALLOWED) -> str:
    """The first one if none is heard."""
    return max(allowed, key=lambda language: probabilities.get(language, 0.0))


def clear_language(
    probabilities: dict[str, float], seconds: float, allowed=ALLOWED, enough: float = CLEAR_SECONDS
) -> str | None:
    best = likeliest(probabilities, allowed)
    probability = probabilities.get(best, 0.0)
    total = sum(probabilities.get(language, 0.0) for language in allowed)
    if seconds < enough or probability < CLEAR_PROBABILITY or probability < CLEAR_SHARE * total:
        return None
    return best


def languages_of(
    stretches: list[tuple[dict, float]], before: str | None = None, allowed=ALLOWED
) -> tuple[list[str], int]:
    """One language for each stretch, given as probabilities and seconds of speech.

    An unclear one has the language of the clear ones around it, and if those differ, the likelier of the
    two. Also returns how many of the languages do not depend on what may follow.
    """
    clear = [
        clear_language(probabilities, seconds, allowed, CLEAR_SECONDS_LATER) for probabilities, seconds in stretches
    ]
    certain = max((index + 1 for index, language in enumerate(clear) if language), default=0)
    if before is None and not certain:
        total = {
            language: sum(probabilities.get(language, 0.0) * seconds for probabilities, seconds in stretches)
            for language in allowed
        }
        return [likeliest(total, allowed)] * len(stretches), 0
    found = []
    for index, language in enumerate(clear):
        if language is None:
            after = next((later for later in clear[index:] if later), None)
            around = [neighbour for neighbour in (before, after) if neighbour]
            found.append(likeliest(stretches[index][0], around))
        else:
            found.append(language)
            before = language
    return found, certain

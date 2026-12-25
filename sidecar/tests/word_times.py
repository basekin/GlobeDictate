"""Print {"text", "lang", "words": [[word, start, end]]} for each WAV, for the live typing simulation."""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from whisper_server import DEFAULT_MODEL, Transcriber, read_wav


def main():
    transcriber = Transcriber(DEFAULT_MODEL)
    import mlx_whisper

    results = []
    for path in sys.argv[1:]:
        samples = read_wav(path)
        text, language = transcriber.transcribe(samples)
        timed = mlx_whisper.transcribe(
            samples,
            path_or_hf_repo=DEFAULT_MODEL,
            language=language,
            condition_on_previous_text=False,
            word_timestamps=True,
        )
        words = [
            [word["word"].strip(), float(word["start"]), float(word["end"])]
            for segment in timed["segments"]
            for word in segment["words"]
        ]
        results.append({"text": text, "lang": language, "words": words})
    print(json.dumps(results, ensure_ascii=False))


if __name__ == "__main__":
    main()

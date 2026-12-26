#!/usr/bin/env python3
"""Lists the dictations that Globe Dictate has kept on this Mac, or shows one as a time line.

usage: recordings.py [--folder <recordings folder>] list
       recordings.py [--folder <recordings folder>] show [<name, or its beginning> | last]

They are kept only if that was switched on by hand (see README). This script only reads.
"""
import argparse
import json
import sys
import wave
from pathlib import Path

FOLDER = Path.home() / "Library/Application Support/GlobeDictate/recordings"


def events_of(folder: Path) -> list[dict]:
    """The events, without lines that are damaged."""
    events = []
    try:
        lines = (folder / "events.jsonl").read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeDecodeError):
        return []
    for line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            events.append(event)
    return events


def seconds_of(folder: Path) -> float | None:
    try:
        with wave.open(str(folder / "audio.wav"), "rb") as audio:
            return audio.getnframes() / audio.getframerate()
    except (OSError, EOFError, wave.Error, ZeroDivisionError):
        return None


def dictations(root: Path) -> list[Path]:
    if not root.is_dir():
        return []
    return sorted(f for f in root.iterdir() if f.is_dir() and not f.is_symlink() and (f / "events.jsonl").is_file())


def value(events: list[dict], name: str, key: str, default=""):
    """From the last event of that name."""
    for event in reversed(events):
        if event.get("event") == name and key in event:
            return event[key]
    return default


def plain(text) -> str:
    """On one line, and without anything that a terminal would obey."""
    return "".join(c if c.isprintable() else " " for c in str(text))


def print_list(root: Path) -> None:
    found = dictations(root)
    if not found:
        print(f"nothing in {root}")
    for folder in found:
        events, seconds = events_of(folder), seconds_of(folder)
        length = f"{seconds:6.1f} s" if seconds is not None else "no audio"
        result, word = value(events, "result", "result", "?"), value(events, "typing-ended", "word")
        text = plain(value(events, "final", "text"))
        print(plain(f"{folder.name:<22} {length}  {result:<15} {word:<28} "
                    f"{value(events, 'target', 'app'):<26} {text[:60]}"))


def describe(event: dict) -> str:
    name, text = event.get("event"), f"\"{plain(event.get('text', ''))}\""
    span = f"{event.get('from', 0):.1f}-{event.get('to', 0):.1f} s, took {event.get('cost', 0):.2f} s"
    if name == "guess":
        return f"guess   {span}{', in a pause' if event.get('in-pause') else ''}  {text if 'text' in event else 'no answer'}"
    if name == "cut":
        where = "at a pause" if event.get("at-pause") else "without a pause"
        return f"cut     {span}, {where}{'' if event.get('accepted') else ', not accepted'}  {text}"
    if name == "preparation":
        return f"final   {span}, final text ready up to {event.get('end', 0):.1f} s"
    if name == "nobody":
        return f"nobody  {event.get('from', 0):.1f}-{event.get('to', 0):.1f} s, asked {event.get('count')} times"
    if name == "type":
        return f"type    {text}"
    if name == "delete":
        return f"delete  {event.get('count')}  {text}"
    rest = ", ".join(f"{k} {plain(v)}" for k, v in event.items() if k not in ("t", "event"))
    return f"{plain(name):<7} {rest}"


def print_one(folder: Path) -> None:
    print(folder)
    typed = ""
    for event in events_of(folder):
        if event.get("event") == "type":
            typed += str(event.get("text", ""))
        elif event.get("event") == "delete":
            typed = typed[: max(0, len(typed) - len(str(event.get("text", ""))))]
        print(f"{event.get('t', 0):8.3f}  {describe(event)}")
    print(f"\ntyped in the end: \"{plain(typed)}\"")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--folder", type=Path, default=FOLDER)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list")
    commands.add_parser("show").add_argument("name", nargs="?", default="last")
    arguments = parser.parse_args()
    if arguments.command == "list":
        print_list(arguments.folder)
        return 0
    found = dictations(arguments.folder)
    if arguments.name != "last":
        found = [f for f in found if f.name == arguments.name] or [f for f in found if f.name.startswith(arguments.name)]
    if not found:
        print("no such dictation", file=sys.stderr)
        return 1
    print_one(found[-1])
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(0)

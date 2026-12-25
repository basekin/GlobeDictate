"""Replaces the original module in Globe Dictate: word timestamps are not available."""


def add_word_timestamps(**_):
    raise RuntimeError("word timestamps are not part of this build")

#!/usr/bin/env python3
"""Build the Portuguese Zipf index from the wordfreq 3.1.1 wheel (requires msgpack)."""

import gzip
import sys
from unicodedata import normalize
from zipfile import ZipFile

import msgpack


def main():
    with ZipFile(sys.argv[1]) as wheel:
        raw = gzip.decompress(wheel.read("wordfreq/data/small_pt.msgpack.gz"))
    header, *bins = msgpack.unpackb(raw, raw=False)
    if header != {"format": "cB", "version": 1}:
        raise ValueError("Unsupported wordfreq format")
    frequencies = {
        normalize("NFC", word): 900 - index
        for index, words in enumerate(bins)
        for word in words
        if word.isalpha()
    }
    print("# wordfreq 3.1.1 (Robyn Speer), CC BY-SA 4.0. See Resources/WordFrequencyNotice.md.")
    for word, zipf in sorted(frequencies.items()):
        print(f"{word}\t{zipf}")


if __name__ == "__main__":
    main()

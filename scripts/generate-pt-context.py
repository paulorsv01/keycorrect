#!/usr/bin/env python3
"""Count Portuguese words in local and sentence-level contexts from Tatoeba."""

import bz2
from collections import Counter, deque
import re
import sys
from unicodedata import normalize

TOKEN = re.compile(r"[^\W\d_]+|[^\s]|\n")


def main():
    vocabulary = {}
    with open(sys.argv[2], encoding="utf-8") as index:
        for line in index:
            if not line.startswith("#"):
                word, frequency = line.split("\t")
                vocabulary[word] = int(frequency)

    words, pairs, triples, sentence_pairs = (Counter() for _ in range(4))
    seen = set()
    with bz2.open(sys.argv[1], "rt", encoding="utf-8") as rows:
        for row in rows:
            _, language, text = row.rstrip("\n").split("\t", 2)
            if language != "por":
                continue
            text = normalize("NFC", text.lower())
            if text in seen:
                continue
            seen.add(text)
            previous = prior = ""
            sentence = deque(maxlen=12)
            for token in TOKEN.findall(text):
                if token.isalpha():
                    words[token] += 1
                    if previous in vocabulary and token in vocabulary:
                        pairs[f"{previous} {token}"] += 1
                        if prior in vocabulary:
                            triples[f"{prior} {previous} {token}"] += 1
                    if token in vocabulary:
                        for anchor in sentence:
                            if anchor != token and anchor in vocabulary and min(vocabulary[anchor], vocabulary[token]) <= 540:
                                a, b = sorted((token, anchor))
                                sentence_pairs[f"~{a} {b}"] += 1
                    sentence.append(token)
                    prior, previous = previous, token
                else:
                    prior = previous = ""
                    if token in ".!?;\n":
                        sentence.clear()

    data = {token: count for token, count in words.items() if token in vocabulary}
    data.update((key, count) for key, count in pairs.items() if count >= 3)
    data.update((key, count) for key, count in triples.items() if count >= 3)
    for key, count in sentence_pairs.items():
        left, right = key[1:].split(" ")
        if count >= 5 or (count >= 2 and max(vocabulary[left], vocabulary[right]) <= 480):
            data[key] = count
    data["*"] = sum(words.values())
    print("# Tatoeba Portuguese context counts, CC BY 2.0 FR. See Resources/WordFrequencyNotice.md.")
    for key, count in sorted(data.items()):
        print(f"{key}\t{count}")


if __name__ == "__main__":
    main()

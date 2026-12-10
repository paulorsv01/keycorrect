#!/usr/bin/env python3
"""Generate the pt-BR accent index from the UTF-8 VERO Hunspell dictionary."""

from collections import defaultdict
from pathlib import Path
import re
import sys
import unicodedata

SOURCE = "79195b017e6d70151337856c59e7d13d311d6630"
LETTERS = re.compile(r"[a-záàâãéêíóôõúüç]{2,40}\Z")


def affixes(path):
    rules = defaultdict(list)
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        parts = line.split()
        if len(parts) < 5 or parts[0] not in ("PFX", "SFX"):
            continue
        kind, flag, strip, addition, condition = parts[:5]
        ending = kind == "SFX"
        strip = "" if strip == "0" else strip
        addition, _, continuations = addition.partition("/")
        if "ý" in continuations or "Ý" in continuations:
            continue
        pattern = re.compile(condition + "$" if ending else "^" + condition)
        rules[flag].append((ending, strip, "" if addition == "0" else addition, pattern))
    return rules


def forms(path, rules):
    for line in path.read_text(encoding="utf-8-sig").splitlines()[1:]:
        entry = line.split("\t", 1)[0]
        word, _, flags = entry.partition("/")
        # VERO uses ý for forbidden words and Ý for words excluded from suggestions.
        # Keep NOSUGGEST forms as blockers so suggestions cannot override them.
        if not LETTERS.fullmatch(word):
            continue
        yield word, "ý" not in flags and "Ý" not in flags
        for flag in flags:
            for ending, strip, addition, condition in rules.get(flag, ()):
                if not condition.search(word):
                    continue
                if ending and word.endswith(strip):
                    yield word.removesuffix(strip) + addition, "ý" not in flags and "Ý" not in flags
                elif not ending and word.startswith(strip):
                    yield addition + word.removeprefix(strip), "ý" not in flags and "Ý" not in flags


def folded(word):
    return "".join(c for c in unicodedata.normalize("NFD", word) if not unicodedata.combining(c))


def main():
    directory = Path(sys.argv[1])
    groups = {}
    accent_keys = set()
    for word, suggestible in forms(directory / "pt_BR.dic", affixes(directory / "pt_BR.aff")):
        if not LETTERS.fullmatch(word):
            continue
        key = folded(word)
        if key != word:
            accent_keys.add(key)
        if key == word or not suggestible:
            groups[key] = ""
        else:
            previous = groups.setdefault(key, word)
            if previous != word:
                groups[key] = ""

    # Keep accent collisions as empty rows. Plain words unrelated to accents need no row.
    print(f"# VERO {SOURCE}. Distributed under MPL 2.0. See Resources/Third-Party-Notices.txt.")
    for key in sorted(accent_keys):
        print(f"{key}\t{groups[key]}")


if __name__ == "__main__":
    main()

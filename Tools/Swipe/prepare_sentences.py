#!/usr/bin/env python3
"""Write held-out Bangla sentences for the sentence-level swipe benchmark.

Two public sets, neither copied into this repository:

- Dakshina (Roark et al., 2020), `bn/romanized/bn.romanized.rejoined.{dev,test}.native.txt`:
  sentences from Bangla Wikipedia.
- BanglaTLit (Fahim et al., 2024), `BanglaTLiT_val.csv` and `BanglaTLiT_test.csv`,
  column `text_bengali`: comments from social media.

obadh-lm is trained without these sentences: its data step drops every
training sentence that shares a 5-gram with one of its benchmark sentences
(13,948, the distinct lines of these four files up to normalization; see the
obadh-lm model card). Its BanglaTLit data is the train split only.

Output, one sentence per line: `split<TAB>source<TAB>id<TAB>words`, where
split is `dev` (Dakshina dev, BanglaTLit validation) or `test`. A sentence
ends at `।`, `?`, `!`, a full stop outside a number, or a line break. A test
sentence that also occurs in dev is left out.

Usage: prepare_sentences.py <obadh-romanization-data> <out.tsv>
"""
import csv
import re
import sys
import unicodedata
from pathlib import Path

# The boundaries the engine's n-gram corpus builder split on, kept so the
# benchmark is the one the 1.1 results were measured on.
BOUNDARY = re.compile(r"[।!?]+|(?<!\d)[.](?!\d)|[\r\n]+")
# What is stripped from the ends of a word, as in the 1.1 benchmark.
EDGE = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~।॥…“”‘’—–"


def sentences(text):
    for part in BOUNDARY.split(unicodedata.normalize("NFC", text)):
        words = [word.strip(EDGE) for word in part.split()]
        words = [word for word in words if word]
        if len(words) >= 2:
            yield words


def read(root, split):
    name = {"dev": "dev", "test": "test"}[split]
    path = root / "dakshina" / "dakshina_dataset_v1.0" / "bn" / "romanized" / f"bn.romanized.rejoined.{name}.native.txt"
    for number, line in enumerate(path.open(encoding="utf-8")):
        for part, words in enumerate(sentences(line)):
            yield "dakshina", f"{number}.{part}", words
    name = {"dev": "BanglaTLiT_val.csv", "test": "BanglaTLiT_test.csv"}[split]
    with (root / "banglatlit" / name).open(encoding="utf-8", newline="") as handle:
        for row in csv.DictReader(handle):
            for part, words in enumerate(sentences(row["text_bengali"])):
                yield "banglatlit", f"{row['id']}.{part}", words


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    root = Path(sys.argv[1]).expanduser()
    seen = set()
    counts = {}
    with open(sys.argv[2], "w", encoding="utf-8") as out:
        for split in ("dev", "test"):
            for source, identifier, words in read(root, split):
                key = " ".join(words)
                if key in seen:
                    continue
                seen.add(key)
                out.write(f"{split}\t{source}\t{identifier}\t{key}\n")
                counts[split, source] = counts.get((split, source), (0, 0))
                counts[split, source] = (counts[split, source][0] + 1, counts[split, source][1] + len(words))
    for (split, source), (lines, words) in sorted(counts.items()):
        print(f"{split} {source}: {lines} sentences, {words} words")

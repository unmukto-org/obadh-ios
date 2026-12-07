#!/usr/bin/env python3
"""Encode a swipe vocabulary for the iOS decoder (Shared/Sources/Swipe).

Input is "roman<TAB>text<TAB>frequency" lines: the key path, what a commit
inserts, and how common the word is. The Bangla input is the engine-verified
phonetic vocabulary produced by obadh-android's `gesture-lexicon` tool (see
docs/swipe-typing.md). The layout written here is documented in
SwipeLexicon.swift.

`--exclude` takes the engine's suggestion safety list (data/safety/suppression.tsv):
a swipe is always a guess, so a word the engine never offers on its own must
never be the result of one.

Usage: build_swipe_lexicon.py <in.tsv> <out.bin> [--frequency count|aosp] [--limit N]
           [--exclude suppression.tsv] [--metadata out.json] [--note key=value ...]
"""
import argparse
import hashlib
import json
import math
import struct
import unicodedata
from pathlib import Path


def collapse(roman: str) -> bytes:
    keys = bytearray()
    for c in roman.lower():
        k = ord(c) - 97
        if not 0 <= k < 26:
            return b""
        if not keys or keys[-1] != k:
            keys.append(k)
    return bytes(keys)


def canonical(word: str) -> str:
    """The engine's safety-list matching form: NFC, joiners ignored."""
    return unicodedata.normalize("NFC", word).replace("\u200c", "").replace("\u200d", "")


def encode(rows, frequency_kind):
    best = {}
    for roman, text, frequency in rows:
        keys = collapse(roman)
        encoded = text.encode()
        if len(keys) < 2 or len(keys) > 32 or not 0 < len(encoded) <= 255:
            continue
        if frequency_kind == "aosp":
            # AOSP stores a log frequency in one byte. Against a Zipf curve the
            # English list measures about 15 steps to the natural-log unit.
            log_frequency = 16 * frequency / 15
        else:
            log_frequency = 16 * math.log(frequency + 1)
        value = max(1, min(255, round(log_frequency)))
        identity = (keys, encoded)
        best[identity] = max(best.get(identity, 0), value)
    entries = sorted(best.items(), key=lambda e: (e[0][0][0] * 26 + e[0][0][-1], -e[1], e[0][0], e[0][1]))
    buckets = [0] * (26 * 26 + 1)
    for (keys, _), _ in entries:
        buckets[keys[0] * 26 + keys[-1] + 1] += 1
    for i in range(1, len(buckets)):
        buckets[i] += buckets[i - 1]
    table = bytearray()
    blob = bytearray()
    for (keys, text), value in entries:
        table += struct.pack("<IBBBB", len(blob), len(keys), len(text), value, 0)
        blob += keys + text
    header_size = 16 + len(buckets) * 4
    header = struct.pack("<4sIII", b"OBSW", 1, len(entries), header_size + len(table))
    return header + struct.pack(f"<{len(buckets)}I", *buckets) + bytes(table) + bytes(blob), len(entries)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--frequency", choices=["count", "aosp"], default="count")
    parser.add_argument("--limit", type=int, default=0)
    parser.add_argument("--exclude", type=Path)
    parser.add_argument("--metadata", type=Path)
    parser.add_argument("--note", action="append", default=[], help="key=value recorded in the metadata")
    args = parser.parse_args()
    rows = []
    for line in args.source.read_text().splitlines():
        roman, text, frequency = line.split("\t")
        rows.append((roman, text, int(frequency)))
    excluded = 0
    if args.exclude:
        listed = {canonical(line.split("\t")[0]) for line in args.exclude.read_text().splitlines() if line.strip()}
        kept = [row for row in rows if canonical(row[1]) not in listed]
        excluded = len(rows) - len(kept)
        rows = kept
    if args.limit:
        rows = sorted(rows, key=lambda r: -r[2])[: args.limit]
    data, count = encode(rows, args.frequency)
    args.destination.write_bytes(data)
    if args.metadata:
        metadata = {"format": 1, "entries": count, "words": len({row[1] for row in rows}),
                    "excluded_spellings": excluded, "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "source_sha256": hashlib.sha256(args.source.read_bytes()).hexdigest()}
        metadata.update(dict(note.split("=", 1) for note in args.note))
        args.metadata.write_text(json.dumps(metadata, indent=2) + "\n")
    print(f"{count} entries, {len(data):,} bytes, {excluded} spellings excluded")

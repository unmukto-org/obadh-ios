#!/usr/bin/env python3
"""Read an AOSP static dictionary (format 202, Apache-2.0 data) into
"word<TAB>word<TAB>frequency" lines, the same TSV shape as the Bangla glide
vocabulary. Used only to give the offline swipe evaluation an English lexicon
of realistic size; nothing derived from it ships in the keyboard.

Usage: read_aosp_dictionary.py <main_en-US.dict> <out.tsv>
"""
import struct
import sys
from pathlib import Path


def read(data: bytes):
    magic, version, _flags, header = struct.unpack_from(">IHHI", data)
    assert magic == 0x9BC13AFE and version == 202, (hex(magic), version)
    words = []

    def char(pos):
        b = data[pos]
        if b >= 0x20:
            return chr(b), pos + 1
        return chr(int.from_bytes(data[pos:pos + 3], "big")), pos + 3

    stack = [(header, "")]
    while stack:
        pos, prefix = stack.pop()
        count = data[pos]; pos += 1
        if count & 0x80:
            count = ((count & 0x7F) << 8) | data[pos]; pos += 1
        for _ in range(count):
            flags = data[pos]; pos += 1
            text = prefix
            if flags & 0x20:
                while data[pos] != 0x1F:
                    c, pos = char(pos); text += c
                pos += 1
            else:
                c, pos = char(pos); text += c
            frequency = None
            if flags & 0x10:
                frequency = data[pos]; pos += 1
            kind = flags & 0xC0
            size = {0x00: 0, 0x40: 1, 0x80: 2, 0xC0: 3}[kind]
            if size:
                relative = int.from_bytes(data[pos:pos + size], "big")
                if relative:
                    stack.append((pos + relative, text))
                pos += size
            if flags & 0x08:
                pos += struct.unpack_from(">H", data, pos)[0]
            if flags & 0x04:
                while True:
                    b = data[pos]; pos += 1
                    pos += {0x10: 1, 0x20: 2, 0x30: 3}[b & 0x30]
                    if not b & 0x80:
                        break
            if frequency is not None and not flags & 0x03:
                words.append((text, frequency))
    return words


if __name__ == "__main__":
    words = read(Path(sys.argv[1]).read_bytes())
    rows = []
    for word, frequency in words:
        key = "".join(c for c in word.lower() if "a" <= c <= "z")
        if len(key) >= 1 and all(c.isalpha() or c in "'-" for c in word) and word.isascii():
            rows.append((key, word, frequency))
    rows.sort(key=lambda r: (-r[2], r[0]))
    Path(sys.argv[2]).write_text("".join(f"{k}\t{w}\t{f}\n" for k, w, f in rows))
    print(f"{len(words)} entries, {len(rows)} ASCII words")

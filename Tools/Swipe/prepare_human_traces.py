#!/usr/bin/env python3
"""Convert public recordings of people swiping words into the one-JSON-line-
per-word form `swipe-eval human` reads:

    {"word", "w", "rh", "top", "pts": [[x, y, ms], ...]}

`w` is the keyboard width, `rh` the height of a letter row and `top` the top of
the first letter row, all in the units of the points.

Two sources, both MIT licensed, both evaluation data only and never copied into
this repository:

  howweswipe  Leiva et al., "How We Swipe", MobileHCI 2021, https://osf.io/sj67f
              (the unzipped swipelogs directory)
  futo        FUTO, swipe.futo.org, https://huggingface.co/datasets/futo-org/swipe.futo.org
              (one of its .jsonl files)

Usage: prepare_human_traces.py howweswipe|futo <source> <out.jsonl>
"""
import json
import sys
from pathlib import Path


def how_we_swipe(source: Path, destination: Path) -> None:
    written = 0
    with destination.open("w") as out:
        for log in sorted(source.glob("*.log")):
            current = None
            def flush():
                nonlocal current, written
                if current and len(current["pts"]) >= 2 and current.pop("ended") and not current.pop("err"):
                    out.write(json.dumps(current, separators=(",", ":")) + "\n")
                    written += 1
                current = None
            for line in log.read_text(errors="replace").splitlines()[1:]:
                f = line.split(" ")
                if len(f) < 12:
                    continue
                try:
                    t, w, h, x, y = int(f[1]), float(f[2]), float(f[3]), float(f[4 + 1]), float(f[4 + 2])
                except ValueError:
                    continue
                event, word, err = f[4], f[10], f[11] == "1"
                if event == "touchstart":
                    flush()
                    # Three letter rows whose centres sit at 0.145, 0.43 and 0.71
                    # of the keyboard height, measured from where swipes begin.
                    current = {"word": word, "w": w, "rh": round(h * 0.2825, 3), "top": round(h * 0.004, 3),
                               "err": err, "t0": t, "pts": [[x, y, 0]], "ended": False}
                elif current and not current["ended"] and current["word"] == word:
                    current["pts"].append([x, y, t - current["t0"]])
                    if event == "touchend":
                        current["ended"] = True
            flush()
    print(f"wrote {written} traces")


def futo(source: Path, destination: Path) -> None:
    written = 0
    with source.open() as lines, destination.open("w") as out:
        for line in lines:
            row = json.loads(line)
            data = row.get("data") or []
            if len(data) < 2:
                continue
            w, h = row["canvas_width"], row["canvas_height"]
            t0 = data[0]["t"]
            # The canvas is exactly the three letter rows.
            out.write(json.dumps({
                "word": row["word"], "w": w, "rh": round(h / 3, 3), "top": 0,
                "pts": [[round(p["x"] * w, 2), round(p["y"] * h, 2), p["t"] - t0] for p in data],
            }, separators=(",", ":")) + "\n")
            written += 1
    print(f"wrote {written} traces")


if __name__ == "__main__":
    {"howweswipe": how_we_swipe, "futo": futo}[sys.argv[1]](Path(sys.argv[2]), Path(sys.argv[3]))

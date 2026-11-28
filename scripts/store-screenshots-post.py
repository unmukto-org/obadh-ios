#!/usr/bin/env python3
"""Finishes raw store captures from scripts/store-screenshots.sh.

    store-screenshots-post.py <raw-dir> <out-dir> <name>[=<output name>] ...
        [--island] [--size WxH] [--sheet sheet.png]

Each raw capture is the full framebuffer (`<name>.png`, content into the
rounded corners) plus the masked capture of the same frame
(`<name>.mask.png`). With --island the black Dynamic Island from the mask is
painted onto the full frame. Output is RGB (no alpha). --size resizes to the
target width and centre-crops the height (the 6.5-inch slot from a 6.9-inch
capture). --crop TOP,HEIGHT then cuts a full-width card band (the
input field and suggestion strip close up). --sheet writes a labelled
contact sheet of the outputs.
"""
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFont


def finish(raw: Path, name: str, island: bool) -> Image.Image:
    full = Image.open(raw / f"{name}.png").convert("RGBA")
    if island:
        mask = Image.open(raw / f"{name}.mask.png").convert("RGBA")
        # Island pixels: opaque black in the mask capture where the full frame
        # shows something else. Only the top band; the corners are left alone.
        band = int(full.height * 0.06)
        diff = ImageChops.difference(full.convert("RGB"), mask.convert("RGB")).convert("L")
        opaque = mask.getchannel("A")
        keep = Image.new("L", full.size, 0)
        sel = Image.eval(diff, lambda v: 255 if v > 0 else 0)
        sel = ImageChops.multiply(sel, Image.eval(opaque, lambda v: 255 if v == 255 else 0))
        keep.paste(sel.crop((0, 0, full.width, band)), (0, 0))
        full.paste(mask, (0, 0), keep)
    return full.convert("RGB")


def fit(image: Image.Image, size: str) -> Image.Image:
    width, height = (int(v) for v in size.split("x"))
    scaled = image.resize((width, round(image.height * width / image.width)), Image.LANCZOS)
    top = (scaled.height - height) // 2
    return scaled.crop((0, top, width, top + height))


def sheet(paths, out: Path):
    thumbs = []
    for path in paths:
        im = Image.open(path)
        t = im.resize((360, round(im.height * 360 / im.width)), Image.LANCZOS)
        thumbs.append((path.stem, t))
    cols = min(6, len(thumbs))
    rows = (len(thumbs) + cols - 1) // cols
    cell_h = max(t.height for _, t in thumbs) + 40
    canvas = Image.new("RGB", (cols * 380 + 20, rows * cell_h + 20), (128, 128, 128))
    draw = ImageDraw.Draw(canvas)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 20)
    except OSError:
        font = ImageFont.load_default()
    for i, (label, t) in enumerate(thumbs):
        x, y = 20 + (i % cols) * 380, 20 + (i // cols) * cell_h
        canvas.paste(t, (x, y))
        draw.text((x, y + t.height + 6), label, fill=(255, 255, 255), font=font)
    canvas.save(out)


def main(argv):
    raw, out = Path(argv[0]), Path(argv[1])
    island = "--island" in argv
    size = argv[argv.index("--size") + 1] if "--size" in argv else None
    sheet_path = Path(argv[argv.index("--sheet") + 1]) if "--sheet" in argv else None
    crop = argv[argv.index("--crop") + 1] if "--crop" in argv else None
    skip = {"--island"} | ({size} if size else set()) | ({str(sheet_path)} if sheet_path else set()) \
        | ({crop} if crop else set())
    names = [a for a in argv[2:] if not a.startswith("--") and a not in skip]
    out.mkdir(parents=True, exist_ok=True)
    written = []
    for item in names:
        src, _, dst = item.partition("=")
        image = finish(raw, src, island)
        if size:
            image = fit(image, size)
        if crop:
            top, height = (int(v) for v in crop.split(","))
            image = image.crop((0, top, image.width, top + height))
        path = out / f"{dst or src}.png"
        image.save(path)
        written.append(path)
        print(path, image.size, image.mode)
    if sheet_path and written:
        sheet(written, sheet_path)


if __name__ == "__main__":
    main(sys.argv[1:])

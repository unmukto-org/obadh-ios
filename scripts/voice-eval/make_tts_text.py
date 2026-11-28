"""Pick the sentences for the synthetic conversational test set.

160 casual Bangladeshi messages from the BanglaTLit test split (MIT) and 40
Dakshina test sentences (Wikipedia prose, CC BY-SA, evaluation only), each
assigned a voice in turn. The clips themselves are generated with ElevenLabs
text to speech and never leave the eval directory: they are test data, not
training data, and are not redistributed.

Usage: python make_tts_text.py <romanization-data dir> <out.json>
"""
import csv, json, random, re, sys, unicodedata

BANGLA_ONLY = re.compile(r"^[ঀ-৿‌‍ ,।?!]+$")

# Library voices with a Bangla label (creative_list_voices, languages=["bn"]):
# Bangladeshi and West Bengal speakers, male and female.
VOICES = [
    ("bfMUJiA14KTxVfym025s", "Tanvir", "m", "bd"),
    ("bAflOx3qWJ0dSskWpOUH", "Israt", "f", "bd"),
    ("5QAN7gENd9yBd9RhMZSW", "Tarikur", "m", "bd"),
    ("pDooiQ9wKIe8k6NdwYPz", "Liza", "f", "bd"),
    ("DILxRymqpFvk807E7A8C", "Mehedi", "m", "bd"),
    ("vWju0yMKPn1ekbYm8GIc", "Niharika", "f", "bd"),
    ("yBrGXLW1RaXDUjUf3kQi", "Tazim", "m", "bd"),
    ("8e81Dm4CldjBZSlArGoT", "Rimjhim", "f", "wb"),
    ("M1KiKiMnzMhC9Ud1juCH", "Asadullah", "m", "bd"),
    ("TMEKx8dp8tMyjFHMU2YO", "Palak", "f", "wb"),
    ("eM84FpDatw6DWP4RF1iB", "Aslam", "m", "bd"),
    ("nUarI71Lei0IFt1ybDm1", "Swati", "f", "wb"),
    ("0zPq3gNzRIaZuvHlblph", "Amaresh", "m", "wb"),
    ("3DF5lO2rtqNp6A9emuj0", "Girija", "f", "wb"),
    ("GuSivqtqi1qfWxEuGhqa", "Dipankar", "m", "wb"),
    ("6fKdJFZHa5oCXNSVGieE", "Mahmood", "m", "bd"),
]


def usable(text, lo, hi):
    text = unicodedata.normalize("NFC", text.strip())
    words = text.split()
    return text if lo <= len(words) <= hi and BANGLA_ONLY.match(text) else None


def main(data_dir, out_path):
    rng = random.Random(28)
    with open(f"{data_dir}/banglatlit/BanglaTLiT_test.csv", newline="") as f:
        casual = sorted({t for r in csv.DictReader(f) if (t := usable(r["text_bengali"], 4, 15))})
    with open(f"{data_dir}/dakshina/dakshina_dataset_v1.0/bn/romanized/bn.romanized.rejoined.test.native.txt") as f:
        prose = sorted({t for line in f if (t := usable(line, 5, 15))})
    picked = [("banglatlit", t) for t in rng.sample(casual, 160)] + [("dakshina", t) for t in rng.sample(prose, 40)]
    rng.shuffle(picked)
    items = []
    for i, (source, text) in enumerate(picked):
        voice_id, name, gender, region = VOICES[i % len(VOICES)]
        items.append({"id": f"tts_{i:03d}", "source": source, "ref": text,
                      "voice_id": voice_id, "voice": name, "gender": gender, "region": region})
    json.dump(items, open(out_path, "w"), ensure_ascii=False, indent=1)
    print(len(items), "items,", sum(len(x["ref"]) for x in items), "characters")


if __name__ == "__main__":
    main(*sys.argv[1:])

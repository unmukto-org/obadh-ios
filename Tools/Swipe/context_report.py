#!/usr/bin/env python3
"""Summarise `swipe-eval sentences --results` and put intervals on the gains.

Prints, for all swiped words and for each source, how often each reader's
first choice (and top three) was the intended word, the gain of context
scoring over the fixed bonus, and what look-back changed. Intervals are 95%
bootstrap intervals from resampling whole sentences, since the words of one
sentence are not independent.

Usage: context_report.py <results.tsv> [--samples 2000]
"""
import argparse
import csv
from collections import defaultdict

import numpy as np

READERS = ("none", "bonus", "context", "lookback")


def load(path):
    with open(path, encoding="utf-8", newline="") as handle:
        return list(csv.DictReader(handle, delimiter="\t", quoting=csv.QUOTE_NONE))


def interval(per_sentence, samples, random):
    """Mean of a ratio of sums over sentences, with a bootstrap interval.

    `per_sentence` is an array of (numerator, denominator) rows."""
    totals = per_sentence.sum(0)
    picks = random.integers(0, len(per_sentence), size=(samples, len(per_sentence)))
    sums = per_sentence[picks].sum(1)
    ratios = sums[:, 0] / sums[:, 1]
    low, high = np.percentile(ratios, [2.5, 97.5])
    return totals[0] / totals[1], low, high


def report(title, rows, samples, random):
    if not rows:
        return
    sentences = defaultdict(list)
    for row in rows:
        sentences[row["source"], row["sentence"]].append(row)
    groups = list(sentences.values())

    def stat(value):
        table = np.array([[sum(value(row) for row in group), len(group)] for group in groups], dtype=np.float64)
        return interval(table, samples, random)

    def show(label, value, signed=False):
        mean, low, high = stat(value)
        form = "{:+.2f} ({:+.2f} to {:+.2f})" if signed else "{:.2f}% ({:.2f} to {:.2f})"
        print(f"  {label}: " + form.format(100 * mean, 100 * low, 100 * high) + (" points" if signed else ""))

    print(f"{title}: {len(rows)} swiped words in {len(groups)} sentences")
    for size in (1, 3, 32):
        show(f"intended word in the decoder's top {size}", lambda row: 0 <= int(row["pool"]) < size)
    for reader in READERS:
        show(f"{reader:8} first", lambda row: int(row[reader]) == 0)
        show(f"{reader:8} top 3", lambda row: 0 <= int(row[reader]) < 3)
    show("lookback first, after revisions", lambda row: int(row["lookbackFinal"]))
    first = lambda name: (lambda row: int(row[name]) == 0)
    show("context over bonus, first", lambda row: first("context")(row) - first("bonus")(row), signed=True)
    show("context over none, first", lambda row: first("context")(row) - first("none")(row), signed=True)
    show("context over bonus, top 3",
         lambda row: (0 <= int(row["context"]) < 3) - (0 <= int(row["bonus"]) < 3), signed=True)
    show("lookback (after revisions) over bonus, first",
         lambda row: int(row["lookbackFinal"]) - first("bonus")(row), signed=True)
    show("lookback (after revisions) over context, first",
         lambda row: int(row["lookbackFinal"]) - first("context")(row), signed=True)
    missed = [row for row in rows if int(row["bonus"]) != 0]
    reachable = sum(1 for row in missed if 0 <= int(row["pool"]) < 32)
    recovered = sum(1 for row in missed if int(row["context"]) == 0)
    broken = sum(1 for row in rows if int(row["bonus"]) == 0 and int(row["context"]) != 0)
    print(f"  bonus misses: {len(missed)}; intended word among the 32 asked about: {reachable} "
          f"({100 * reachable / max(1, len(missed)):.1f}%); context reads {recovered} of them right "
          f"and gets {broken} wrong that the bonus had right")
    revised = [int(row["revised"]) for row in rows]
    fixed, broke, sideways = revised.count(1), revised.count(2), revised.count(3)
    total = fixed + broke + sideways
    if total:
        print(f"  look-back changed {total} words ({100 * total / len(rows):.2f}% of swipes): {fixed} made right, "
              f"{broke} made wrong ({100 * broke / total:.1f}% of changes, {100 * broke / len(rows):.3f}% of swipes), "
              f"{sideways} wrong either way")
    for column in ("decodeMs", "contextMs", "lookbackMs"):
        values = np.array([float(row[column]) for row in rows])
        print(f"  {column}: mean {values.mean():.3f} p50 {np.percentile(values, 50):.2f} "
              f"p99 {np.percentile(values, 99):.2f} max {values.max():.2f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("results")
    parser.add_argument("--samples", type=int, default=2000)
    arguments = parser.parse_args()
    rows = load(arguments.results)
    random = np.random.default_rng(1)
    report("all", rows, arguments.samples, random)
    for source in sorted({row["source"] for row in rows}):
        report(source, [row for row in rows if row["source"] == source], arguments.samples, random)
    report("first word of a sentence", [row for row in rows if row["position"] == "0"], arguments.samples, random)
    report("later words", [row for row in rows if row["position"] != "0"], arguments.samples, random)

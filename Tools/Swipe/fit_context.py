#!/usr/bin/env python3
"""Fit how the swipe decoder weighs the next-word model.

Input is the output of
`swipe-eval sentences ... --split dev --source banglatlit --features dev.f32`:
for each swiped word of those sentences, one row per candidate the
decoder asked the next-word model about, with a flag for the intended word, the
decoder's own score, and the context measurements of
`SwipeContextRescorer.Feature`. The final score is the decoder's score plus a
weighted sum of those measurements. The weights are trained so that a softmax
over one swipe's candidates puts its mass on the intended word; the decoder's
score keeps a weight of one.

Fit on BanglaTLit only. Dakshina is CC BY-SA 4.0 and is used to measure, never
to train (docs/swipe-typing.md).

Usage: fit_context.py <dev.f32> [--swift out.swift] [--pool 32] [--margin 2.0] [--alternatives 3]
"""
import argparse

import numpy as np

FEATURES = 9  # SwipeContextRescorer.Feature.allCases.count


def load(path):
    data = np.fromfile(path, dtype="<f4").reshape(-1, FEATURES + 3)
    return data[:, 0].astype(np.int64), data[:, 1], data[:, 2].astype(np.float64), data[:, 3:].astype(np.float64)


def spans(groups):
    starts = np.flatnonzero(np.r_[True, groups[1:] != groups[:-1]])
    return starts, np.diff(np.r_[starts, len(groups)])


def fit(groups, labels, base, features, l2, steps=3000, rate=0.02):
    deviation = features.std(0) + 1e-6
    x = features / deviation
    starts, sizes = spans(groups)
    w = np.zeros(x.shape[1])
    m = np.zeros_like(w)
    v = np.zeros_like(w)
    for step in range(1, steps + 1):
        score = base + x @ w
        e = np.exp(score - np.repeat(np.maximum.reduceat(score, starts), sizes))
        p = e / np.repeat(np.add.reduceat(e, starts), sizes)
        gradient = x.T @ (p - labels) / len(starts) + l2 * w
        m = 0.9 * m + 0.1 * gradient
        v = 0.999 * v + 0.001 * gradient * gradient
        w -= rate * (m / (1 - 0.9 ** step)) / (np.sqrt(v / (1 - 0.999 ** step)) + 1e-8)
    return w / deviation


def accuracy(groups, labels, score):
    starts, sizes = spans(groups)
    top = np.repeat(np.maximum.reduceat(score, starts), sizes)
    return np.minimum(1, np.add.reduceat(labels * (score >= top), starts)).mean()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("features")
    parser.add_argument("--swift")
    parser.add_argument("--l2", type=float, default=1e-4)
    parser.add_argument("--pool", type=int, default=32)
    parser.add_argument("--margin", type=float, default=2.0)
    parser.add_argument("--alternatives", type=int, default=3)
    arguments = parser.parse_args()
    groups, labels, base, features = load(arguments.features)
    # Every fifth swipe is kept back to see that the fit carries over.
    held = groups % 5 == 0
    w = fit(groups[~held], labels[~held], base[~held], features[~held], arguments.l2)
    print(f"swipes: {len(np.unique(groups))}, candidates: {len(groups)}")
    for name, mask in (("fitted on", ~held), ("kept back", held)):
        before = accuracy(groups[mask], labels[mask], base[mask])
        after = accuracy(groups[mask], labels[mask], base[mask] + features[mask] @ w)
        print(f"{name}: first choice {before:.4f} -> {after:.4f} (of swipes whose word was asked about)")
    w = fit(groups, labels, base, features, arguments.l2)
    print("weights:", ", ".join(f"{value:.5f}" for value in w))
    if arguments.swift:
        with open(arguments.swift, "w") as out:
            out.write("/// How the swipe decoder weighs the engine's next-word model: one weight per\n")
            out.write("/// `SwipeContextRescorer.Feature`, in that order, fitted by\n")
            out.write("/// Tools/Swipe/fit_context.py on swiped sentences of BanglaTLit's validation\n")
            out.write("/// split, and the look-back settings chosen on the development sentences.\n")
            out.write("/// See docs/swipe-typing.md.\n")
            out.write("/// Do not edit by hand.\n")
            out.write("public enum SwipeContextWeights {\n")
            out.write("    public static let fitted: [Float] = [\n        ")
            out.write(", ".join(f"{value:.5f}" for value in w))
            out.write("\n    ]\n")
            out.write("    /// How many of the decoder's candidates are asked about.\n")
            out.write(f"    public static let poolSize = {arguments.pool}\n")
            out.write("    /// How much better a pair of swipes must read with another first word\n")
            out.write("    /// before the first word is changed.\n")
            out.write(f"    public static let lookBackMargin: Float = {arguments.margin}\n")
            out.write("    /// How many readings of the previous swipe are weighed, the written one\n")
            out.write("    /// included.\n")
            out.write(f"    public static let lookBackAlternatives = {arguments.alternatives}\n")
            out.write("}\n")

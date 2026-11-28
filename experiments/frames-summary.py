#!/usr/bin/env python3
"""Summarize a Dota 2 timedemo per-frame CSV (the file named after +timedemoquit <demo> <csv>).

  frames-summary.py frames.csv [first_counter last_counter] [--label NAME] [--header]

Prints one tab-separated line. Uses the "frame start delta" column (seconds between frame
starts). Only rows whose "demo tick" counter is inside [first, last] are used.

  avg_fps      frames / total time
  low1_fps     1 / mean frame time of the slowest 1% of frames (at least 1 frame)
  low01_fps    same for the slowest 0.1%
  hitches      frames longer than 2x the median frame time

A timedemo renders as fast as it can, so these are engine throughput numbers, not the FPS or
frame pacing of a real match.
"""
import csv
import math
import statistics
import sys

COLUMNS = ["label", "frames", "seconds", "avg_fps", "low1_fps", "low01_fps",
           "p50_ms", "p99_ms", "max_ms", "hitches"]


def low_fps(sorted_desc, fraction):
    tail = sorted_desc[:max(1, math.floor(len(sorted_desc) * fraction))]
    return len(tail) / sum(tail)


def summarize(path, first=None, last=None):
    deltas = []
    with open(path, newline="") as f:
        for row in csv.DictReader(f):
            if not row or not row.get("demo tick"):
                continue
            counter = int(row["demo tick"])
            if (first is None or counter >= first) and (last is None or counter <= last):
                deltas.append(float(row["frame start delta"]))
    if first is None:
        deltas = deltas[1:]  # the first row of a file has no previous frame (delta 0)
    if not deltas or min(deltas) <= 0:
        sys.exit(f"frames-summary: no usable frames in {path} for range {first}-{last}")
    if first is not None and len(deltas) != last - first + 1:
        sys.exit(f"frames-summary: expected {last - first + 1} frames in {first}-{last}, found {len(deltas)}")
    ordered = sorted(deltas, reverse=True)
    median = statistics.median(deltas)
    return {
        "frames": len(deltas),
        "seconds": f"{sum(deltas):.3f}",
        "avg_fps": f"{len(deltas) / sum(deltas):.2f}",
        "low1_fps": f"{low_fps(ordered, 0.01):.2f}",
        "low01_fps": f"{low_fps(ordered, 0.001):.2f}",
        "p50_ms": f"{median * 1000:.2f}",
        "p99_ms": f"{ordered[max(0, math.ceil(len(ordered) * 0.01) - 1)] * 1000:.2f}",
        "max_ms": f"{ordered[0] * 1000:.2f}",
        "hitches": sum(1 for d in deltas if d > 2 * median),
    }


def main(argv):
    args, label, header = [], None, False
    it = iter(argv)
    for a in it:
        if a == "--label":
            label = next(it)
        elif a == "--header":
            header = True
        else:
            args.append(a)
    if len(args) not in (1, 3):
        sys.exit(__doc__)
    first, last = (int(args[1]), int(args[2])) if len(args) == 3 else (None, None)
    result = summarize(args[0], first, last)
    result["label"] = label or args[0]
    if header:
        print("\t".join(COLUMNS))
    print("\t".join(str(result[c]) for c in COLUMNS))


if __name__ == "__main__":
    main(sys.argv[1:])

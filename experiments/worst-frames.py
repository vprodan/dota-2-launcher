#!/usr/bin/env python3
"""The worst frames left in the fight window, across runs of one window, and which of them recur.

  worst-frames.py [--ms 20] [--top 12] <run folder>...

Reads each run's frames.csv and the fight window from run.txt (fight_window=<first>-<last>), the same
rows frames-summary.py uses ("frame start delta", rows whose demo tick is inside the window). Runs are
grouped by window. Per window it lists every frame at or over --ms (default 20 ms) in any run, merged
across runs by counter (a frame one counter away in another run is the same frame), with:

  counter   the demo tick counter of the row (the frame that ended late is the one before it)
  runs      in how many of the window's runs it is at or over the threshold
  ms        its frame time in each run that has it (min-max)
  at_s      seconds since the run's first timedemo frame (min-max)
  kind      "start"  : 6.3-6.8 s after the first frame in every run that has it (the timedemo's start
                       event, FINDINGS 2026-11-25, "The warm hitch frames with no shader work")
            "fixed"  : the same counter in at least half of the runs (replay content or a set miss)
            "random" : otherwise

Nothing is started; read-only on the run folders.
"""
import csv
import statistics
import sys
from collections import defaultdict
from pathlib import Path


def window_of(run):
    for line in (run / "run.txt").read_text(errors="replace").splitlines():
        if line.startswith("fight_window="):
            a, b = line.split("=", 1)[1].split("-")
            return int(a), int(b)
    return None


def frames(run, first, last):
    rows = []
    t0 = None
    with open(run / "frames.csv", newline="") as f:
        for row in csv.DictReader(f):
            if not row or not row.get("demo tick"):
                continue
            c = int(row["demo tick"])
            t = float(row["frame start time"])
            if t0 is None:
                t0 = t
            if first <= c <= last:
                rows.append((c, float(row["frame start delta"]) * 1000, t - t0))
    return rows


def main(argv):
    ms, top, runs = 20.0, 12, []
    it = iter(argv)
    for a in it:
        if a == "--ms":
            ms = float(next(it))
        elif a == "--top":
            top = int(next(it))
        else:
            runs.append(Path(a))
    by_window = defaultdict(list)
    for r in runs:
        w = window_of(r)
        if w and (r / "frames.csv").exists():
            by_window[w].append(r)
    for w, rs in sorted(by_window.items()):
        events = []  # (counter, ms, at_s, run index)
        medians = []
        for i, r in enumerate(rs):
            fr = frames(r, *w)
            if not fr:
                continue
            medians.append(statistics.median(x[1] for x in fr))
            events += [(c, d, t, i) for c, d, t in fr if d >= ms]
        events.sort()
        merged = []  # list of lists of events with counters within 1 of the cluster's first
        for e in events:
            if merged and e[0] - merged[-1][0][0] <= 1:
                merged[-1].append(e)
            else:
                merged.append([e])
        n = len(rs)
        print(f"window {w[0]}-{w[1]}: {n} runs ({', '.join(r.name for r in rs)}); median frame "
              f"{min(medians):.1f}-{max(medians):.1f} ms; frames >= {ms:g} ms: {len(events)}")
        print("  counter  runs  ms           at_s         kind")
        rows = []
        for cl in merged:
            seen = len({e[3] for e in cl})
            ds = [e[1] for e in cl]
            ts = [e[2] for e in cl]
            if all(6.3 <= t <= 6.8 for t in ts):
                kind = "start"
            elif seen * 2 >= n and n > 1:
                kind = "fixed"
            else:
                kind = "random"
            rows.append((max(ds), cl[0][0], seen, min(ds), max(ds), min(ts), max(ts), kind))
        for mx, c, seen, lo, hi, tlo, thi, kind in sorted(rows, reverse=True)[:top]:
            print(f"  {c:7d}  {seen}/{n}   {lo:5.1f}-{hi:5.1f}  {tlo:5.2f}-{thi:5.2f}  {kind}")
        print()


if __name__ == "__main__":
    main(sys.argv[1:])

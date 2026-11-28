#!/usr/bin/env python3
"""Match MoltenVK's activity log to hitch frames of one bench run.

  mvk-hitches.py .local/results/bench-<label>-<timestamp> [first_counter last_counter]

  (run from the repo root: experiments/mvk-hitches.py ...)

The run must have been made with
  MVK_CONFIG_PERFORMANCE_TRACKING=1 MVK_CONFIG_ACTIVITY_PERFORMANCE_LOGGING_STYLE=1 experiments/bench.sh ...
so stdout.log holds one timestamped "[mvk-info] <activity> performance ... latest: N ms" line
per MoltenVK activity.

Limits: the log lines carry wall-clock time and the frames carry engine time. The offset between
the two clocks is not known, so it is fitted: the offset that puts the most logged work inside
hitch frames wins. Treat per-frame attribution as approximate; the totals do not depend on it.
"Complete MTLCommandBuffer" is GPU completion time measured off the main thread, so it is listed
but does not by itself explain a long frame.
"""
import collections
import csv
import re
import statistics
import sys

EVENT = re.compile(r"([\d.]+) \[mvk-info\] (.+?) performance avg: [\d.]+ ms, latest: ([\d.]+) ms")
NOT_CPU_WORK = {"Frame interval", "Complete MTLCommandBuffer", "Access MTLCommandQueue"}


def main(argv):
    if len(argv) not in (1, 3):
        sys.exit(__doc__)
    run = argv[0]
    if len(argv) == 3:
        first, last = int(argv[1]), int(argv[2])
    else:  # default: the measured window of that run, as bench.sh recorded it
        window = re.search(r"fight_window=(\d+)-(\d+)", open(run + "/run.txt").read())
        if not window:
            sys.exit("mvk-hitches: give the first and last counter (run.txt has no fight_window line)")
        first, last = int(window.group(1)), int(window.group(2))
    launch = float(re.search(r"launch_epoch=([\d.]+)", open(run + "/run.txt").read()).group(1))
    events = []
    for line in open(run + "/stdout.log", errors="replace"):
        m = EVENT.match(line)
        if m:
            events.append((float(m.group(1)) - launch, m.group(2), float(m.group(3))))
    if not events:
        sys.exit("mvk-hitches: no MoltenVK activity lines in stdout.log (was tracking enabled?)")
    frames = [(int(r["demo tick"]), float(r["frame start time"]), float(r["frame start delta"]))
              for r in csv.DictReader(open(run + "/frames.csv")) if r.get("demo tick")]
    window = [f for f in frames if first <= f[0] <= last]
    median = statistics.median(f[2] for f in window)
    hitches = [f for f in window if f[2] > 2 * median]

    def table(rows):
        total = collections.defaultdict(lambda: [0, 0.0, 0.0])
        for _, name, ms in rows:
            t = total[name]
            t[0] += 1
            t[1] += ms
            t[2] = max(t[2], ms)
        for name, t in sorted(total.items(), key=lambda kv: -kv[1][1]):
            print(f"{t[0]:7d} {t[1]:10.1f} {t[2]:9.1f}  {name}")

    print("whole run (count, total ms, max ms):")
    table(events)

    work = [e for e in events if e[1] not in NOT_CPU_WORK and e[2] >= 3]
    score, offset = max(
        (sum(e[2] for f in hitches for e in work if f[1] - f[2] + c <= e[0] <= f[1] + c), c)
        for c in (i / 1000 for i in range(-3000, 3000, 5)))
    print(f"\nfitted clock offset {offset:+.3f} s (logged work of 3+ ms inside hitch frames: {score:.0f} ms)")

    start, end = window[0][1] - window[0][2] + offset, window[-1][1] + offset
    print(f"\nmeasured window {first}-{last}, {len(window)} frames, median {median * 1000:.2f} ms "
          f"(count, total ms, max ms):")
    table([e for e in events if start <= e[0] <= end])

    print(f"\n{len(hitches)} hitch frames (counter, frame ms | logged CPU-side work | GPU completion):")
    for f in sorted(hitches, key=lambda f: -f[2]):
        inside = [e for e in events if f[1] - f[2] + offset <= e[0] <= f[1] + offset]
        by = collections.defaultdict(lambda: [0, 0.0])
        for _, name, ms in inside:
            by[name][0] += 1
            by[name][1] += ms
        cpu = sorted(((n, v) for n, v in by.items() if n not in NOT_CPU_WORK), key=lambda kv: -kv[1][1])[:2]
        cpu_text = "; ".join(f"{n} x{v[0]} {v[1]:.1f} ms" for n, v in cpu if v[1] >= 0.5) or "none"
        gpu = by.get("Complete MTLCommandBuffer", [0, 0.0])
        print(f"{f[0]} {f[2] * 1000:7.1f} | {cpu_text} | x{gpu[0]} {gpu[1]:.1f} ms")


if __name__ == "__main__":
    main(sys.argv[1:])

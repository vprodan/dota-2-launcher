#!/usr/bin/env python3
"""The engine's own per-frame profile of bench.sh runs: budget groups by time per frame, or a diff of two sets.

  experiments/profile-summary.py <run>...                       one run, or the mean of several
  experiments/profile-summary.py -a <run>... -b <run>...        variant (-b) against baseline (-a)
  options: --stat avg|p50|p95|p99|max (default avg)   --min MS (hide groups below, default 0.01)
           --results DIR (where variant names are looked up; default .local/results/ of this checkout)

Each <run> is a run folder (a shell glob such as '.local/results/bench-x-*' works) or a variant name: the
label without its trailing "-<n>" run number (labels x-1, x-2, x-3 are variant x), as in ab-compare.py.

The input is timedemo_profile.csv in the run folder, the engine's VProf lite (`vprof_lite_auto` 1, the stock
default), which bench.sh copies only when that run wrote it (run.txt profile=fresh). Columns of the game's
file: per budget group the number of frames it was active in, Active* (over those frames), All* (over every
frame, 0 where the group did not run) and Max (in seconds in the file; shown here in ms). This tool uses All*:
milliseconds per frame. A run whose run.txt says profile=stale or missing has no profile and stops the tool; a
run made before bench.sh recorded it (no profile= line) is used with a warning (its copy cannot be dated).

What the numbers are (read from the files, 2026-12-01):
  - Window: the whole timedemo playback, from demo playback start (after loading; about 120-150 frames of
    the seek before the play window's first counter, without the seek's long first frames) to the timedemo's
    end. NOT the fight window that bench.sh's FPS numbers use. The output says so and gives the counts.
  - FrameTotal is the main thread's frame. Its average is close to the mean frame time in frames.csv over the
    play window (printed as a check: within 0.05 ms in `fresh`, about 0.45 ms lower in `blast`; the profiled
    frames are not exactly the play window's). The file does not name threads; the groups are taken as the
    main thread's work (inferred: the top-level groups below add up to FrameTotal).
  - Groups nest. Top level (marked *; inferred from 22 runs, their sum is FrameTotal within 0.03 ms in most
    runs, up to 0.7 ms more in runs with long frames): Client Rendering, Client Simulation,
    ClientProcessNetworking, Unaccounted, InterpolationLatch, Present_RenderDevice, Input Handling, SDL. Inside
    them: Client Simulation = ClientSimulateTick + ClientSimulateFrame exactly; Frame Boundary, PanoramaUI,
    HUD, Networking, Client Physics, ... sit inside one of the top-level groups, which one the file does not
    say. So the shares add up to more than 100%; the top level adds up to about 100%.

Diff verdict per group (as ab-compare.py): "lower"/"higher" when the two sides' ranges (min-max over the
runs) do not overlap AND the gap between them is larger than the wider range; "apart, gap within spread"
when they do not overlap but the gap is smaller; otherwise "overlap" (no measurable difference). With fewer
than 3 runs a side the diff is marked SCREEN (not a measurement by the method).
"""
import argparse
import csv
import glob
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RESULTS = os.path.join(os.path.dirname(HERE), ".local", "results")
TOP_LEVEL = ("Client Rendering", "Client Simulation", "ClientProcessNetworking", "Unaccounted",
             "InterpolationLatch", "Present_RenderDevice", "Input Handling", "SDL")
STATS = {"avg": "AllAvg", "p50": "AllP50", "p95": "AllP95", "p99": "AllP99", "max": "Max"}
MIN_RUNS = 3


def read_kv(path):
    out = {}
    try:
        with open(path, errors="replace") as f:
            for line in f:
                k, sep, v = line.rstrip("\n").partition("=")
                if sep:
                    out.setdefault(k, v)
    except OSError:
        pass
    return out


def resolve(items, results):
    folders = []
    for it in items:
        if os.path.isdir(it):
            folders.append(it)
            continue
        hits = sorted(glob.glob(it)) if any(c in it for c in "*?[") else []
        if not hits:  # a variant name or a label
            for d in sorted(glob.glob(os.path.join(results, "bench-*"))):
                lab = read_kv(os.path.join(d, "run.txt")).get("label", "")
                var = lab.rsplit("-", 1)[0] if lab.rsplit("-", 1)[-1].isdigit() else lab
                if var == it or lab == it:
                    hits.append(d)
        if not hits:
            sys.exit(f"profile-summary: nothing matches {it!r} (not a folder, glob or variant in {results})")
        folders.extend(h for h in hits if os.path.isdir(h))
    seen, out = set(), []
    for f in folders:
        key = os.path.realpath(f)
        if key not in seen:
            seen.add(key)
            out.append(f)
    return out


def window(run):
    """(play first, last), (fight first, last) from run.txt; None where not recorded."""
    def pair(s):
        try:
            a, b = s.split("-")
            return int(a), int(b)
        except (AttributeError, ValueError):
            return None
    play = pair(run.get("play_window"))
    if play is None:  # older runs: from the game arguments
        args = run.get("args", "").split()
        try:
            play = (int(args[args.index("+timedemo_start") + 1]), int(args[args.index("+timedemo_end") + 1]))
        except (ValueError, IndexError):
            play = None
    return play, pair(run.get("fight_window"))


def frames_mean_ms(folder, first, last):
    """Mean frame time (ms) in frames.csv over counters first-last and the frame count; None without data."""
    deltas = []
    try:
        with open(os.path.join(folder, "frames.csv"), newline="") as f:
            for row in csv.DictReader(f):
                if row and row.get("demo tick") and first <= int(row["demo tick"]) <= last:
                    deltas.append(float(row["frame start delta"]))
    except OSError:
        return None
    return (1000 * sum(deltas) / len(deltas), len(deltas)) if deltas else None


def load(folder, warnings):
    run = read_kv(os.path.join(folder, "run.txt"))
    name = os.path.basename(os.path.normpath(folder))
    state = run.get("profile", "")
    path = os.path.join(folder, "timedemo_profile.csv")
    if state.startswith(("stale", "missing")):
        sys.exit(f"profile-summary: {name}: this run wrote no profile (run.txt profile={state})")
    if not os.path.isfile(path):
        sys.exit(f"profile-summary: {name}: no timedemo_profile.csv")
    if not state:
        warnings.append(f"{name}: run made before bench.sh recorded the profile's write time; "
                        "its copy is assumed to be this run's")
    groups = {}
    try:  # a game killed while writing leaves a cut-off file
        with open(path, newline="") as f:
            rows = csv.reader(f)
            head = [h.strip() for h in next(rows)]
            for r in rows:
                if not r:
                    continue
                d = dict(zip(head, (c.strip() for c in r)))
                g = {k: float(d[k]) for k in head if k not in ("BudgetGroup", "NumSamples")}
                g["Max"] *= 1000  # seconds in the file
                g["NumSamples"] = int(d["NumSamples"])
                groups[d["BudgetGroup"]] = g
    except (StopIteration, KeyError, ValueError):
        sys.exit(f"profile-summary: {name}: timedemo_profile.csv is cut off or malformed")
    if "FrameTotal" not in groups:
        sys.exit(f"profile-summary: {name}: no FrameTotal row")
    play, fight = window(run)
    check = None
    if play:
        check = frames_mean_ms(folder, *play)
        play_frames = play[1] - play[0] + 1
        if groups["FrameTotal"]["NumSamples"] < 0.9 * play_frames:
            warnings.append(f"{name}: profile has {groups['FrameTotal']['NumSamples']} frames, fewer than the "
                            f"play window's {play_frames}: not this run's playback?")
    return {"name": name, "groups": groups, "play": play, "fight": fight, "check": check,
            "label": run.get("label", name)}


def window_lines(runs):
    if not runs:
        sys.exit("profile-summary: no run folders match")
    r0 = runs[0]
    samples = [r["groups"]["FrameTotal"]["NumSamples"] for r in runs]
    lines = []
    if r0["play"]:
        p, f = r0["play"], r0["fight"]
        fight = f"the fight window {f[0]}-{f[1]}" if f else "the fight window"
        lines.append(f"window: the whole timedemo playback ({min(samples)}-{max(samples)} frames profiled against "
                     f"{p[1] - p[0] + 1} counters {p[0]}-{p[1]}: the play window plus the end of the seek before "
                     f"it); NOT {fight} of bench.sh's FPS numbers")
    else:
        lines.append(f"window: the whole timedemo playback ({min(samples)}-{max(samples)} frames); NOT the fight window")
    checks = [(r["groups"]["FrameTotal"]["AllAvg"], r["check"][0]) for r in runs if r["check"]]
    if checks:
        lines.append("check: FrameTotal avg " + ", ".join(f"{a:.2f}" for a, _ in checks) +
                     " ms against frames.csv's mean frame over the play window " +
                     ", ".join(f"{b:.2f}" for _, b in checks) + " ms")
    top = statistics.mean(sum(r["groups"].get(g, {}).get("AllAvg", 0.0) for g in TOP_LEVEL) for r in runs)
    total = statistics.mean(r["groups"]["FrameTotal"]["AllAvg"] for r in runs)
    lines.append(f"groups: the main thread's frame (inferred); they nest: * top level (sum {top:.3f} against FrameTotal "
                 f"{total:.3f} ms), the others inside them, so all shares add up to more than 100%")
    return lines


def values(runs, group, col):
    """Per run the group's value; 0 where a run lacks the group (it never ran)."""
    return [r["groups"].get(group, {}).get(col, 0.0) for r in runs]


def mark(group):
    return "* " + group if group in TOP_LEVEL else "  " + group


def order(runs, col):
    names = set()
    for r in runs:
        names.update(r["groups"])
    return sorted(names, key=lambda g: (g != "FrameTotal", -statistics.mean(values(runs, g, col))))


def single(runs, col, minimum):
    print(f"profile-summary: {len(runs)} run(s): " + ", ".join(r["name"] for r in runs))
    for line in window_lines(runs):
        print(line)
    print(f"statistic: {col} per frame in ms (mean of the runs; range over the runs)")
    total = statistics.mean(values(runs, "FrameTotal", col))
    rows = [("group", "ms", "range", "share", "p50", "p95", "p99", "max", "frames")]
    for g in order(runs, col):
        v = values(runs, g, col)
        m = statistics.mean(v)
        if g != "FrameTotal" and m < minimum:
            continue
        share = f"{100 * m / total:.1f}%" if col == "AllAvg" else ""
        rows.append((mark(g), f"{m:.3f}", f"{min(v):.3f}-{max(v):.3f}" if len(v) > 1 else "", share,
                     *(f"{statistics.mean(values(runs, g, c)):.3f}" for c in ("AllP50", "AllP95", "AllP99")),
                     f"{statistics.mean(values(runs, g, 'Max')):.1f}",
                     str(round(statistics.mean(values(runs, g, "NumSamples"))))))
    table(rows)


def verdict(a, b, lower_better=True):
    lo_a, hi_a, lo_b, hi_b = min(a), max(a), min(b), max(b)
    spread = max(hi_a - lo_a, hi_b - lo_b)
    if hi_b < lo_a:
        gap, word = lo_a - hi_b, "lower"
    elif lo_b > hi_a:
        gap, word = lo_b - hi_a, "higher"
    else:
        return "overlap"
    return word if gap > spread else "apart, gap within spread"


def diff(a, b, col, minimum):
    print(f"profile-summary: baseline (-a) {len(a)} run(s): " + ", ".join(r["name"] for r in a))
    print(f"                 variant  (-b) {len(b)} run(s): " + ", ".join(r["name"] for r in b))
    if len(a) < MIN_RUNS or len(b) < MIN_RUNS:
        print(f"SCREEN: fewer than {MIN_RUNS} runs a side; the verdicts below are not measurements by the method")
    for line in window_lines(a + b):
        print(line)
    print(f"statistic: {col} per frame in ms; delta = variant mean - baseline mean")
    rows = [("group", "base", "variant", "delta", "delta%", "base range", "variant range", "verdict")]
    for g in order(a, col) + [g for g in order(b, col) if all(g not in r["groups"] for r in a)]:
        va, vb = values(a, g, col), values(b, g, col)
        ma, mb = statistics.mean(va), statistics.mean(vb)
        if g != "FrameTotal" and max(ma, mb) < minimum:
            continue
        pct = f"{100 * (mb - ma) / ma:+.1f}%" if ma else ""
        rows.append((mark(g), f"{ma:.3f}", f"{mb:.3f}", f"{mb - ma:+.3f}", pct, f"{min(va):.3f}-{max(va):.3f}",
                     f"{min(vb):.3f}-{max(vb):.3f}", verdict(va, vb)))
    table(rows)


def table(rows):
    widths = [max(len(r[i]) for r in rows) for i in range(len(rows[0]))]
    for r in rows:
        print("  ".join(c.ljust(w) if i == 0 else c.rjust(w) for i, (c, w) in enumerate(zip(r, widths))).rstrip())


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("runs", nargs="*")
    p.add_argument("-a", nargs="+", default=[])
    p.add_argument("-b", nargs="+", default=[])
    p.add_argument("--stat", choices=sorted(STATS), default="avg")
    p.add_argument("--min", type=float, default=0.01)
    p.add_argument("--results", default=RESULTS)
    o = p.parse_args(argv)
    if bool(o.a) != bool(o.b) or (o.a and o.runs) or not (o.a or o.runs):
        p.error("give runs, or both -a and -b")
    warnings = []
    col = STATS[o.stat]
    if o.runs:
        single([load(f, warnings) for f in resolve(o.runs, o.results)], col, o.min)
    else:
        diff([load(f, warnings) for f in resolve(o.a, o.results)],
             [load(f, warnings) for f in resolve(o.b, o.results)], col, o.min)
    for w in warnings:
        print("warning: " + w)


if __name__ == "__main__":
    main(sys.argv[1:])

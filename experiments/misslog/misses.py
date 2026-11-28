#!/usr/bin/env python3
"""Name the pipelines MoltenVK still had to build in one misslog run (experiments only).

  experiments/misslog/misses.py <.local/results/bench-run> [--ms 2] [--after S] [--bindings bindings.tsv]

The run must have been made with INJECT=experiments/misslog/bin/libmisslog.dylib, so the run folder
holds misslog.tsv (one line per created pipeline: kind, Fossilize hash, call ms, epoch, thread, count)
and capture.foz. Prints the calls slower than --ms (default 2 ms) that started --after seconds after
launch (default: after the first 60 s, which are loading; 0 for all), with each pipeline's shader
modules and, with --bindings (the shader lister's bindings.tsv: file, static, dynamic, SPIR-V sha256),
the shader file and combo they came from.
Needs src/bin/fozmodules and experiments/bin/fozjoin (make; make experiments).
"""
import argparse
import collections
import csv
import json
import re
import subprocess
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--ms", type=float, default=2.0)
    ap.add_argument("--after", type=float, default=60.0)
    ap.add_argument("--bindings")
    a = ap.parse_args()
    launch = float(re.search(r"launch_epoch=([\d.]+)", open(a.run + "/run.txt").read()).group(1))
    rows = []
    for line in open(a.run + "/misslog.tsv"):
        f = line.rstrip("\n").split("\t")
        if len(f) < 6:
            continue
        rows.append(dict(kind=f[0], hash=f[1], ms=float(f[2]), t=float(f[3]) - launch, n=int(f[5])))
    late = [r for r in rows if r["t"] >= a.after]
    slow = [r for r in late if r["ms"] >= a.ms]
    print(f"pipelines created: {len(rows)}; after {a.after:.0f} s: {len(late)}; of those >= {a.ms} ms: {len(slow)}, "
          f"{sum(r['ms'] for r in slow):.0f} ms in all")
    if not slow:
        return
    foz = a.run + "/capture.foz"
    mods = {}
    for line in subprocess.run(["src/bin/fozmodules", foz], capture_output=True, text=True).stdout.splitlines():
        if line.startswith("#"):
            continue
        f = line.split("\t")
        if len(f) >= 3:
            mods[f[2]] = f[0]
    want = {r["hash"] for r in slow}
    stages = {}
    dump = subprocess.run(["experiments/bin/fozjoin", "dump", foz, "6"], capture_output=True, text=True).stdout
    for line in dump.splitlines():
        h, _, js = line.partition("\t")
        if h in want:
            p = json.loads(js)["graphicsPipelines"].get(h) or {}
            stages[h] = {s["stage"]: s["module"] for s in p.get("stages", [])}
    names = collections.defaultdict(list)
    if a.bindings:
        for r in csv.reader(open(a.bindings), delimiter="\t"):
            if len(r) > 3 and r[1].isdigit():
                names[r[3]].append(f"{r[0]}:{r[1]}:{r[2]}")
    for r in sorted(slow, key=lambda r: r["t"]):
        st = stages.get(r["hash"], {})
        desc = []
        for stage, label in ((1, "vs"), (16, "ps"), (32, "cs")):
            if stage in st:
                sha = mods.get(st[stage], "?")
                desc.append(f"{label}={','.join(names.get(sha, [])[:2]) or sha[:16]}")
        print(f"{r['t']:8.2f} s  {r['ms']:7.1f} ms  {r['kind']} {r['hash']}  {' '.join(desc)}")


if __name__ == "__main__":
    sys.exit(main())

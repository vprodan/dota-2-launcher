#!/usr/bin/env python3
"""Compare two variants (sets of bench.sh runs) metric by metric, and check the method first.

  experiments/ab-compare.py -a <run>... -b <run>... [--cache warm|cold] [--json FILE|-] [--force]

Each <run> is a run folder (a shell glob such as .local/results/bench-ab-control-* works), or a variant
name: the label without its trailing "-<n>" run number, looked up in --results (default: the
.local/results/ folder of this checkout). -a is the control, -b the variant under test.

Method checks (any ERROR stops the comparison unless --force; the report then says FORCED):
  - fewer than 3 runs on a side, a run without metrics, or a run with problems (exit code,
    video.txt reset by the game)
  - cache state: from run.txt cache_state= (bench.sh CACHE_STATE=cold|warm), else from the label
    (cold, firststart, first / warm), or from --cache / --cache-a / --cache-b; unknown or mixed is
    an ERROR, and so is --cache contradicting what a run records
  - workload (replay + fight window + camera hero), game build, or video settings (fingerprint
    of video.txt without the knobs listed in bench-json.py, plus fps_max) not the same on all runs
  - a recorded variable (each recorded environment variable, each extra game argument, inject,
    launcher, MoltenVK hash, installed pipeline cache, macOS, power mode, Steam, Game Mode,
    r_low_latency)
    that differs inside a side, or more than one that differs between the sides
WARNINGs: no recorded variable differs (the variable may be one the runs do not record: older runs
have no ROSETTA_*/OBJC_*/SDL_* or Game Mode; then only the labels tell the variants apart), runs
that record different sets of environment variables, the variable can change
what is drawn (check screenshots), average FPS near fps_max, power not on AC, thermal warnings.

Verdict per metric (higher is better for FPS, lower for frame times and hitch counts):
  better / worse              the two ranges (min-max over the runs) do not overlap AND the
                              gap between them is larger than the run-to-run spread (the wider
                              of the two ranges): with 3 runs a side, only a clear separation
                              counts
  no measurable difference    otherwise; "(separate ranges, gap within spread)" when the ranges
                              do not overlap but the difference is not larger than the spread
The overall line ranks 1% low, 0.1% low, worst frame, P99 and hitches above average FPS.

Output: a text table on stdout; --json FILE (or -) writes the same as JSON (schema "ab-compare/1":
{schema, forced, method: {ok, errors, warnings, differing_variables}, a: {name, runs, identity},
b: {...}, metrics: [{metric, better_when, a: {values, min, max, mean}, b: {...}, diff_mean,
diff_pct, spread, gap, verdict}], overall}). Exit status: 0 compared, 2 refused.
"""
import argparse
import glob
import importlib.util
import json
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location("bench_json", os.path.join(HERE, "bench-json.py"))
bench_json = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(bench_json)

# metric, higher is better, priority (ranked above avg FPS)
METRICS = [("low1_fps", True, True), ("low01_fps", True, True), ("max_ms", False, True),
           ("p99_ms", False, True), ("hitches", False, True), ("p95_ms", False, False),
           ("p50_ms", False, False), ("avg_fps", True, False), ("over_33ms", False, False),
           ("over_50ms", False, False), ("over_100ms", False, False)]
MIN_RUNS = 3


def resolve(items, results):
    folders = []
    for it in items:
        if os.path.isdir(it):
            folders.append(it)
            continue
        hits = sorted(glob.glob(it)) if any(c in it for c in "*?[") else []
        if not hits:  # a variant name
            for d in sorted(glob.glob(os.path.join(results, "bench-*"))):
                kv = bench_json.read_kv(os.path.join(d, "run.txt"))
                lab = kv.get("label", "")
                var = lab.rsplit("-", 1)[0] if lab.rsplit("-", 1)[-1].isdigit() else lab
                if var == it or lab == it:
                    hits.append(d)
        if not hits:
            sys.exit(f"ab-compare: nothing matches {it!r} (not a folder, glob or variant in {results})")
        folders.extend(h for h in hits if os.path.isdir(h))
    seen, out = set(), []
    for f in folders:
        k = os.path.realpath(f)
        if k not in seen:
            seen.add(k)
            out.append(f)
    return out


def variables(doc):
    """The recorded things one experiment might change, as {name: value}."""
    i = doc["identity"]
    v = {}
    env = i["environment"]["vars"] or {}
    for k, val in env.items():
        v[f"env {k}"] = val
    for o in i["extra_args"] or []:
        key = o.split(" ", 1)[0]
        v[f"arg {key}"] = o
    v["inject"] = i["inject"]
    v["launcher"] = i["launcher"]
    v["moltenvk_sha256"] = i["moltenvk_sha256"]
    v["pipeline cache (shadercache-before)"] = i["shader_cache_before"]["fingerprint"]
    v["macos"] = i["macos"]
    v["powermode"] = i["power"]["powermode"]
    v["steam"] = i["steam"]
    v["game_mode"] = i.get("game_mode")
    settings = i["video"]["settings"] or {}
    for k in sorted(bench_json.VIDEO_KNOBS):
        v[f"video {k}"] = settings.get(k)
    return v


def fixed(doc):
    """Things that must be identical on every run of both sides."""
    i = doc["identity"]
    w = i["workload"]
    return {
        "workload": (w["name"] or w["demo"], w["demo_sha256"], tuple(w["fight_window"] or ()), w["hero_index"]),
        "game build": i["game_build"],
        "video settings": (i["video"]["fingerprint"], i["video"]["fps_max"]),
    }


def side_summary(docs, name):
    first = docs[0]["identity"] if docs else {}
    return {"name": name, "runs": [d["folder"] for d in docs],
            "identity": {"workload": first.get("workload"), "game_build": first.get("game_build"),
                         "video_fingerprint": (first.get("video") or {}).get("fingerprint"),
                         "fps_max": (first.get("video") or {}).get("fps_max"),
                         "swapchain": (first.get("video") or {}).get("swapchain")}}


def own_setting(doc):
    """True when every video.txt setting the game changed during the run is one the run set itself on the
    command line (+r_low_latency 1 is stored as setting.r_low_latency)."""
    keys = doc["identity"]["video"].get("changed_keys")
    args = {o.split(" ", 1)[0].lstrip("+") for o in doc["identity"]["extra_args"] or []}
    return bool(keys) and all(k.startswith("setting.") and k[len("setting."):] in args for k in keys)


def check(a, b, cache_a, cache_b):
    errors, warnings = [], []
    for side, docs in (("A", a), ("B", b)):
        if len(docs) < MIN_RUNS:
            errors.append(f"{side}: {len(docs)} run(s); the method needs at least {MIN_RUNS}")
        for d in docs:
            q = d["quality"]
            if d["metrics"] is None:
                errors.append(f"{side}: {d['folder']} has no metrics: {'; '.join(q['problems'])}")
            elif q["exit_code"] != 0 or (d["identity"]["video"]["changed_during_run"] and not own_setting(d)):
                errors.append(f"{side}: {d['folder']}: {'; '.join(q['problems'])}")
            elif d["identity"]["video"]["changed_during_run"]:
                warnings.append(f"{side}: {d['folder']}: the game stored the run's own setting in video.txt "
                                f"({', '.join(d['identity']['video']['changed_keys'])}); not a reset")
            elif q["problems"]:
                warnings.append(f"{side}: {d['folder']}: {'; '.join(q['problems'])}")

    # machine state: the same window and variant should give about the same median frame; a side whose
    # medians differ by more than 10% ran in different machine states (FINDINGS 2026-11-25: a ~20% faster
    # stretch for both variants), so its runs should be interleaved with the other side's
    for side, docs in (("A", a), ("B", b)):
        p50 = [d["metrics"]["p50_ms"] for d in docs if d["metrics"]]
        if len(p50) > 1 and max(p50) > 1.10 * min(p50):
            warnings.append(f"{side}: median frame differs {min(p50):.2f}-{max(p50):.2f} ms between its own runs "
                            f"(>10%): the machine state changed during the series; interleave the variants")

    # cache state
    states = {}
    for side, docs, given in (("A", a, cache_a), ("B", b, cache_b)):
        from_labels = {d["identity"]["cache_state"]["value"] for d in docs}
        if given and from_labels - {None, given}:
            errors.append(f"{side}: --cache {given} given, but some runs (run.txt or label) say {', '.join(sorted(from_labels - {None, given}))}")
        vals = {given} if given else from_labels
        states[side] = vals
        if None in vals:
            errors.append(f"{side}: cache state (cold/warm) not recorded for some runs and not given; "
                          f"check how the runs were made and pass --cache or --cache-{side.lower()}")
        elif len(vals) > 1:
            errors.append(f"{side}: cold and warm runs mixed ({', '.join(sorted(vals))}); compare them separately")
    if None not in states["A"] | states["B"] and len(states["A"] | states["B"]) > 1:
        errors.append(f"cache state differs between the sides (A {'/'.join(sorted(states['A']))}, "
                      f"B {'/'.join(sorted(states['B']))})")

    docs = a + b
    for key in ("workload", "game build", "video settings"):
        vals = {}
        for d in docs:
            vals.setdefault(repr(fixed(d)[key]), []).append(d["folder"])
        if len(vals) > 1:
            detail = "; ".join(f"{len(v)} run(s) with {k}" for k, v in vals.items())
            errors.append(f"{key} not the same on all runs: {detail}")

    # variables: consistent inside each side, at most one differing between sides
    va, vb = [variables(d) for d in a], [variables(d) for d in b]
    keys = sorted(set().union(*va, *vb)) if va or vb else []
    differing = []
    for k in keys:
        sa = {x.get(k) for x in va}
        sb = {x.get(k) for x in vb}
        for side, s in (("A", sa), ("B", sb)):
            if len(s) > 1:
                errors.append(f"{side}: '{k}' differs between its own runs ({', '.join(map(str, sorted(s, key=str)))})")
        if len(sa) == 1 and len(sb) == 1 and sa != sb:
            differing.append({"variable": k, "a": next(iter(sa)), "b": next(iter(sb))})
    if len(differing) > 1:
        errors.append("more than one recorded variable differs between A and B: "
                      + "; ".join(f"{x['variable']} ({x['a']} -> {x['b']})" for x in differing))
    if not differing:
        warnings.append("no recorded variable differs between A and B; if the change is one these runs "
                        "do not record (ROSETTA_* or Game Mode in runs older than other_env=/game_mode=, "
                        "a file swapped by hand), only the labels tell the variants apart: say what "
                        "changed in FINDINGS")
    prefixes = {tuple(d["identity"]["environment"]["recorded_prefixes"]) for d in docs}
    if len(prefixes) > 1:
        warnings.append("the runs record different sets of environment variables (some predate other_env=); "
                        "a ROSETTA_*/OBJC_*/SDL_* variable may differ without being seen")
    if any(x["variable"].startswith(("env MVK_", "env MTL_", "arg ", "video ")) or x["variable"] in
           ("moltenvk_sha256", "inject", "launcher", "pipeline cache (shadercache-before)") for x in differing):
        warnings.append("the variable can change what is drawn: check a screenshot of the fight window for "
                        "both variants before trusting the numbers (prefill measured +9 FPS on a black screen)")
    for d in docs:
        m, cap = d["metrics"], d["identity"]["video"]["fps_max"]
        if m and cap and m["avg_fps"] >= 0.97 * cap:
            warnings.append(f"{d['folder']}: average FPS {m['avg_fps']} is at the fps_max cap ({cap})")
    return errors, warnings, differing


def stats(vals):
    return {"values": vals, "min": min(vals), "max": max(vals),
            "mean": round(statistics.fmean(vals), 3)}


def compare(a, b):
    rows = []
    for name, higher, prio in METRICS:
        va = [d["metrics"][name] for d in a if d["metrics"]]
        vb = [d["metrics"][name] for d in b if d["metrics"]]
        if not va or not vb:
            continue
        sa, sb = stats(va), stats(vb)
        diff = sb["mean"] - sa["mean"]
        spread = max(sa["max"] - sa["min"], sb["max"] - sb["min"])
        gap = max(sb["min"] - sa["max"], sa["min"] - sb["max"])  # > 0: the ranges do not overlap
        separate = gap > 0
        if separate and gap > spread:
            verdict = "better" if (diff > 0) == higher else "worse"
        elif separate:
            verdict = "no measurable difference (separate ranges, gap within spread)"
        else:
            verdict = "no measurable difference"
        rows.append({"metric": name, "better_when": "higher" if higher else "lower", "priority": prio,
                     "a": sa, "b": sb, "diff_mean": round(diff, 3),
                     "diff_pct": round(100 * diff / sa["mean"], 1) if sa["mean"] else None,
                     "spread": round(spread, 3), "gap": round(gap, 3), "verdict": verdict})
    prio = [r for r in rows if r["priority"]]
    better = [r["metric"] for r in prio if r["verdict"] == "better"]
    worse = [r["metric"] for r in prio if r["verdict"] == "worse"]
    avg = next((r["verdict"] for r in rows if r["metric"] == "avg_fps"), None)
    if better and worse:
        overall = f"mixed: better {', '.join(better)}; worse {', '.join(worse)}"
    elif better:
        overall = f"better ({', '.join(better)})"
    elif worse:
        overall = f"worse ({', '.join(worse)})"
    else:
        overall = "no measurable difference in lows, worst frame, P99 or hitches"
    if avg in ("better", "worse"):
        overall += f"; average FPS {avg}"
    return rows, overall


def fmt(x):
    return f"{x:g}" if isinstance(x, (int, float)) else str(x)


def text_report(res):
    out = []
    a, b = res["a"], res["b"]
    out.append(f"A = {a['name']}: {len(a['runs'])} run(s)   B = {b['name']}: {len(b['runs'])} run(s)")
    w = a["identity"]["workload"] or {}
    out.append(f"workload {w.get('name') or w.get('demo')} window {w.get('fight_window')}  build "
               f"{a['identity']['game_build']}  video {a['identity']['video_fingerprint']} "
               f"fps_max {a['identity']['fps_max']}  cache {res['cache_state']}")
    m = res["method"]
    for v in m["differing_variables"]:
        out.append(f"variable: {v['variable']}: {v['a']} -> {v['b']}")
    for e in m["errors"]:
        out.append(f"ERROR: {e}")
    for wtext in m["warnings"]:
        out.append(f"WARNING: {wtext}")
    if not m["ok"] and not res["forced"]:
        out.append("REFUSED: the method is broken (errors above); fix the runs or pass --force to see numbers anyway")
        return "\n".join(out)
    if res["forced"] and not m["ok"]:
        out.append("FORCED: the comparison below breaks the method; do not log it as a result")
    out.append("")
    hdr = ["metric", "A runs", "A range", "B runs", "B range", "B-A (mean)", "verdict"]
    table = [hdr]
    for r in res["metrics"]:
        pct = f" ({r['diff_pct']:+.1f}%)" if r["diff_pct"] is not None else ""
        table.append([r["metric"] + ("" if r["priority"] else " *"),
                      " ".join(fmt(v) for v in r["a"]["values"]), f"{fmt(r['a']['min'])}-{fmt(r['a']['max'])}",
                      " ".join(fmt(v) for v in r["b"]["values"]), f"{fmt(r['b']['min'])}-{fmt(r['b']['max'])}",
                      f"{r['diff_mean']:+g}{pct}", r["verdict"]])
    widths = [max(len(row[i]) for row in table) for i in range(len(hdr))]
    for row in table:
        out.append("  ".join(c.ljust(widths[i]) for i, c in enumerate(row)).rstrip())
    out.append("(* ranked below the lows, worst frame, P99 and hitches)")
    out.append(f"overall: {res['overall']}")
    return "\n".join(out)


def main(argv):
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("-a", nargs="+", required=True, metavar="RUN", help="control: run folders, globs or a variant name")
    p.add_argument("-b", nargs="+", required=True, metavar="RUN", help="variant: run folders, globs or a variant name")
    p.add_argument("--name-a"), p.add_argument("--name-b")
    p.add_argument("--cache", choices=["cold", "warm"], help="cache state of all runs (checked against what bench.sh recorded as cache_state=, when it did)")
    p.add_argument("--cache-a", choices=["cold", "warm"]), p.add_argument("--cache-b", choices=["cold", "warm"])
    p.add_argument("--results", default=os.path.join(os.path.dirname(HERE), ".local", "results"),
                   help="where variant names are looked up (default: <repo>/.local/results)")
    p.add_argument("--json", metavar="FILE", help="also write the result as JSON (- for stdout, then no text)")
    p.add_argument("--force", action="store_true", help="show numbers even when the method checks fail")
    o = p.parse_args(argv)

    fa, fb = resolve(o.a, o.results), resolve(o.b, o.results)
    overlap = {os.path.realpath(x) for x in fa} & {os.path.realpath(x) for x in fb}
    if overlap:
        sys.exit(f"ab-compare: the same run is in A and B: {', '.join(sorted(overlap))}")
    a = [bench_json.run_document(f) for f in fa]
    b = [bench_json.run_document(f) for f in fb]
    ca, cb = o.cache_a or o.cache, o.cache_b or o.cache
    errors, warnings, differing = check(a, b, ca, cb)
    ok = not errors
    name_a = o.name_a or "/".join(dict.fromkeys(d["identity"]["variant"] for d in a)) or "A"
    name_b = o.name_b or "/".join(dict.fromkeys(d["identity"]["variant"] for d in b)) or "B"
    res = {"schema": "ab-compare/1", "forced": bool(o.force and not ok),
           "method": {"ok": ok, "errors": errors, "warnings": warnings, "differing_variables": differing},
           "cache_state": f"A {ca or 'as recorded'}, B {cb or 'as recorded'}",
           "a": side_summary(a, name_a), "b": side_summary(b, name_b), "metrics": [], "overall": None}
    if ok or o.force:
        res["metrics"], res["overall"] = compare(a, b)
    if o.json:
        text = json.dumps(res, indent=2, default=str)
        if o.json == "-":
            print(text)
        else:
            with open(o.json, "w") as f:
                f.write(text + "\n")
    if o.json != "-":
        print(text_report(res))
    return 0 if (ok or o.force) else 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

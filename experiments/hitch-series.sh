#!/bin/bash
# Attribute the worst frames left with the caches in place (FINDINGS 2026-11-27, "What still hitches"): one short
# in-game series. Needs Steam in Offline Mode, switched on by the person at the Mac (bench.sh checks it), and the
# installed caches as they are: nothing is rebuilt, removed or put back.
#
#   experiments/hitch-series.sh --i-am-offline [prefix]      (from the repo root; prefix default h27)
#
# Variants, interleaved run by run (the order alternates per cycle), 3 cycles, windows fresh (frame 68094, 45 ms in
# every run) and blast (97684 and the random 30-45 ms frames):
#   P  plain (timed)
#   D  MoltenVK's activity log, MVK_CONFIG_PERFORMANCE_TRACKING=1 MVK_CONFIG_ACTIVITY_PERFORMANCE_LOGGING_STYLE=1
#      (timed; the log did not move frames on 2026-11-21); per frame: pipeline compiles, conversions, drawable waits
# then M: the test-only miss logger (experiments/misslog; slows the game, so 1 run per window, not timed): names the
# pipelines created and the images made around each frame (misslog.tsv, imagelog.tsv).
# About 30 min (27 min on 2026-11-27): 2 warm-up runs, 12 timed runs, 2 M runs.
# Afterwards:
#   experiments/worst-frames.py .local/results/bench-<prefix>-P-* ; the same for -D-*
#   experiments/mvk-hitches.py <each D run>
#   experiments/misslog/misses.py <each M run> --after 0 --ms 1
#   (misses.py needs src/bin/fozmodules: make; imagelog.tsv has no times, one blit per frame gives the frame)
set -eu
[ "${1:-}" = "--i-am-offline" ] || { echo "usage: $0 --i-am-offline [prefix]  (Steam in Offline Mode first; docs/offline-testing.md)"; exit 2; }
P=${2:-h27}
cd "$(dirname "$0")/.."
[ -e experiments/misslog/bin/libmisslog.dylib ] || make -C experiments/misslog
. experiments/workloads.sh
mkdir -p .local/results
LOG=.local/results/$P-hitch-series.log
note() { echo "$(date +%H:%M:%S) $*" | tee -a "$LOG"; }
run() { # <label> [env...]: one bench run, a failed run is logged, not fatal
  local label=$1; shift
  env CACHE_STATE=warm "$@" experiments/bench.sh --i-am-offline "$label" || note "$label exit $?"
}
for w in fresh blast; do workload $w; note "warm-up $w"; run $P-warmup-$w; done
for c in 1 2 3; do
  for w in fresh blast; do
    workload $w
    if [ $((c % 2)) -eq 1 ]; then order="P D"; else order="D P"; fi
    for v in $order; do
      note "cycle $c $w $v"
      if [ $v = D ]; then run $P-D-$w-$c MVK_CONFIG_PERFORMANCE_TRACKING=1 MVK_CONFIG_ACTIVITY_PERFORMANCE_LOGGING_STYLE=1
      else run $P-P-$w-$c; fi
    done
  done
done
for w in fresh blast; do workload $w; note "miss logger $w"; run $P-M-$w INJECT=$PWD/experiments/misslog/bin/libmisslog.dylib; done
note "done"

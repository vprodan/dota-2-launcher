# Benchmark workloads (replays from .local/replays/ of this checkout): source this, then call `workload <name>` before experiments/bench.sh.
# Counters are timedemo frame counters, not replay ticks (about 2 ticks per counter after the
# seek). Fight positions come from the replays' public match metadata (death ticks); only "blast"
# was checked there by eye. Windows are 901 frames each.
WORKLOADS_REPLAYS=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)/.local/replays
workload() {
    unset HERO_INDEX
    local r=$WORKLOADS_REPLAYS # the replays of the checkout this file is in, wherever it is sourced from
    case $1 in
    blast)     export DEMO=$r/9036234584.dem PLAY_FIRST=97000 PLAY_LAST=98200 FIGHT_FIRST=97250 FIGHT_LAST=98150 ;;
    wallachia) export DEMO=$r/8783006717.dem PLAY_FIRST=89500 PLAY_LAST=90650 FIGHT_FIRST=89700 FIGHT_LAST=90600 ;;
    timid)     export DEMO=$r/8960991322.dem PLAY_FIRST=55100 PLAY_LAST=56200 FIGHT_FIRST=55250 FIGHT_LAST=56150 ;;
    # a second window of the never-captured timid replay, not looked at by any fix (added 2026-11-22;
    # not checked to be a fight)
    timid2)    export DEMO=$r/8960991322.dem PLAY_FIRST=40100 PLAY_LAST=41200 FIGHT_FIRST=40250 FIGHT_LAST=41150 ;;
    # held out (added 2026-11-24): a long stretch of the timid replay that no capture, answer key or rule
    # has seen, with the camera on hero 5 (the other team) instead of hero 0; not checked to hold a fight.
    # 11,700 measured frames instead of 901: first sight of whatever the stretch draws.
    fresh)     export DEMO=$r/8960991322.dem PLAY_FIRST=60000 PLAY_LAST=72000 FIGHT_FIRST=60150 FIGHT_LAST=71850 HERO_INDEX=5 ;;
    *) echo "unknown workload: $1" >&2; return 1 ;;
    esac
}

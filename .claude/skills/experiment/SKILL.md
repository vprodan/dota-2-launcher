---
name: experiment
description: Plan, run and log one experiment the way .claude/CLAUDE.md requires (prior-entry check, one variable, offline runs, 3+ runs per variant, cold and warm apart, FINDINGS entry with revert). Use when the user starts an experiment or benchmark with /experiment <hypothesis>.
disable-model-invocation: true
argument-hint: <hypothesis>
---

# /experiment

Hypothesis from the user: $ARGUMENTS

Work through the steps in order. Chain the offline steps
without asking for a go-ahead between them. Stop only at the points marked **stop**.

## 1. Was it tried already?

Pick 2-4 search terms from the hypothesis (setting names, env vars, cvars, tool names) and run:

    .claude/skills/experiment/prior.sh <term> [term...]

Read every matching entry in `docs/FINDINGS.md`. If one already tested the same change, **stop**:
tell the user what it found and what new hypothesis would justify a retest. Do not rerun it
without one (CLAUDE.md, "Never retest something listed there without a new hypothesis").
Also check the "Known results" in `.claude/CLAUDE.md` (MoltenVK swaps and
`MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS=1` are settled) and `docs/MAINTAINING.md`, "Settled, parked
and rejected" (`grep -n -i <term> docs/MAINTAINING.md`).

## 2. The plan (write it down before any run)

- **One variable.** Name the single thing that differs between control and variant. If the
  hypothesis needs two changes, split it into two experiments.
- **How to apply and how to revert**, both as exact commands. A change inside the Dota install
  needs a backup of the original first.
- **Scenario**: the replay window or demo from `experiments/workloads.sh`, the video settings,
  the build (`dota_build` and MoltenVK hash are recorded by `bench.sh` in `run.txt`).
- **Runs**: at least 3 per variant. Cold-cache and warm-cache runs are separate groups; say how
  the cold state is made (which caches are cleared) and how warm is reached. Alternate control and
  variant (ABAB...) rather than running all of one first.
- **Does it change rendering?** If yes, plan a screenshot of the fight window for each variant
  (the prefill lesson: a black screen gave the best FPS). Screenshots need Screen Recording
  permission and must not be taken during a measured run.

## 3. Offline check (**stop** here once per session)

Game runs need Steam in Offline Mode, which only the person at the Mac can switch on
(`docs/offline-testing.md`). Ask once: "Is Steam in Offline Mode?" Never work around it.

## 4. Runs

Use `CACHE_STATE=<cold|warm> experiments/bench.sh --i-am-offline <label>` (add `GAME_MODE=on|off`
when it matters) with labels of the form `<short-name>-<control|variant>-<cold|warm>-<n>`, so the
results group cleanly and `experiments/ab-compare.py` can check them. Do not touch the
Mac during a run. After the last run, revert the change and confirm the revert (stock files, no
experimental env vars).

## 5. Analysis

Hand the run folders to the `bench-analyst` agent (labels or a glob of `.local/results/bench-*`). Take
its numbers and verdict suggestion; check anything it flags.

## 6. Log it

Add the entry at the top of `docs/FINDINGS.md` (below the template), negative or inconclusive
results included:

    ## YYYY-MM-DD - <short name> (<N> game runs) - <VERDICT>
    Hypothesis:
    Change (and how to revert):
    Scenario / settings / build:
    Result (avg, 1% low, 0.1% low, hitch count; N runs; cold vs warm):
    Verdict: keep / reject / inconclusive

Report cold and warm separately, with the spread across runs, not only the mean. If the verdict
changes a number the README quotes, run the `findings-auditor` agent afterwards. Do not commit
unless the user asks.

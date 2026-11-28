---
name: pre-publish
description: Checklist before publishing the repository or tagging a release (v*): privacy scan of every tracked file, README and docs numbers against the findings log, a clean build of the release zip, version and changelog. Use with /pre-publish [version].
disable-model-invocation: true
argument-hint: "[version, e.g. 0.3.0]"
---

# /pre-publish

Target version (optional): $ARGUMENTS

Read-only except for the build output in `dist/`. Fix nothing on your own: collect the findings,
then ask the user which to fix. Never tag, push or commit as part of this skill.

Run steps 1, 2 and 3 in parallel (the auditor in the background), then 4 and 5.

## 1. Privacy scan

    .claude/hooks/publish-scan.sh --all

It checks every file that is or would be tracked for personal paths, Steam ids, machine
identifiers, private e-mail addresses and data files (captures, caches, extracted shaders,
replays, `.local/results/`). Any finding blocks publishing. Also look for anything the pattern list
cannot know: names of people, the user's account names, screenshots other than
`docs/images/`.

## 2. Numbers against the log

Launch the `findings-auditor` agent on `README.md` (and on `CHANGELOG.md` if it quotes numbers).

## 3. Release build

    make dist

It must finish without errors; a fallback to the flat icon is acceptable but worth reporting.
Check the zip: `unzip -l dist/Dota2Launcher-*.zip` lists the app and
`Contents/Resources/licenses/`. Then unzip the release zip into a scratch folder; `codesign -dv` on
the unzipped app shows an ad hoc signature, `codesign --verify --deep --strict` on it must pass (`make dist`
removes its own staged copy, `dist/stage`), and `"<scratch>/Dota 2 Launcher.app/Contents/MacOS/Dota2Launcher" --info`
runs (no window).

## 4. Version and changelog

- `appVersion` in `src/launcher/Core.swift` matches the target version (if one was given).
- `CHANGELOG.md` has an entry for it, and the entry matches what changed since the last tag
  (`git log <last tag>..HEAD --oneline`; with no tag yet, the whole history).
- `README.md` "Install" still matches how the app is installed and opened.

## 5. Repository state

- `git status`: nothing unexpected staged; `.claude/settings.local.json`, `.local/`
  (results, replays, research notes, retired tools, unsafe ideas) and `vendor/vrf/` stay untracked.
- The `vendor/Fossilize` submodule points at the pinned commit, and `patches/` still applies
  (`make` does this check).
- `.github/workflows/build.yml` has never run: say so if this is the first release.

## Report

A short table: check, result (pass / fail / note), and what to fix. End with one question: which
findings to fix first.

#!/bin/bash
# Publishing rules from .claude/CLAUDE.md: tracked files are public, so they must not contain
# personal paths, Steam account ids, machine identifiers, or files derived from Valve's shaders
# (captures, caches, extracted shaders), replays or experiment output.
#
#   publish-scan.sh --staged   what `git commit` would add (default; -a also scans unstaged changes)
#   publish-scan.sh --all      every file that is or would be tracked (before publishing)
#   As a Claude Code PreToolUse hook (no arguments, JSON on stdin): runs --staged for commands
#   that contain `git commit` and blocks the commit if anything is found. The hook runs before the
#   command, so when the command also stages (`git add`, `commit -a`), changed and new files are
#   scanned as well (every changed and new file that is not ignored, not only the ones the command adds).
#   Without jq the deny goes to stderr with exit 2, which also blocks the call.
#   As a git hook: ln -s ../../.claude/hooks/publish-scan.sh .git/hooks/pre-commit
#
# A line that must stay as it is can carry the marker "publish-scan: ok".
# Revert: remove the "publish-scan.sh" entry from .claude/settings.json (and the git hook link).
cd "$(git rev-parse --show-toplevel)" || exit 0

mode=${1:-}
also_unstaged=0
if [ -z "$mode" ] && [ ! -t 0 ]; then
    IFS= read -r -d '' -t 5 input || true # the hook's JSON arrives at once; an idle pipe must not hang a script
    if [ -n "$input" ]; then
        hook=1
        # without jq the raw JSON is searched: a commit is still found, at worst one more is scanned
        if command -v jq >/dev/null && jq -e . >/dev/null 2>&1 <<<"$input"; then
            cmd=$(jq -r '.tool_input.command // ""' <<<"$input")
        else
            cmd=$input
        fi
        # git (after a separator, a bracket or the quote of the raw JSON), its global options (-C <dir>, -c <k=v>,
        # --no-pager, ...), then the subcommand
        git_re='(^|[;&|[:space:](\"])git(([[:space:]]+-[Cc][[:space:]]+[^[:space:]]+)|([[:space:]]+--[a-z-]+(=[^[:space:]]+)?))*[[:space:]]+'
        grep -qE "${git_re}commit([[:space:]]|\"|$)" <<<"$cmd" || exit 0
        grep -qE 'commit[^;&|]*[[:space:]](-a|--all|-[a-zA-Z]*a[a-zA-Z]*)([[:space:]]|\"|$)' <<<"$cmd" && also_unstaged=1
        grep -qE "${git_re}add([[:space:]]|$)" <<<"$cmd" && also_unstaged=1
    fi
fi
mode=${mode:---staged}

# Content patterns (extended regex). The CLAUDE.md placeholders "/Users/..." and "<account id>"
# do not match.
PATTERNS=(
    '/Users/[A-Za-z0-9_][A-Za-z0-9._-]*'          # personal home paths
    '/home/[a-z_][a-z0-9_-]*/'
    '7656119[0-9]{10}'                            # SteamID64
    '\[U:1:[0-9]+\]'                              # SteamID3
    'IOPlatformUUID|IOPlatformSerialNumber|Hardware UUID|Provisioning UDID|Serial Number \(system\)'  # publish-scan: ok
    '[A-Za-z0-9._%+-]+@(icloud|me|mac|gmail|googlemail|outlook|hotmail|yahoo|proton|protonmail)\.(com|me)'
    'userdata/[0-9]{3,}'                          # a Steam account id in a userdata path
    '[Mm]anifest[^0-9]{0,40}[0-9]{15,20}'         # a depot manifest id (write <manifest id>)
)
# File patterns: shader captures and caches, extracted shaders, replays, data folders
FILES_RE='\.(foz|blob|vcs|vcs_c|metallib|spv|msl|dem|bin|vpk)$|(^|/)shaders\.cache$|(^|/)(shadercache|results|replays|\.?local|vendor/vrf)/|^\.claude/settings\.local\.json$|(^|/)\.env$'

found=$(mktemp); trap 'rm -f "$found"' EXIT

if [ "$mode" = --all ]; then
    files=$(git ls-files --cached --others --exclude-standard | grep -v '^vendor/Fossilize$')
    grep -E "$FILES_RE" <<<"$files" | sed 's/^/file not allowed in the repo: /' >>"$found"
    while IFS= read -r f; do
        [ -f "$f" ] || continue
        grep -Iq . "$f" 2>/dev/null || continue   # skip binary files (the README images)
        for p in "${PATTERNS[@]}"; do
            grep -nE "$p" "$f" | grep -v 'publish-scan: ok' | sed "s|^|$f:|" >>"$found"
        done
    done <<<"$files"
else
    files=$(git diff --cached --name-only --diff-filter=ACMR)
    new=""
    if [ $also_unstaged = 1 ]; then
        new=$(git ls-files --others --exclude-standard)
        files=$(printf '%s\n%s\n%s\n' "$files" "$(git diff --name-only --diff-filter=ACMR)" "$new" | sed '/^$/d' | sort -u)
    fi
    grep -E "$FILES_RE" <<<"$files" | sed 's/^/file not allowed in the repo: /' >>"$found"
    added=$( { { git diff --cached -U0 --no-color --no-ext-diff
                 [ $also_unstaged = 1 ] && git diff -U0 --no-color --no-ext-diff; } |
               awk '/^\+\+\+ /{f=substr($0,7); next} /^\+/{print f": "substr($0,2)}'
               # new files the command may add: every line counts as added
               while IFS= read -r f; do
                   [ -n "$f" ] && [ -f "$f" ] && grep -Iq . "$f" 2>/dev/null && sed "s|^|$f: |" "$f"
               done <<<"$new"; } |
             grep -v 'publish-scan: ok')
    for p in "${PATTERNS[@]}"; do
        grep -E "$p" <<<"$added" >>"$found"
    done
fi

[ -s "$found" ] || exit 0
report=$(sort -u "$found" | head -40)
n=$(sort -u "$found" | wc -l | tr -d ' ')
msg="publish-scan: $n finding(s) that break the publishing rules (.claude/CLAUDE.md, \"Publishing rules\"):
$report
Replace personal paths with <repo> or ~, Steam ids with <account id>, and unstage data files.
Mark a line that must stay with \"publish-scan: ok\"."
if [ "${hook:-0}" = 1 ] && ! command -v jq >/dev/null; then
    echo "$msg" >&2
    exit 2
fi
if [ "${hook:-0}" = 1 ]; then
    jq -n --arg r "$msg" '{hookSpecificOutput: {hookEventName: "PreToolUse",
        permissionDecision: "deny", permissionDecisionReason: $r}}'
    exit 0
fi
echo "$msg" >&2
exit 1

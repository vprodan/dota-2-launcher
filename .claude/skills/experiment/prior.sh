#!/bin/bash
# Lists earlier docs/FINDINGS.md entries that mention any of the given terms, with their verdict,
# so an experiment is not repeated without a new hypothesis.
#   prior.sh <term> [term...]     (case-insensitive; terms are extended regexes)
cd "$(git rev-parse --show-toplevel)" || exit 1
[ $# -gt 0 ] || { echo "usage: prior.sh <term> [term...]" >&2; exit 2; }
re=$(IFS='|'; echo "$*")
awk -v re="$re" '
    function flush() { if (head != "" && hits > 0) { print head; print "  matches: " hits; if (verdict != "") print "  " verdict; print "" } }
    /^## 20/ { flush(); head = $0; hits = 0; verdict = ""; next }
    head == "" { next }
    /^Verdict:/ { verdict = substr($0, 1, 200) }
    tolower($0) ~ tolower(re) { hits++ }
    END { flush() }
' docs/FINDINGS.md

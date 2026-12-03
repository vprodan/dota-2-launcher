#!/bin/bash
# gate.sh <game folder> <libraries folder> <programs folder> <work folder> <library file names...>: the behaviour checks
# of the text libraries' identity gate (checks 2 to 5 of src/textlibs/verify.sh, which says what each one compares).
# <game folder> is the install's game/ (bin/osx64, core/, dota/); <libraries folder> holds the rebuilt libraries named;
# <programs folder> the test programs src/textlibs/gate-build.sh builds. Each program runs with the game's libraries and
# again with the rebuilt ones first in DYLD_LIBRARY_PATH; every output must be identical. Read-only on the install: the
# programs read its libraries and fonts; their output, Fontconfig's throw-away HOME and the fonts-seen files go into
# <work folder>, which must exist. Never starts the game. Exit 0: every check passed, and <work folder>/summary.txt has
# the counts (key=value lines); 1: a check failed (the last line on stderr says which); 2: wrong arguments.
# Used by verify.sh (the maintainer's gate) and, bundled as Contents/Resources/textlibs/gate.sh with the programs, by
# the app's own check after a Dota update changed one of the game's text libraries (TextLibs.swift). Only the system's
# tools (bash 3.2, awk, grep, cmp, diff, comm, sort, find): it runs on Macs without Xcode.
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
fail() { echo "textlibs gate: FAILED: $*" >&2; exit 1; }
[ $# -ge 5 ] || { echo "usage: gate.sh <game folder> <libraries folder> <programs folder> <work folder> <library file names...>" >&2; exit 2; }
GAME="$(cd "$1" && pwd -P)" || exit 2
OUT_P="$(cd "$2" && pwd -P)" || exit 2
P="$(cd "$3" && pwd -P)" || exit 2
W="$(cd "$4" && pwd -P)" || exit 2
shift 4
OURS="$*"
OSX="$GAME/bin/osx64"
[ -d "$OSX" ] || fail "no bin/osx64 in $GAME"
for t in textbench ftglyphs pangocases prewarmguard; do [ -x "$P/$t" ] || fail "no test program $P/$t"; done
for f in $OURS; do [ -f "$OUT_P/$f" ] || fail "no $OUT_P/$f"; done
has() { case " $OURS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
FONTDIR="$GAME/dota/panorama/fonts"
FCPATH="$GAME/core/panorama/fonts"
[ -f "$FCPATH/fonts.conf" ] || fail "the install has no core/panorama/fonts/fonts.conf"
rm -f "$W/summary.txt"
mkdir -p "$W/home"
# run <name> <DYLD_LIBRARY_PATH> <program> <args...>: a clean environment, Fontconfig on the game's rules
run() {
    local name=$1 dlp=$2; shift 2
    (cd "$W/home" && env -i PATH=/usr/bin:/bin HOME="$W/home" TMPDIR="$W/home" DYLD_LIBRARY_PATH="$dlp" \
        FONTCONFIG_PATH="$FCPATH" "$@" > "$W/$name.txt" 2> "$W/$name.err") \
        || { tail -5 "$W/$name.err" >&2; fail "$name exited with an error"; }
}
# where <output> <symbol> <folder>: the image that provided <symbol> lies in <folder>
where() {
    local p; p=$(awk -v s="$2" '$1 == "lib" && $2 == s {sub(/^lib [^ ]+ /, ""); print}' "$1")
    [ -n "$p" ] || fail "$(basename "$1") does not say where $2 came from"
    [ "$(cd "$(dirname "$p")" && pwd -P)" = "$3" ] || fail "$(basename "$1"): $2 came from $p, not from $3"
}

echo "=== textlibs gate: Pango pairs (textbench)"
EXTRA="$GAME/core/tools/fonts"
[ -d "$EXTRA" ] || fail "the install has no core/tools/fonts"
# the pre-warm's file of each program (check 5); the game's libraries must ignore it
PREWARM=0; has libpangoft2-1.0.dylib && PREWARM=1
run textbench-game "$OSX" "$P/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-game.pgm" "$EXTRA"
[ ! -e "$W/seen-textbench.txt" ] || fail "the game's libraries wrote a fonts-seen file"
rm -rf "$W/home"; mkdir -p "$W/home"
run textbench-ours "$OUT_P:$OSX" "$P/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-ours.pgm" "$EXTRA"
# seen_check <file> <program>: the cold run learned fonts into the file
seen_check() {
    [ -s "$1" ] && head -3 "$1" | grep -qx 'fonts-seen 1' && grep -q '^e	' "$1" || fail "$2 with the rebuilt libraries learned no fonts into $(basename "$1")"
}
# prewarm_check <file> <program>: the pre-warmed run loaded every entry of the file
prewarm_check() {
    local line; line=$(grep '^prewarm	' "$1" || true)
    [ -n "$line" ] || fail "$2: the pre-warmed run did not pre-warm (no prewarm line in $(basename "$1"))"
    echo "$line" | tr '\t' '\n' | awk -F= -v p="$2" '$1 == "entries" {e = $2} $1 == "of" {o = $2} $1 == "complete" {c = $2}
        END {if (e == 0 || e != o || c != 1) {print "textlibs gate: FAILED: " p ": pre-warmed " e + 0 " of " o + 0 " entries (complete " c + 0 ")" > "/dev/stderr"; exit 1}}' \
        || exit 1
}
if [ $PREWARM = 1 ]; then
    seen_check "$W/seen-textbench.txt" textbench
    rm -rf "$W/home"; mkdir -p "$W/home"
    run textbench-prewarm "$OUT_P:$OSX" "$P/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-prewarm.pgm" "$EXTRA"
    prewarm_check "$W/seen-textbench.txt" textbench
fi
for s in hb_buffer_create FcInit FT_Init_FreeType pango_layout_new pango_ft2_font_map_new g_free g_object_unref; do
    where "$W/textbench-game.txt" $s "$OSX"
done
# the image each library's symbol must come from in the run with the rebuilt libraries
from() { case $1 in hb_*) l=libharfbuzz.dylib ;; Fc*) l=libfontconfig.dylib ;; FT_*) l=libfreetype.dylib ;;
    pango_ft2_*) l=libpangoft2-1.0.dylib ;; pango_*) l=libpango-1.0.dylib ;; g_object_*) l=libgobject-2.0.dylib ;;
    *) l=libglib-2.0.dylib ;; esac; if has $l; then echo "$OUT_P"; else echo "$OSX"; fi; }
for s in hb_buffer_create FcInit FT_Init_FreeType pango_layout_new pango_ft2_font_map_new g_free g_object_unref; do
    where "$W/textbench-ours.txt" $s "$(from $s)"
done
keep() { grep -E '^(pair|pairs|fonts_added|hook_calls|extra|app_fonts) ' "$1"; }
keep "$W/textbench-game.txt" > "$W/textbench-game.cmp"
keep "$W/textbench-ours.txt" > "$W/textbench-ours.cmp"
if [ $PREWARM = 1 ]; then
    for s in hb_buffer_create FcInit FT_Init_FreeType pango_layout_new pango_ft2_font_map_new g_free g_object_unref; do
        where "$W/textbench-prewarm.txt" $s "$(from $s)"
    done
    keep "$W/textbench-prewarm.txt" > "$W/textbench-prewarm.cmp"
    if ! cmp -s "$W/textbench-game.cmp" "$W/textbench-prewarm.cmp"; then
        diff "$W/textbench-game.cmp" "$W/textbench-prewarm.cmp" | head -20 >&2
        fail "the Pango pairs differ with the pre-warm"
    fi
    cmp -s "$W/textbench-game.pgm" "$W/textbench-prewarm.pgm" || fail "the rendered pages differ with the pre-warm"
    cmp -s "$W/textbench-game.err" "$W/textbench-prewarm.err" || { diff "$W/textbench-game.err" "$W/textbench-prewarm.err" | head -10 >&2; fail "Fontconfig's messages differ with the pre-warm"; }
fi
pairs=$(grep -c '^pair ' "$W/textbench-game.cmp" || true)
fonts=$(awk '$1 == "fonts_added" {print $2}' "$W/textbench-game.cmp")
hooks=$(awk '$1 == "hook_calls" {print $2}' "$W/textbench-game.cmp")
[ "$pairs" = 16 ] || fail "textbench laid out $pairs pairs, not 16"
[ "${fonts:-0}" -gt 0 ] && [ "${hooks:-0}" -gt 0 ] || fail "textbench added ${fonts:-no} fonts with ${hooks:-no} hook calls"
taken=$(grep -c '^extra file .* 1$' "$W/textbench-game.cmp" || true)
refused=$(grep -c '^extra file .* 0$' "$W/textbench-game.cmp" || true)
[ "$taken" -gt 0 ] && [ "$refused" -gt 0 ] \
    || fail "core/tools/fonts no longer has both fonts the <fontpattern> list names and fonts it does not ($taken taken, $refused refused): the filter is not tested"
if ! cmp -s "$W/textbench-game.cmp" "$W/textbench-ours.cmp"; then
    diff "$W/textbench-game.cmp" "$W/textbench-ours.cmp" | head -20 >&2
    fail "the Pango pairs differ"
fi
cmp -s "$W/textbench-game.pgm" "$W/textbench-ours.pgm" || fail "the rendered pages differ"
# Fontconfig's messages about the game's rules (it reports elements it does not know, for example)
cmp -s "$W/textbench-game.err" "$W/textbench-ours.err" || { diff "$W/textbench-game.err" "$W/textbench-ours.err" | head -10 >&2; fail "Fontconfig's messages differ"; }
echo "16 of 16 pairs identical (extents and bitmaps), page identical, $fonts fonts added, $hooks hook calls in both"
echo "font patterns: the same $taken of $((taken + refused)) core/tools/fonts files taken, $refused refused, in both"
echo "first use of the 16 fonts: game $(awk '$1 == "TOTAL" {print $3}' "$W/textbench-game.txt") ms, rebuilt $(awk '$1 == "TOTAL" {print $3}' "$W/textbench-ours.txt") ms (one run each, information only)"
if [ $PREWARM = 1 ]; then
    echo "pre-warm: the 16 pairs identical cold and pre-warmed; first use $(awk '$1 == "TOTAL" {print $3}' "$W/textbench-prewarm.txt") ms pre-warmed, the first pair's including the pre-warm ($(grep '^prewarm	' "$W/seen-textbench.txt" | tr '\t' ' ' | cut -d' ' -f2-5)) (information only)"
fi

echo "=== textlibs gate: Pango cases (pangocases)"
rm -rf "$W/home"; mkdir -p "$W/home"
run pangocases-game "$OSX" "$P/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-game.pgm"
[ ! -e "$W/seen-pangocases.txt" ] || fail "the game's libraries wrote a fonts-seen file"
rm -rf "$W/home"; mkdir -p "$W/home"
run pangocases-ours "$OUT_P:$OSX" "$P/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-ours.pgm"
PCRUNS="ours"
if [ $PREWARM = 1 ]; then
    seen_check "$W/seen-pangocases.txt" pangocases
    rm -rf "$W/home"; mkdir -p "$W/home"
    run pangocases-prewarm "$OUT_P:$OSX" "$P/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-prewarm.pgm"
    prewarm_check "$W/seen-pangocases.txt" pangocases
    PCRUNS="ours prewarm"
fi
for s in pango_layout_new pango_ft2_font_map_new hb_buffer_create FcInit FT_Init_FreeType g_free g_object_unref; do
    where "$W/pangocases-game.txt" $s "$OSX"
    for r in $PCRUNS; do where "$W/pangocases-$r.txt" $s "$(from $s)"; done
done
grep -v -E '^(lib|time) ' "$W/pangocases-game.txt" > "$W/pangocases-game.cmp"
for r in $PCRUNS; do grep -v -E '^(lib|time) ' "$W/pangocases-$r.txt" > "$W/pangocases-$r.cmp"; done
cases=$(awk '$1 == "cases" {print $2}' "$W/pangocases-game.cmp")
phooks=$(awk '$1 == "pango_hook_calls" {print $2}' "$W/pangocases-game.cmp")
missing_glyphs=$(awk '$1 == "case" {for (i = 1; i < NF; i++) if ($i == "unknown" && $(i + 1) > 0) n++} END {print n + 0}' "$W/pangocases-game.cmp")
[ "${cases:-0}" -ge 100 ] || fail "pangocases laid out ${cases:-no} cases"
[ "${phooks:-0}" -gt 0 ] || fail "PangoFT2's FT_New_Face hook was not called"
[ "$missing_glyphs" -gt 0 ] || fail "no case had glyphs the fonts lack: the missing-glyph path is not tested"
for r in $PCRUNS; do
    if ! cmp -s "$W/pangocases-game.cmp" "$W/pangocases-$r.cmp"; then
        diff "$W/pangocases-game.cmp" "$W/pangocases-$r.cmp" | head -20 >&2
        fail "$(diff "$W/pangocases-game.cmp" "$W/pangocases-$r.cmp" | grep -c '^<' || true) lines of the Pango cases differ ($r)"
    fi
    cmp -s "$W/pangocases-game.pgm" "$W/pangocases-$r.pgm" || fail "the pages of the Pango cases differ ($r)"
    cmp -s "$W/pangocases-game.err" "$W/pangocases-$r.err" || { diff "$W/pangocases-game.err" "$W/pangocases-$r.err" | head -10 >&2; fail "the Pango cases' messages differ ($r)"; }
done
echo "$cases of $cases Pango cases identical (lines, runs, glyphs, cursors, hit tests, bitmaps), page identical, $missing_glyphs with glyphs the fonts lack, $phooks PangoFT2 hook calls in both"
echo "Pango cases, first extents of all: game $(awk '$1 == "time" {print $3}' "$W/pangocases-game.txt") ms, rebuilt $(awk '$1 == "time" {print $3}' "$W/pangocases-ours.txt") ms; a warm layout $(awk '$1 == "time" {print $6}' "$W/pangocases-game.txt") / $(awk '$1 == "time" {print $6}' "$W/pangocases-ours.txt") ms (one run each, information only)"
if [ $PREWARM = 1 ]; then
    echo "pre-warm: the $cases Pango cases identical cold and pre-warmed (with the hook calls); first extents of all $(awk '$1 == "time" {print $3}' "$W/pangocases-prewarm.txt") ms pre-warmed, the pre-warm before the first case ($(grep '^prewarm	' "$W/seen-pangocases.txt" | tr '\t' ' ' | cut -d' ' -f2-5)) (information only)"
fi

if [ $PREWARM = 1 ]; then
    # derived entries (the app's "Prepare fonts", src/launcher/FontsDerive.swift): the learned file with every entry
    # marked "d" and one more derived entry no case asks for. The run pre-warms them (the derived ones with the
    # metrics as the game's text layer asks) and must equal the game's run; entries the cases asked for again are learned
    # afterwards (no "d"; a fontset only Pango's metrics made is not asked for again: Pango keeps the metrics), the extra
    # one keeps its "d".
    echo "=== textlibs gate: font pre-warm of derived entries (pangocases)"
    awk -F'\t' 'BEGIN {OFS = "\t"} {print} $1 == "e" {print "d"; if (!x) {x = $0}}
        END {split(x, f, "\t"); f[16] = 99999; s = f[1]; for (i = 2; i <= 19; i++) s = s "\t" f[i]; print s; print "c\t0\t20-7e"; print "d"}' \
        "$W/seen-pangocases.txt" | grep -v '^prewarm	' > "$W/seen-derived.txt"
    nd=$(grep -c '^d$' "$W/seen-derived.txt")
    rm -rf "$W/home"; mkdir -p "$W/home"
    run pangocases-derived "$OUT_P:$OSX" "$P/pangocases" -s "$W/seen-derived.txt" "$FONTDIR" "$W/pangocases-derived.pgm"
    prewarm_check "$W/seen-derived.txt" "pangocases (derived entries)"
    # every line but PangoFT2's hook count: the extra entry's fonts are opened although no case uses them
    grep -v -E '^(lib|time|pango_hook_calls) ' "$W/pangocases-derived.txt" > "$W/pangocases-derived.cmp"
    grep -v -E '^pango_hook_calls ' "$W/pangocases-game.cmp" > "$W/pangocases-game-nohook.cmp"
    dhooks=$(awk '$1 == "pango_hook_calls" {print $2}' "$W/pangocases-derived.txt")
    [ "${dhooks:-0}" -ge "${phooks:-1}" ] || fail "PangoFT2's hook was called ${dhooks:-no} times with derived entries, the game's run $phooks"
    if ! cmp -s "$W/pangocases-game-nohook.cmp" "$W/pangocases-derived.cmp"; then
        diff "$W/pangocases-game-nohook.cmp" "$W/pangocases-derived.cmp" | head -20 >&2
        fail "the Pango cases differ with derived entries pre-warmed"
    fi
    cmp -s "$W/pangocases-game.pgm" "$W/pangocases-derived.pgm" || fail "the pages of the Pango cases differ with derived entries pre-warmed"
    cmp -s "$W/pangocases-game.err" "$W/pangocases-derived.err" || fail "the Pango cases' messages differ with derived entries pre-warmed"
    left=$(grep -c '^d$' "$W/seen-derived.txt" || true)
    [ "$left" -ge 1 ] && [ "$left" -lt "$nd" ] && awk -F'\t' '$1 == "e" {s = $16} $1 == "d" {print s}' "$W/seen-derived.txt" | grep -qx 99999 \
        || fail "after the run $left of $nd entries are marked derived: none learned, or the one no case asked for not among them"
    echo "pre-warm of $nd derived entries: the $cases Pango cases identical with the game's, page and messages too; $((nd - left)) asked for again and learned, $left still derived with the extra one; PangoFT2's hook $dhooks calls ($phooks without the extra entry's fonts) ($(grep '^prewarm	' "$W/seen-derived.txt" | tr '\t' ' ' | cut -d' ' -f2-5))"

    echo "=== textlibs gate: font pre-warm rules (prewarmguard)"
    GD="$W/guard"; mkdir -p "$GD"
    # guard <run> <DYLD_LIBRARY_PATH> <mode> <fonts-seen file>; its layouts must equal the game's run of the mode
    guard() {
        rm -rf "$W/home"; mkdir -p "$W/home"
        run "guard-$1" "$2" "$P/prewarmguard" "$3" "$4" "$FONTDIR"
        grep -E '^(fonts_added|layout|done) ' "$W/guard-$1.txt" > "$W/guard-$1.cmp"
        if [ "$2" = "$OSX" ]; then
            where "$W/guard-$1.txt" pango_ft2_font_map_new "$OSX"
        else
            where "$W/guard-$1.txt" pango_ft2_font_map_new "$OUT_P"
            cmp -s "$W/guard-game-$3.cmp" "$W/guard-$1.cmp" || { diff "$W/guard-game-$3.cmp" "$W/guard-$1.cmp" | head -10 >&2; fail "prewarmguard $1: the layouts differ from the game's"; }
        fi
    }
    for m in one twomaps thread; do
        guard game-$m "$OSX" $m "$GD/game-$m.txt"
        [ ! -e "$GD/game-$m.txt" ] || fail "the game's libraries wrote a fonts-seen file (prewarmguard $m)"
    done
    # one font map, one thread, the map released at the end: learned and saved; then pre-warmed from that file
    guard one "$OUT_P:$OSX" one "$GD/one.txt"
    seen_check "$GD/one.txt" "prewarmguard one"
    cp "$GD/one.txt" "$GD/one-warm.txt"
    guard one-warm "$OUT_P:$OSX" one "$GD/one-warm.txt"
    prewarm_check "$GD/one-warm.txt" "prewarmguard one"
    # a second font map switches it off for good: nothing written; a stale temporary file is removed at the load
    echo stale > "$GD/twomaps.txt.tmp"
    guard twomaps "$OUT_P:$OSX" twomaps "$GD/twomaps.txt"
    [ ! -e "$GD/twomaps.txt" ] || fail "prewarmguard twomaps: the second font map did not switch the pre-warm off (the file was written)"
    [ ! -e "$GD/twomaps.txt.tmp" ] || fail "prewarmguard twomaps: the stale temporary file was not removed at the load"
    # a second thread switches it off for good: nothing written, cold and after a pre-warm from a learned file
    guard thread "$OUT_P:$OSX" thread "$GD/thread.txt"
    [ ! -e "$GD/thread.txt" ] || fail "prewarmguard thread: the second thread did not switch the pre-warm off (the file was written)"
    cp "$GD/one.txt" "$GD/thread-warm.txt"
    guard thread-warm "$OUT_P:$OSX" thread "$GD/thread-warm.txt"
    cmp -s "$GD/one.txt" "$GD/thread-warm.txt" || fail "prewarmguard thread: the file changed after the second thread switched the pre-warm off"
    # a full table (512 entries of earlier sessions, none of them asked for): each new fontset takes the place of the
    # least recently used entry (the learned app font count is out of reach, so nothing is pre-warmed)
    {
        printf 'fonts-seen 1\nsession\t40\nappfonts\t999999\nhook\t0\n'
        for i in $(seq 0 511); do
            printf 'e\t%d\t-\t-\t0x1.8p+6\t0x1p+0\t0x0p+0\t0x0p+0\t0x1p+0\t33\t0\t0\t400\t4\t0\t%d\t0\t1\t=PwGuard\n' $((11 + i % 30)) $((1024 * (i + 1)))
        done
    } > "$GD/full.in"
    cp "$GD/full.in" "$GD/full.txt"
    guard full "$OUT_P:$OSX" one "$GD/full.txt"
    grep '^e	' "$GD/full.in" | sort > "$GD/full-old.e"
    grep '^e	' "$GD/full.txt" | sort > "$GD/full-new.e"
    total=$(wc -l < "$GD/full-new.e" | tr -d ' ')
    fresh=$(awk -F'\t' '$2 == 41' "$GD/full-new.e" | wc -l | tr -d ' ')
    comm -23 "$GD/full-old.e" "$GD/full-new.e" > "$GD/full-removed.e"
    comm -12 "$GD/full-old.e" "$GD/full-new.e" > "$GD/full-kept.e"
    removed=$(wc -l < "$GD/full-removed.e" | tr -d ' ')
    [ "$total" = 512 ] && [ "$fresh" -gt 0 ] && [ "$removed" = "$fresh" ] \
        || fail "prewarmguard full table: $total entries, $fresh new, $removed old ones gone (expected 512, at least 1 new, as many gone)"
    awk -F'\t' 'NR == FNR {if ($2 > m) m = $2; next} $2 < m {bad = 1} END {exit bad}' "$GD/full-removed.e" "$GD/full-kept.e" \
        || fail "prewarmguard full table: an entry used more recently than a kept one was evicted"
    echo "pre-warm rules: layouts identical with the game's in all 7 runs; one map and thread learned $(grep -c '^e	' "$GD/one.txt") fontsets and pre-warmed them; a second font map and a second thread switched it off (nothing written, a learned file unchanged); a stale temporary file removed; a full table took $fresh new fontsets in place of the $removed least recently used"
fi

echo "=== textlibs gate: FreeType glyphs (ftglyphs)"
fontfiles=()
while IFS= read -r -d '' f; do fontfiles+=("$f"); done < <(find "$GAME" \( -iname '*.otf' -o -iname '*.ttf' \) -type f -print0 | sort -z)
[ ${#fontfiles[@]} -gt 0 ] || fail "no .otf or .ttf files in the install"
run ftglyphs-game "$OSX" "$P/ftglyphs" "${fontfiles[@]}"
run ftglyphs-ours "$OUT_P:$OSX" "$P/ftglyphs" "${fontfiles[@]}"
where "$W/ftglyphs-game.txt" FT_Init_FreeType "$OSX"
where "$W/ftglyphs-ours.txt" FT_Init_FreeType "$(from FT_Init_FreeType)"
grep -v '^lib ' "$W/ftglyphs-game.txt" > "$W/ftglyphs-game.cmp"
grep -v '^lib ' "$W/ftglyphs-ours.txt" > "$W/ftglyphs-ours.cmp"
sets=$(grep -c ' m[0-3] n' "$W/ftglyphs-game.cmp" || true)
[ "$sets" = $(( ${#fontfiles[@]} * 28 )) ] || fail "ftglyphs wrote $sets glyph sets for ${#fontfiles[@]} fonts"
if ! cmp -s "$W/ftglyphs-game.cmp" "$W/ftglyphs-ours.cmp"; then
    diff "$W/ftglyphs-game.cmp" "$W/ftglyphs-ours.cmp" | head -20 >&2
    fail "$(diff "$W/ftglyphs-game.cmp" "$W/ftglyphs-ours.cmp" | grep -c '^<' || true) FreeType lines differ"
fi
echo "${#fontfiles[@]} fonts: $sets of $sets glyph sets, every face and size line identical"

{
    echo "pairs=$pairs"; echo "fonts=$fonts"; echo "hooks=$hooks"; echo "taken=$taken"; echo "refused=$refused"
    echo "cases=$cases"; echo "phooks=$phooks"; echo "fontfiles=${#fontfiles[@]}"; echo "sets=$sets"; echo "prewarm=$PREWARM"
    if [ $PREWARM = 1 ]; then
        echo "seen_textbench=$(grep -c '^e	' "$W/seen-textbench.txt")"; echo "seen_pangocases=$(grep -c '^e	' "$W/seen-pangocases.txt")"
    fi
} > "$W/summary.txt"
echo "=== textlibs gate: passed"

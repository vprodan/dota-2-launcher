#!/bin/bash
# verify.sh <Dota 2 install folder> (the folder that holds game/, for example
# ".../Steam/steamapps/common/dota 2 beta"): the identity gate of the experimental text libraries (`make textlibs`
# runs it when the install is at Steam's default location). It checks the libraries in vendor/textlibs/out/ (built by
# src/textlibs/build.sh) against the game's own and, only when every check passes, writes
# vendor/textlibs/out/known.txt: "<sha256>  <file name>" for each file of game/bin/osx64 they were checked against
# and depend on. The app turns the option on only for an install whose files match those digests.
# The libraries are the ones out/libraries.txt names (written by build.sh). The checks:
#   1. each library exports exactly the symbol names of the game's copy; every name they import from GLib, GObject,
#      GModule and GThread (which stay the game's) is exported by the game's library;
#   2. experiments/textlibs/textbench (Pango on the game's Fontconfig rules and its 34 UI fonts, 16 (family, size)
#      pairs): the extents and bitmaps of every pair, the page, the font count and the calls of the game's
#      FT_New_Face hook are identical with the game's libraries and with the rebuilt ones first in
#      DYLD_LIBRARY_PATH, and the rebuilt ones were the ones loaded; so is which of core/tools/fonts' files
#      Fontconfig takes (the rules' <fontpattern> list names some of them, not others), and what Fontconfig
#      prints about the rules;
#   3. experiments/textlibs/pangocases (Pango more widely: about 120 layouts with Latin and other scripts, scripts
#      the fonts lack, widths, wrap and ellipsize modes, heights, spacing, alignment, markup, an attribute list, a
#      rotated context; extents, lines, runs, glyphs, cursor and hit-test hashes, rendered bitmaps; the families,
#      metrics and calls of PangoFT2's FT_New_Face hook): every line but "lib" and "time", and the page, identical
#      with the game's libraries and with the rebuilt ones;
#   4. experiments/textlibs/ftglyphs (FreeType alone, every .otf/.ttf of the game, 7 sizes, 4 load modes): every
#      face, size and glyph-set line identical;
#   5. the font pre-warm of the rebuilt PangoFT2 (patches/textlibs/pango-0007-font-prewarm.patch; when out/ has
#      PangoFT2): checks 2 and 3 run the rebuilt libraries twice, each program with a fonts-seen file of its own in the
#      verify folder (-s): cold (no file: the libraries learn into it) and pre-warmed (the file from the cold run: the
#      fonts it names are loaded before the first layout); both runs must equal the game's, the file must name fonts
#      and the second run must have pre-warmed all of it. The game's libraries ignore the option (no file appears).
#      Check 3 runs a third time from derived entries (the app's Prepare fonts: the learned file with every entry
#      marked "d" and one more no case asks for): equal to the game's but for PangoFT2's hook count (the extra entry's
#      fonts are opened); afterwards the extra entry is still derived and the entries the cases asked for are learned.
#      experiments/textlibs/prewarmguard checks the pre-warm's rules, its layouts equal to the game's: with one font map
#      and thread it learns, saves after the map is released and pre-warms; a second font map or a second thread
#      switches it off (no file written, a learned file unchanged); a stale <file>.tmp is removed at the load; a full
#      table (512 entries) takes each new fontset in place of the least recently used entry.
# Read-only on the install: it reads the libraries and fonts and runs the two test programs (x86_64, Rosetta) on
# them; nothing is written into the install and the game is not started. Fontconfig gets a throw-away HOME.
# Output: vendor/textlibs/verify/ (the test programs, their output, the fonts-seen files, gate.txt).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
V="$ROOT/vendor/textlibs"
OUT="$V/out"   # or the folder given as the second argument (libraries built elsewhere, for example by CI)
W="$V/verify"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
fail() { echo "textlibs verify: FAILED: $*" >&2; rm -f "$OUT/known.txt"; exit 1; }
[ $# -eq 1 ] || [ $# -eq 2 ] || { echo "usage: src/textlibs/verify.sh <Dota 2 install folder> [<folder with the built libraries>]" >&2; exit 2; }
[ $# -eq 2 ] && OUT="$(cd "$2" && pwd -P)"
GAME="$(cd "$1" && pwd -P)/game"
OSX="$GAME/bin/osx64"
[ -d "$OSX" ] || { echo "textlibs verify: $1 has no game/bin/osx64" >&2; exit 2; }
OUT_P="$(cd "$OUT" 2>/dev/null && pwd -P)" || { echo "textlibs verify: no $OUT (run src/textlibs/build.sh first)" >&2; exit 2; }
[ -s "$OUT/libraries.txt" ] || { echo "textlibs verify: no $OUT/libraries.txt (run src/textlibs/build.sh)" >&2; exit 2; }
OURS=$(tr '\n' ' ' < "$OUT/libraries.txt")
# The game's files the libraries replace or use (the app hashes the same list, textLibsGameFiles in Help.swift):
# the text libraries, the GLib libraries they link, and Panorama's library that loads them.
GAMEFILES="libharfbuzz.dylib libfontconfig.dylib libfreetype.dylib libpango-1.0.dylib libpangoft2-1.0.dylib libglib-2.0.dylib libgobject-2.0.dylib libgmodule-2.0.dylib libgthread-2.0.dylib libpanorama_text_pango.dylib"
for f in $OURS; do
    case " $GAMEFILES " in *" $f "*) ;; *) fail "$f is not one of the game's text files this gate knows" ;; esac
    [ -f "$OUT/$f" ] || fail "$OUT/$f is missing (run src/textlibs/build.sh)"
done
has() { case " $OURS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
for f in $GAMEFILES; do [ -f "$OSX/$f" ] || fail "the install has no game/bin/osx64/$f"; done
FONTDIR="$GAME/dota/panorama/fonts"
FCPATH="$GAME/core/panorama/fonts"
[ -f "$FCPATH/fonts.conf" ] || fail "the install has no core/panorama/fonts/fonts.conf"
rm -f "$OUT/known.txt"
rm -rf "$W"; mkdir -p "$W/bin" "$W/home"
# The game's files are digested now and again at the end: a change in between (a Steam update) fails the gate.
digests() { (cd "$OSX" && for f in $GAMEFILES; do echo "$(shasum -a 256 "$f" | cut -d' ' -f1)  $f"; done); }
digests > "$W/known.before"

echo "=== textlibs verify: symbols"
for f in $OURS; do
    nm -gU -arch x86_64 "$OSX/$f" | awk '{print $3}' | sort > "$W/exports-game-$f.txt"
    nm -gU "$OUT/$f" | awk '{print $3}' | sort > "$W/exports-ours-$f.txt"
    if ! cmp -s "$W/exports-game-$f.txt" "$W/exports-ours-$f.txt"; then
        diff "$W/exports-game-$f.txt" "$W/exports-ours-$f.txt" | head -20 >&2
        fail "$f exports other names than the game's copy"
    fi
    echo "$f: the same $(wc -l < "$W/exports-ours-$f.txt" | tr -d ' ') exported names"
done
# what the rebuilt libraries import from the game's GLib libraries (nm -m names the library of each import)
for g in glib gobject gmodule gthread; do
    has lib$g-2.0.dylib && continue
    nm -gU -arch x86_64 "$OSX/lib$g-2.0.dylib" | awk '{print $3}' | sort > "$W/exports-game-$g.txt"
    for f in $OURS; do nm -m "$OUT/$f" | awk -v l="lib$g-2)" '$1 == "(undefined)" && $(NF - 1) == "(from" && $NF == l {print $3}'; done | sort -u > "$W/imports-$g.txt"
    missing=$(comm -23 "$W/imports-$g.txt" "$W/exports-game-$g.txt")
    [ -z "$missing" ] || fail "the game's lib$g-2.0.dylib does not export: $missing"
    echo "lib$g-2.0.dylib: the $(wc -l < "$W/imports-$g.txt" | tr -d ' ') names the rebuilt libraries import from it are in the game's copy"
done
has libglib-2.0.dylib || [ -s "$W/imports-glib.txt" ] || fail "the rebuilt libraries import nothing from GLib (HarfBuzz built without it?)"

echo "=== textlibs verify: test programs"
FTINC="$V/src/freetype-2.5.3/include"
[ -f "$FTINC/ft2build.h" ] || fail "no FreeType headers in $FTINC (run src/textlibs/build.sh)"
for t in textbench ftglyphs; do
    clang -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall -I"$FTINC" "$ROOT/experiments/textlibs/$t.c" -o "$W/bin/$t" \
        || fail "cannot build $t"
done
# pangocases needs Pango's, GLib's and Fontconfig's headers (the trees build.sh leaves); it links none of them
PGINC="-I$V/src/pango-1.36.8 -I$V/stage/glib/glib-2.0 -I$V/src/fontconfig-2.11.1 -I$FTINC"
[ -f "$V/src/pango-1.36.8/pango/pango-features.h" ] && [ -f "$V/stage/glib/glib-2.0/glib.h" ] \
    || fail "no Pango or GLib headers in vendor/textlibs (run src/textlibs/build.sh)"
clang -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall $PGINC "$ROOT/experiments/textlibs/pangocases.c" -o "$W/bin/pangocases" \
    || fail "cannot build pangocases"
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

echo "=== textlibs verify: Pango pairs (textbench)"
EXTRA="$GAME/core/tools/fonts"
[ -d "$EXTRA" ] || fail "the install has no core/tools/fonts"
# the pre-warm's file of each program (check 5); the game's libraries must ignore it
PREWARM=0; has libpangoft2-1.0.dylib && PREWARM=1
run textbench-game "$OSX" "$W/bin/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-game.pgm" "$EXTRA"
[ ! -e "$W/seen-textbench.txt" ] || fail "the game's libraries wrote a fonts-seen file"
rm -rf "$W/home"; mkdir -p "$W/home"
run textbench-ours "$OUT_P:$OSX" "$W/bin/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-ours.pgm" "$EXTRA"
# seen_check <file> <program>: the cold run learned fonts into the file
seen_check() {
    [ -s "$1" ] && head -3 "$1" | grep -qx 'fonts-seen 1' && grep -q '^e	' "$1" || fail "$2 with the rebuilt libraries learned no fonts into $(basename "$1")"
}
# prewarm_check <file> <program>: the pre-warmed run loaded every entry of the file
prewarm_check() {
    local line; line=$(grep '^prewarm	' "$1" || true)
    [ -n "$line" ] || fail "$2: the pre-warmed run did not pre-warm (no prewarm line in $(basename "$1"))"
    echo "$line" | tr '\t' '\n' | awk -F= -v p="$2" '$1 == "entries" {e = $2} $1 == "of" {o = $2} $1 == "complete" {c = $2}
        END {if (e == 0 || e != o || c != 1) {print "textlibs verify: FAILED: " p ": pre-warmed " e + 0 " of " o + 0 " entries (complete " c + 0 ")" > "/dev/stderr"; exit 1}}' \
        || { rm -f "$OUT/known.txt"; exit 1; }
}
if [ $PREWARM = 1 ]; then
    seen_check "$W/seen-textbench.txt" textbench
    rm -rf "$W/home"; mkdir -p "$W/home"
    run textbench-prewarm "$OUT_P:$OSX" "$W/bin/textbench" -s "$W/seen-textbench.txt" "$FONTDIR" "$W/textbench-prewarm.pgm" "$EXTRA"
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

echo "=== textlibs verify: Pango cases (pangocases)"
rm -rf "$W/home"; mkdir -p "$W/home"
run pangocases-game "$OSX" "$W/bin/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-game.pgm"
[ ! -e "$W/seen-pangocases.txt" ] || fail "the game's libraries wrote a fonts-seen file"
rm -rf "$W/home"; mkdir -p "$W/home"
run pangocases-ours "$OUT_P:$OSX" "$W/bin/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-ours.pgm"
PCRUNS="ours"
if [ $PREWARM = 1 ]; then
    seen_check "$W/seen-pangocases.txt" pangocases
    rm -rf "$W/home"; mkdir -p "$W/home"
    run pangocases-prewarm "$OUT_P:$OSX" "$W/bin/pangocases" -s "$W/seen-pangocases.txt" "$FONTDIR" "$W/pangocases-prewarm.pgm"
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
    echo "=== textlibs verify: font pre-warm of derived entries (pangocases)"
    awk -F'\t' 'BEGIN {OFS = "\t"} {print} $1 == "e" {print "d"; if (!x) {x = $0}}
        END {split(x, f, "\t"); f[16] = 99999; s = f[1]; for (i = 2; i <= 19; i++) s = s "\t" f[i]; print s; print "c\t0\t20-7e"; print "d"}' \
        "$W/seen-pangocases.txt" | grep -v '^prewarm	' > "$W/seen-derived.txt"
    nd=$(grep -c '^d$' "$W/seen-derived.txt")
    rm -rf "$W/home"; mkdir -p "$W/home"
    run pangocases-derived "$OUT_P:$OSX" "$W/bin/pangocases" -s "$W/seen-derived.txt" "$FONTDIR" "$W/pangocases-derived.pgm"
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

    echo "=== textlibs verify: font pre-warm rules (prewarmguard)"
    clang -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall "$ROOT/experiments/textlibs/prewarmguard.c" -o "$W/bin/prewarmguard" \
        || fail "cannot build prewarmguard"
    GD="$W/guard"; mkdir -p "$GD"
    # guard <run> <DYLD_LIBRARY_PATH> <mode> <fonts-seen file>; its layouts must equal the game's run of the mode
    guard() {
        rm -rf "$W/home"; mkdir -p "$W/home"
        run "guard-$1" "$2" "$W/bin/prewarmguard" "$3" "$4" "$FONTDIR"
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

echo "=== textlibs verify: FreeType glyphs (ftglyphs)"
fontfiles=()
while IFS= read -r -d '' f; do fontfiles+=("$f"); done < <(find "$GAME" \( -iname '*.otf' -o -iname '*.ttf' \) -type f -print0 | sort -z)
[ ${#fontfiles[@]} -gt 0 ] || fail "no .otf or .ttf files in the install"
run ftglyphs-game "$OSX" "$W/bin/ftglyphs" "${fontfiles[@]}"
run ftglyphs-ours "$OUT_P:$OSX" "$W/bin/ftglyphs" "${fontfiles[@]}"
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

digests > "$W/known.after"
cmp -s "$W/known.before" "$W/known.after" || fail "the game's files changed during the check"
{
    echo "textlibs gate passed $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "libraries: $(cd "$OUT" && shasum -a 256 $OURS | awk '{printf "%s %s  ", $2, $1}')"
    echo "pairs 16/16, fonts $fonts, hook calls $hooks, pattern files $taken taken $refused refused, Pango cases $cases/$cases (PangoFT2 hook calls $phooks), FreeType fonts ${#fontfiles[@]}, glyph sets $sets/$sets"
    if [ $PREWARM = 1 ]; then echo "font pre-warm: pairs and Pango cases identical cold and pre-warmed ($(grep -c '^e	' "$W/seen-textbench.txt") and $(grep -c '^e	' "$W/seen-pangocases.txt") fontsets learned); rules: second font map and second thread off, stale temporary file removed, full table evicts the least recently used"; fi
} > "$W/gate.txt"
cp "$W/known.after" "$OUT/known.txt.new"
mv "$OUT/known.txt.new" "$OUT/known.txt"
echo "=== textlibs verify: passed; wrote $OUT/known.txt"
echo "set $(cd "$OUT" && shasum -a 256 $(cat libraries.txt) | shasum -a 256 | cut -c1-16) (a line \"<set> <where it was built>\" in src/textlibs/verified.txt, with known.txt copied to src/textlibs/known.txt, lets a build without the game ship these bytes)"
cat "$OUT/known.txt"

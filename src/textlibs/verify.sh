#!/bin/bash
# verify.sh <Dota 2 install folder> (the folder that holds game/, for example
# ".../Steam/steamapps/common/dota 2 beta"): the identity gate of the experimental text libraries (`make textlibs`
# runs it when the install is at Steam's default location). It checks the libraries in vendor/textlibs/out/ (built by
# src/textlibs/build.sh) against the game's own and, only when every check passes, writes
# vendor/textlibs/out/known.txt: "<sha256>  <file name>" for each file of game/bin/osx64 they were checked against
# and depend on. The app turns the option on only for an install whose files match those digests.
# The libraries are the ones out/libraries.txt names (written by build.sh). The checks:
#   1. each library exports exactly the symbol names of the game's copy; every name they import from GLib, GObject,
#      GModule and GThread (which stay the game's) is exported by the game's library; every name the game's
#      libpanorama_text_pango imports from one of them is exported by the rebuilt one;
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
# Checks 2 to 5 are src/textlibs/gate.sh (with the programs src/textlibs/gate-build.sh builds), the same script the app
# runs itself after a Dota update changed one of the files (TextLibs.swift).
# Read-only on the install: it reads the libraries and fonts and runs the test programs (x86_64, Rosetta) on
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
# what Panorama's text layer (libpanorama_text_pango, the game's library that calls them) imports from each rebuilt
# library is exported by it (nm -m names a library by its short name: libpango-1.0.dylib -> libpango-1); the app makes
# the same check itself when only that file changed (TextLibs.swift)
for f in $OURS; do
    short=$(echo "$f" | sed -E 's/[.]dylib$//; s/[.].*$//')
    nm -m -arch x86_64 "$OSX/libpanorama_text_pango.dylib" | awk -v l="$short)" '$1 == "(undefined)" && $(NF - 1) == "(from" && $NF == l {print $(NF - 2)}' | sort -u > "$W/imports-panorama-$f.txt"
    missing=$(comm -23 "$W/imports-panorama-$f.txt" "$W/exports-ours-$f.txt")
    [ -z "$missing" ] || fail "the rebuilt $f does not export what libpanorama_text_pango imports from it: $missing"
    echo "libpanorama_text_pango.dylib: the $(wc -l < "$W/imports-panorama-$f.txt" | tr -d ' ') names it imports from $f are exported by the rebuilt one"
done

echo "=== textlibs verify: test programs"
"$ROOT/src/textlibs/gate-build.sh" "$W/bin" || fail "cannot build the test programs"
# checks 2 to 5 (src/textlibs/gate.sh; the app runs the same script with the same programs after a Dota update)
"$ROOT/src/textlibs/gate.sh" "$GAME" "$OUT_P" "$W/bin" "$W" $OURS || fail "the behaviour checks failed (above)"
val() { awk -F= -v k="$1" '$1 == k {print $2}' "$W/summary.txt"; }

digests > "$W/known.after"
cmp -s "$W/known.before" "$W/known.after" || fail "the game's files changed during the check"
{
    echo "textlibs gate passed $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "libraries: $(cd "$OUT" && shasum -a 256 $OURS | awk '{printf "%s %s  ", $2, $1}')"
    echo "pairs $(val pairs)/16, fonts $(val fonts), hook calls $(val hooks), pattern files $(val taken) taken $(val refused) refused, Pango cases $(val cases)/$(val cases) (PangoFT2 hook calls $(val phooks)), FreeType fonts $(val fontfiles), glyph sets $(val sets)/$(val sets)"
    if [ "$(val prewarm)" = 1 ]; then echo "font pre-warm: pairs and Pango cases identical cold and pre-warmed ($(val seen_textbench) and $(val seen_pangocases) fontsets learned); rules: second font map and second thread off, stale temporary file removed, full table evicts the least recently used"; fi
} > "$W/gate.txt"
cp "$W/known.after" "$OUT/known.txt.new"
mv "$OUT/known.txt.new" "$OUT/known.txt"
echo "=== textlibs verify: passed; wrote $OUT/known.txt"
echo "set $(cd "$OUT" && shasum -a 256 $(cat libraries.txt) | shasum -a 256 | cut -c1-16) (a line \"<set> <where it was built>\" in src/textlibs/verified.txt, with known.txt copied to src/textlibs/known.txt, lets a build without the game ship these bytes)"
cat "$OUT/known.txt"

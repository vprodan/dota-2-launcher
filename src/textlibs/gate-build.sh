#!/bin/bash
# gate-build.sh <folder>: builds the identity gate's four test programs (experiments/textlibs/textbench.c, ftglyphs.c,
# pangocases.c, prewarmguard.c) for x86_64 into <folder>, ad hoc signed. They link none of the text libraries: each
# dlopen()s them by leaf name, so DYLD_LIBRARY_PATH decides whose are used (src/textlibs/gate.sh runs them twice).
# Needs the trees src/textlibs/build.sh leaves in vendor/textlibs (FreeType's, Pango's and Fontconfig's sources, GLib's
# headers in stage/) and Xcode's command line tools. Called by verify.sh (vendor/textlibs/verify/bin) and by build.sh
# (out/gate/, which src/Makefile bundles into the app as Contents/Helpers/textlibs-gate for the app's own check,
# TextLibs.swift). Source paths are mapped to ./ so no build path ends up in a shipped program.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
V="$ROOT/vendor/textlibs"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export LC_ALL=C
[ $# -eq 1 ] || { echo "usage: src/textlibs/gate-build.sh <folder>" >&2; exit 2; }
OUTDIR="$1"
fail() { echo "textlibs gate-build: FAILED: $*" >&2; exit 1; }
FTINC="$V/src/freetype-2.5.3/include"
[ -f "$FTINC/ft2build.h" ] || fail "no FreeType headers in $FTINC (run src/textlibs/build.sh)"
[ -f "$V/src/pango-1.36.8/pango/pango-features.h" ] && [ -f "$V/stage/glib/glib-2.0/glib.h" ] \
    || fail "no Pango or GLib headers in vendor/textlibs (run src/textlibs/build.sh)"
mkdir -p "$OUTDIR"
CC=(clang -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall "-ffile-prefix-map=$ROOT/=./")
for t in textbench ftglyphs; do
    "${CC[@]}" -I"$FTINC" "$ROOT/experiments/textlibs/$t.c" -o "$OUTDIR/$t" || fail "cannot build $t"
done
# pangocases needs Pango's, GLib's and Fontconfig's headers; it links none of them
"${CC[@]}" -I"$V/src/pango-1.36.8" -I"$V/stage/glib/glib-2.0" -I"$V/src/fontconfig-2.11.1" -I"$FTINC" \
    "$ROOT/experiments/textlibs/pangocases.c" -o "$OUTDIR/pangocases" || fail "cannot build pangocases"
"${CC[@]}" "$ROOT/experiments/textlibs/prewarmguard.c" -o "$OUTDIR/prewarmguard" || fail "cannot build prewarmguard"
for t in textbench ftglyphs pangocases prewarmguard; do
    codesign -f -s - "$OUTDIR/$t" 2>/dev/null || fail "cannot sign $t"
    if grep -qF -e "$ROOT" -e "$HOME/" "$OUTDIR/$t"; then fail "$t contains the build path"; fi
done

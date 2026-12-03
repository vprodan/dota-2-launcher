#!/bin/bash
# Builds the experimental option's text libraries (top-level Makefile: `make textlibs`): the versions of HarfBuzz,
# Fontconfig, FreeType and Pango that Dota 2 for macOS ships (HarfBuzz 0.9.35, Fontconfig 2.11.1, FreeType 2.5.3 with
# the Infinality patch set of 2014-11-29, Pango and PangoFT2 1.36.8), with the changes Valve made to them reproduced
# (patches/textlibs/README.md), built for x86_64 (the game runs under Rosetta) at -O2. Valve's own copies are built
# without optimisation.
# Everything goes into vendor/textlibs/ (git-ignored):
#   dl/      the source tarballs and the Infinality patch, fetched once and checked against the SHA-256 pinned below
#   src/     the unpacked, patched trees (made again on every run, so the build always starts clean)
#   stage/   FreeType, HarfBuzz and Fontconfig as the libraries built after them link against them, the GLib
#            headers and the GLib stubs
#   out/     libharfbuzz.dylib, libfontconfig.dylib, libfreetype.dylib, libpango-1.0.dylib, libpangoft2-1.0.dylib
#            (ad hoc signed), libraries.txt (their names, one per line: what the app bundles and loads), build.txt
#            (what they were built from), licenses/ and gate/ (the gate's test programs, src/textlibs/gate-build.sh,
#            for the app's own check); known.txt is added by src/textlibs/verify.sh when the identity gate passes
# The libraries keep Valve's install names and dependency names (@loader_path/<leaf>, @rpath/libfontconfig.dylib):
# placed in a folder before the game's bin/osx64 in DYLD_LIBRARY_PATH, they are found by leaf name before the game's
# own, find each other there and the game's GLib in bin/osx64.
# Needs no Dota install: HarfBuzz and Pango are compiled against GLib 2.42.0's headers from its release tarball (with
# src/textlibs/glibconfig.h, as GLib's configure is not run) and linked against src/textlibs/lib{glib,gobject,
# gmodule,gthread}-2.0.tbd, stubs with the names of the GLib functions they call; Fontconfig, HarfBuzz and Pango link
# against the libraries built here before them (their configure scripts find them through src/textlibs/pkg-config, a
# stand-in that knows only these packages).
# Needs only Xcode's command line tools (clang, make, patch, codesign) and curl; no Homebrew. The network is used
# once per download. The build is reproducible: with the same Xcode, two clean builds, also from different checkout
# folders, gave byte-identical libraries (2026-12-01, Apple clang 21.0.0, SDK 27.2; with Pango: see build.txt).
# Revert: rm -rf vendor/textlibs (plain `make` never needs it; the app then has no text libraries row).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# the old autotools builds pass paths through unquoted variables: a checkout path with a space breaks them obscurely
case "$ROOT" in *[[:space:]]*) echo "textlibs: the checkout's path must not contain spaces ($ROOT)" >&2; exit 1 ;; esac
V="$ROOT/vendor/textlibs"
PATCHES="$ROOT/patches/textlibs"
HERE="$ROOT/src/textlibs"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"   # the system's tools only (no Homebrew pkg-config, libtool or nm)
export LC_ALL=C
unset PKG_CONFIG PKG_CONFIG_PATH PKG_CONFIG_LIBDIR CFLAGS CXXFLAGS CPPFLAGS LDFLAGS MACOSX_DEPLOYMENT_TARGET SDKROOT
export ZERO_AR_DATE=1
J=4

HB_VERSION=0.9.35
HB_URL=https://www.freedesktop.org/software/harfbuzz/release/harfbuzz-$HB_VERSION.tar.bz2
HB_MIRROR=https://ftp.osuosl.org/pub/blfs/conglomeration/harfbuzz/harfbuzz-$HB_VERSION.tar.bz2   # Linux From Scratch's archive
HB_SHA256=0aa1a8aba6f502321cf6fef3c9d2c73dde48389c5ed1d3615a7691944c2a06ed
FC_VERSION=2.11.1
FC_URL=https://www.freedesktop.org/software/fontconfig/release/fontconfig-$FC_VERSION.tar.bz2
FC_MIRROR=https://ftp.osuosl.org/pub/blfs/conglomeration/fontconfig/fontconfig-$FC_VERSION.tar.bz2   # the same archive
FC_SHA256=dc62447533bca844463a3c3fd4083b57c90f18a70506e7a9f4936b5a1e516a99
FT_VERSION=2.5.3
FT_URL=https://download.savannah.gnu.org/releases/freetype/freetype-old/freetype-$FT_VERSION.tar.bz2
FT_MIRROR=https://sourceforge.net/projects/freetype/files/freetype2/$FT_VERSION/freetype-$FT_VERSION.tar.bz2/download   # FreeType's own second home
FT_SHA256=c0848b29d52ef3ca27ad92e08351f023c5e24ce8cea7d8fe69fc96358e65f75e
# bohoomil's fontconfig-ultimate, the commit that added this revision of the patch; its README carries the licence
INF_COMMIT=1186f7aef4fa37ff7947f809cf1242579bfc2671
INF_PATCH=infinality-2.5.3-2014.11.29.patch
INF_URL=https://raw.githubusercontent.com/bohoomil/fontconfig-ultimate/$INF_COMMIT/freetype/$INF_PATCH
INF_SHA256=6a5c054c9785346befc20b0de6c9dcb18c865bd073878a7c71e65fa775fa7c1c
INF_README_URL=https://raw.githubusercontent.com/bohoomil/fontconfig-ultimate/$INF_COMMIT/README.md
INF_README_SHA256=fe1e15e69d3543dc1168042a0cdda0175b8d6063eacd37566ac9b213be514a68
# headers only: the GLib the game ships (its libglib-2.0.dylib is used at run time)
GLIB_VERSION=2.42.0
GLIB_URL=https://download.gnome.org/sources/glib/2.42/glib-$GLIB_VERSION.tar.xz
GLIB_SHA256=94fbc0a7d10633433ff383e540607de649c1b46baaa59dea446a50977a6c4472
PANGO_VERSION=1.36.8
PANGO_URL=https://download.gnome.org/sources/pango/1.36/pango-$PANGO_VERSION.tar.xz
PANGO_SHA256=18dbb51b8ae12bae0ab7a958e7cf3317c9acfc8a1e1103ec2f147164a0fc2d07
# what out/ holds, in the order the app lists them (libraries.txt)
OURS="libharfbuzz.dylib libfontconfig.dylib libfreetype.dylib libpango-1.0.dylib libpangoft2-1.0.dylib"
STUBS="libglib-2.0.tbd libgobject-2.0.tbd libgmodule-2.0.tbd libgthread-2.0.tbd"

# The same macOS minimum as the app's helpers (src/Makefile); no checkout path in the binaries (__FILE__ in asserts).
MIN=-mmacosx-version-min=12.0
COMMON="-O2 $MIN -ffile-prefix-map=$V/=./ -Wno-everything"
CC="/usr/bin/clang -arch x86_64"
CXX="/usr/bin/clang++ -arch x86_64"
# Nothing is installed: the prefix only names folders the libraries never find (as Valve's build-machine paths).
PREFIX=/nonexistent/textlibs

step() { echo; echo "=== textlibs: $* ($(date +%H:%M:%S))"; }
fail() { echo "textlibs: $*" >&2; exit 1; }
fetch() { # fetch <file name> <sha256> <url> [<mirror url>...]: the first address that gives the pinned bytes
    # The projects' download servers are sometimes down for minutes (two release builds failed on a 504). Every address
    # is tried once and quickly first, so a dead server costs seconds when another address has the file; only when none
    # answers is each tried again with patience. Whatever answers, only the pinned SHA-256 is accepted.
    local name="$1" sha="$2" f="$V/dl/$1" url pass
    shift 2
    if [ -f "$f" ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$sha" ]; then return; fi
    for pass in quick patient; do
        for url in "$@"; do
            rm -f "$f.part"
            if [ $pass = quick ]; then
                curl -fL --connect-timeout 10 --max-time 120 --silent --show-error -o "$f.part" "$url" || true
            else
                curl -fL --connect-timeout 20 --max-time 300 --retry 6 --retry-delay 20 --retry-all-errors --silent --show-error \
                    -o "$f.part" "$url" || true
            fi
            if [ -f "$f.part" ] && [ "$(shasum -a 256 "$f.part" | cut -d' ' -f1)" = "$sha" ]; then mv "$f.part" "$f"; return; fi
            echo "textlibs: $name not obtained from $url ($pass try)" >&2
        done
    done
    rm -f "$f.part"
    fail "$name could not be downloaded with the pinned SHA-256 from any of its addresses"
}
unpack() { # unpack <tarball> <folder>: a fresh tree
    rm -rf "$V/src/$2"
    tar -xf "$V/dl/$1" -C "$V/src"
    [ -d "$V/src/$2" ] || fail "$1 has no $2/"
}
apply() { # apply <tree> <patch>
    patch -d "$V/src/$1" -p1 -s -N < "$2" || fail "$(basename "$2") does not apply to $1"
    find "$V/src/$1" -name '*.orig' -delete
}
tree_digest() { (cd "$V/src/$1" && find . -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-16); }
log() { echo "$V/log/$1.log"; }
run() { # run <log name> <command...>: output to the log, its end on failure
    local l; l=$(log "$1"); shift
    "$@" >>"$l" 2>&1 || { tail -30 "$l" >&2; fail "failed, see $l"; }
}

for tool in clang clang++ make patch curl shasum codesign install_name_tool lipo nm otool; do
    command -v $tool >/dev/null || fail "$tool is missing (install Xcode's command line tools: xcode-select --install)"
done
for f in glibconfig.h $STUBS; do [ -f "$HERE/$f" ] || fail "src/textlibs/ is incomplete (no $f)"; done
[ -x "$HERE/pkg-config" ] || fail "src/textlibs/ is incomplete (pkg-config)"
mkdir -p "$V/dl"
rm -rf "$V/src" "$V/stage" "$V/log" "$V/out.new"
mkdir -p "$V/src" "$V/stage/lib" "$V/stage/glib/glib-2.0" "$V/log"

step "sources"
fetch harfbuzz-$HB_VERSION.tar.bz2 $HB_SHA256 "$HB_URL" "$HB_MIRROR"
fetch fontconfig-$FC_VERSION.tar.bz2 $FC_SHA256 "$FC_URL" "$FC_MIRROR"
fetch freetype-$FT_VERSION.tar.bz2 $FT_SHA256 "$FT_URL" "$FT_MIRROR"
fetch $INF_PATCH $INF_SHA256 "$INF_URL"
fetch fontconfig-ultimate-README.md $INF_README_SHA256 "$INF_README_URL"
fetch glib-$GLIB_VERSION.tar.xz $GLIB_SHA256 "$GLIB_URL"
fetch pango-$PANGO_VERSION.tar.xz $PANGO_SHA256 "$PANGO_URL"

step "GLib $GLIB_VERSION headers"
unpack glib-$GLIB_VERSION.tar.xz glib-$GLIB_VERSION
G="$V/stage/glib/glib-2.0"
cp "$V/src/glib-$GLIB_VERSION/glib/glib.h" "$G/"
mkdir -p "$G/glib/deprecated"
cp "$V/src/glib-$GLIB_VERSION"/glib/*.h "$G/glib/"
cp "$V/src/glib-$GLIB_VERSION"/glib/deprecated/*.h "$G/glib/deprecated/"
rm -f "$G/glib/glib.h"
mkdir -p "$G/gobject"
cp "$V/src/glib-$GLIB_VERSION"/gobject/*.h "$G/gobject/"
mv "$G/glib/glib-object.h" "$G/"   # installed next to glib.h
cp "$V/src/glib-$GLIB_VERSION/gmodule/gmodule.h" "$G/"
cp "$HERE/glibconfig.h" "$G/"
for f in $STUBS; do cp "$HERE/$f" "$V/stage/lib/"; done

step "FreeType $FT_VERSION + Infinality $INF_PATCH"
FT="$V/src/freetype-$FT_VERSION"
unpack freetype-$FT_VERSION.tar.bz2 freetype-$FT_VERSION
# Two of the patch's hunks do not apply to 2.5.3's text: aflatin.c's in af_latin_hints_apply (it only adds locals that
# nothing in that function reads) and one in ftsynth.c (freetype-0001 makes that change). Anything else failing stops.
set +e; patch -d "$FT" -p1 -N < "$V/dl/$INF_PATCH" > "$(log infinality)" 2>&1; set -e
rejects=$(cd "$FT" && find . -name '*.rej' | sort | tr '\n' ' ')
[ "$rejects" = "./src/autofit/aflatin.c.rej ./src/base/ftsynth.c.rej " ] || fail "the Infinality patch applied differently than expected (rejects: ${rejects:-none}; $(log infinality))"
find "$FT" \( -name '*.rej' -o -name '*.orig' \) -delete
for p in "$PATCHES"/freetype-*.patch; do apply freetype-$FT_VERSION "$p"; done
cp "$PATCHES/freetype-valve-inf-settings.h" "$FT/valve-inf-settings.h"
FT_TREE=$(tree_digest freetype-$FT_VERSION)
(cd "$FT" && run freetype-configure ./configure --host=x86_64-apple-darwin --prefix=$PREFIX CC="$CC" \
    CFLAGS="$COMMON -include $FT/valve-inf-settings.h" \
    --with-zlib=yes --with-bzip2=yes --with-png=no --with-harfbuzz=no --disable-static)
run freetype-make make -C "$FT" -j$J
cp "$FT/objs/.libs/libfreetype.6.dylib" "$V/stage/lib/libfreetype.dylib"
install_name_tool -id @loader_path/libfreetype.dylib "$V/stage/lib/libfreetype.dylib" 2>/dev/null
# HarfBuzz's and Fontconfig's configure find GLib and this FreeType through src/textlibs/pkg-config
export PKG_CONFIG="$HERE/pkg-config"
export TEXTLIBS_GLIB_CFLAGS="-I$V/stage/glib/glib-2.0" TEXTLIBS_GLIB_LIBS="-L$V/stage/lib -lglib-2.0"
export TEXTLIBS_FT_CFLAGS="-I$FT/include" TEXTLIBS_FT_LIBS="-L$V/stage/lib -lfreetype"

step "HarfBuzz $HB_VERSION"
HB="$V/src/harfbuzz-$HB_VERSION"
unpack harfbuzz-$HB_VERSION.tar.bz2 harfbuzz-$HB_VERSION
HB_TREE=$(tree_digest harfbuzz-$HB_VERSION)
(cd "$HB" && run harfbuzz-configure ./configure --host=x86_64-apple-darwin --prefix=$PREFIX CC="$CC" CXX="$CXX" \
    CFLAGS="$COMMON" CXXFLAGS="$COMMON -std=gnu++98" \
    --with-glib=yes --with-freetype=yes --with-gobject=no --with-cairo=no --with-icu=no --with-graphite2=no \
    --with-coretext=no --with-uniscribe=no --disable-static)
grep -q '^#define HAVE_GLIB 1' "$HB/config.h" && grep -q '^#define HAVE_FREETYPE 1' "$HB/config.h" \
    || fail "HarfBuzz was configured without GLib or FreeType ($(log harfbuzz-configure))"
run harfbuzz-make make -C "$HB/src" -j$J libharfbuzz.la

step "Fontconfig $FC_VERSION"
FC="$V/src/fontconfig-$FC_VERSION"
unpack fontconfig-$FC_VERSION.tar.bz2 fontconfig-$FC_VERSION
for p in "$PATCHES"/fontconfig-*.patch; do apply fontconfig-$FC_VERSION "$p"; done
FC_TREE=$(tree_digest fontconfig-$FC_VERSION)
# Expat: the system's (/usr/lib/libexpat.1.dylib, as Valve's library links; configure falls back to -lexpat without
# pkg-config). The configuration and cache folders do not exist (Valve's library names its build machine's); the game sets
# FONTCONFIG_PATH to its own rules.
(cd "$FC" && run fontconfig-configure ./configure --host=x86_64-apple-darwin --prefix=$PREFIX CC="$CC" CFLAGS="$COMMON" \
    --sysconfdir=/nonexistent/etc --localstatedir=/nonexistent/var --disable-docs --disable-static)
run fontconfig-make make -C "$FC/src" -j$J

step "Pango $PANGO_VERSION"
PG="$V/src/pango-$PANGO_VERSION"
unpack pango-$PANGO_VERSION.tar.xz pango-$PANGO_VERSION
for p in "$PATCHES"/pango-*.patch; do apply pango-$PANGO_VERSION "$p"; done
PG_TREE=$(tree_digest pango-$PANGO_VERSION)
# HarfBuzz and Fontconfig staged under the names Valve's PangoFT2 records for them (@loader_path/<leaf>)
cp "$HB/src/.libs/libharfbuzz.0.dylib" "$V/stage/lib/libharfbuzz.dylib"
cp "$FC/src/.libs/libfontconfig.1.dylib" "$V/stage/lib/libfontconfig.dylib"
install_name_tool -id @loader_path/libharfbuzz.dylib "$V/stage/lib/libharfbuzz.dylib" 2>/dev/null
install_name_tool -id @loader_path/libfontconfig.dylib "$V/stage/lib/libfontconfig.dylib" 2>/dev/null
SL="-L$V/stage/lib"
export TEXTLIBS_GOBJECT_CFLAGS="-I$G" TEXTLIBS_GOBJECT_LIBS="$SL -lgobject-2.0 -lglib-2.0"
export TEXTLIBS_GMODULE_CFLAGS="-I$G" TEXTLIBS_GMODULE_LIBS="$SL -lgmodule-2.0 -lglib-2.0"
export TEXTLIBS_GTHREAD_CFLAGS="-I$G" TEXTLIBS_GTHREAD_LIBS="$SL -lgthread-2.0 -lglib-2.0"
export TEXTLIBS_HB_CFLAGS="-I$HB/src" TEXTLIBS_HB_LIBS="$SL -lharfbuzz"
export TEXTLIBS_FC_CFLAGS="-I$FC" TEXTLIBS_FC_LIBS="$SL -lfontconfig"
# The modules built in, as Valve's (arabic-lang and indic-lang in Pango, basic-fc in PangoFT2; the CoreText and
# Windows ones need backends that are not built). Only the FreeType backend; no Cairo, Xft or libthai.
(cd "$PG" && run pango-configure ./configure --host=x86_64-apple-darwin --prefix=$PREFIX CC="$CC" CXX="$CXX" \
    CFLAGS="$COMMON" --with-included-modules=yes --without-cairo --without-xft --disable-introspection \
    --disable-rebuilds --disable-gtk-doc --disable-man --disable-static)
grep -q '^#define HAVE_CORE_TEXT 1' "$PG/config.h" \
    || fail "Pango was configured without CoreText (its language list comes from CFLocale, as Valve's) ($(log pango-configure))"
# This libtool (2.4.2) takes x86_64-apple-darwin for Mac OS X 10.0-10.2 and links with -flat_namespace -undefined
# suppress; Valve's libraries and the three above are two-level. No flag: every name must resolve at link time.
sed -i '' 's/^allow_undefined_flag=.*/allow_undefined_flag=""/' "$PG/libtool"
# The generated enum files ship in the tarball (no glib-mkenums here): their stamps say they are current.
echo timestamp > "$PG/pango/s-enum-types-h"; echo timestamp > "$PG/pango/s-enum-types-c"
# the two libraries only (pango-querymodules and the tests need GLib functions the stubs do not have)
run pango-make make -C "$PG/pango/mini-fribidi" -j$J
run pango-make make -C "$PG/pango" -j$J libpango-1.0.la libpangoft2-1.0.la

step "out/"
O="$V/out.new"
mkdir -p "$O/licenses"
cp "$V/stage/lib/libfreetype.dylib" "$O/libfreetype.dylib"
cp "$HB/src/.libs/libharfbuzz.0.dylib" "$O/libharfbuzz.dylib"
cp "$FC/src/.libs/libfontconfig.1.dylib" "$O/libfontconfig.dylib"
cp "$PG/pango/.libs/libpango-1.0.0.dylib" "$O/libpango-1.0.dylib"
cp "$PG/pango/.libs/libpangoft2-1.0.0.dylib" "$O/libpangoft2-1.0.dylib"
install_name_tool -id @loader_path/libharfbuzz.dylib "$O/libharfbuzz.dylib" 2>/dev/null
install_name_tool -id @rpath/libfontconfig.dylib "$O/libfontconfig.dylib" 2>/dev/null
install_name_tool -id @rpath/libpango-1.0.dylib "$O/libpango-1.0.dylib" 2>/dev/null
install_name_tool -id @rpath/libpangoft2-1.0.dylib \
    -change $PREFIX/lib/libpango-1.0.0.dylib @loader_path/libpango-1.0.dylib "$O/libpangoft2-1.0.dylib" 2>/dev/null
for lib in $OURS; do codesign -f -s - "$O/$lib" 2>/dev/null; done
# What each one may link: Valve's names for each other and GLib, and system libraries
expect_deps() { # expect_deps <lib> <id> <non-system dependencies...>
    local f="$O/lib$1.dylib" id; shift
    lipo -archs "$f" | grep -qx x86_64 || fail "lib$1 is not x86_64 only"
    id=$(otool -D "$f" | tail -1); [ "$id" = "$1" ] || fail "$(basename "$f") has the install name $id"; shift
    local got want
    got=$(otool -L "$f" | tail -n +3 | awk '$1 !~ /^\/usr\/lib\// {print $1}' | sort | tr '\n' ' ')
    want=$(for d in "$@"; do echo "$d"; done | sort | tr '\n' ' ')
    [ "$got" = "$want" ] || fail "$(basename "$f") links ${got:-nothing outside /usr/lib} (expected ${want:-nothing})"
}
expect_deps freetype @loader_path/libfreetype.dylib
expect_deps harfbuzz @loader_path/libharfbuzz.dylib @loader_path/libglib-2.0.dylib @loader_path/libfreetype.dylib
expect_deps fontconfig @rpath/libfontconfig.dylib @loader_path/libfreetype.dylib
GL="@loader_path/libglib-2.0.dylib @loader_path/libgobject-2.0.dylib @loader_path/libgmodule-2.0.dylib @loader_path/libgthread-2.0.dylib"
expect_deps pango-1.0 @rpath/libpango-1.0.dylib $GL /System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation
expect_deps pangoft2-1.0 @rpath/libpangoft2-1.0.dylib @loader_path/libpango-1.0.dylib $GL @loader_path/libharfbuzz.dylib \
    @loader_path/libfreetype.dylib @loader_path/libfontconfig.dylib
for lib in "$O"/*.dylib; do
    otool -hv "$lib" | grep -q TWOLEVEL || fail "$(basename "$lib") is not linked two-level"
done
for lib in "$O"/*.dylib; do
    codesign --verify --strict "$lib" || fail "$(basename "$lib"): signature"
    if grep -qF -e "$ROOT" -e "$HOME/" "$lib"; then fail "$(basename "$lib") contains the build path"; fi
done

cp "$HB/COPYING" "$O/licenses/HarfBuzz-COPYING.txt"
cp "$FC/COPYING" "$O/licenses/Fontconfig-COPYING.txt"
cp "$FT/docs/LICENSE.TXT" "$O/licenses/FreeType-LICENSE.TXT"
cp "$FT/docs/FTL.TXT" "$O/licenses/FreeType-FTL.TXT"
cp "$FT/src/bdf/README" "$O/licenses/FreeType-BDF-README.txt"     # the BDF and PCF drivers' own (X11-style) licences
cp "$FT/src/pcf/README" "$O/licenses/FreeType-PCF-README.txt"
sed -n '1,/^ \*\//p' "$FC/src/fcmatrix.c" > "$O/licenses/Fontconfig-fcmatrix-notice.txt"   # one file under its own notice
grep -q 'Tuomas' "$O/licenses/Fontconfig-fcmatrix-notice.txt" || fail "fcmatrix.c's notice not found"
# the licence section of fontconfig-ultimate's README (the repository holds no separate licence file)
sed -n '/^### License/,$p' "$V/dl/fontconfig-ultimate-README.md" > "$O/licenses/Infinality-patch-LICENSE.txt"
grep -q 'The MIT License' "$O/licenses/Infinality-patch-LICENSE.txt" || fail "no licence section in fontconfig-ultimate's README"
cp "$V/src/glib-$GLIB_VERSION/COPYING" "$O/licenses/GLib-COPYING.txt"
cp "$PG/COPYING" "$O/licenses/Pango-COPYING.txt"
# pango-script.c's script iterator is derived from ICU, under ICU's own (X-style) notice
sed -n '1,/^ \*\//p' "$PG/pango/pango-script.c" > "$O/licenses/Pango-pango-script-ICU-notice.txt"
grep -q 'International Business Machines' "$O/licenses/Pango-pango-script-ICU-notice.txt" || fail "pango-script.c's ICU notice not found"
for lib in $OURS; do echo "$lib"; done > "$O/libraries.txt"

{
    echo "textlibs: HarfBuzz $HB_VERSION, Fontconfig $FC_VERSION, FreeType $FT_VERSION + Infinality, Pango $PANGO_VERSION, x86_64 -O2 (src/textlibs/build.sh)"
    echo "source harfbuzz-$HB_VERSION.tar.bz2 sha256 $HB_SHA256 $HB_URL"
    echo "source fontconfig-$FC_VERSION.tar.bz2 sha256 $FC_SHA256 $FC_URL"
    echo "source freetype-$FT_VERSION.tar.bz2 sha256 $FT_SHA256 $FT_URL"
    echo "source $INF_PATCH sha256 $INF_SHA256 $INF_URL"
    echo "source pango-$PANGO_VERSION.tar.xz sha256 $PANGO_SHA256 $PANGO_URL"
    echo "source glib-$GLIB_VERSION.tar.xz sha256 $GLIB_SHA256 (headers only) $GLIB_URL"
    for p in "$PATCHES"/*.patch "$PATCHES"/*.h; do echo "patch ${p#$ROOT/} sha256 $(shasum -a 256 "$p" | cut -d' ' -f1)"; done
    for p in "$HERE/glibconfig.h" "$HERE"/*.tbd "$HERE/pkg-config"; do
        echo "input ${p#$ROOT/} sha256 $(shasum -a 256 "$p" | cut -d' ' -f1)"
    done
    echo "tree freetype $FT_TREE harfbuzz $HB_TREE fontconfig $FC_TREE pango $PG_TREE (patched sources, sha256 prefix)"
    echo "compiler $(/usr/bin/clang --version | head -1)"
    echo "sdk macosx $(xcrun --show-sdk-version 2>/dev/null || echo unknown)"
    echo "cflags $COMMON (paths mapped to ./), C++ -std=gnu++98; FreeType also -include valve-inf-settings.h"
    for lib in $OURS; do
        echo "out $lib sha256 $(shasum -a 256 "$O/$lib" | cut -d' ' -f1) bytes $(stat -f %z "$O/$lib")"
    done
} | sed -e "s|$ROOT/||g" > "$O/build.txt"

# the identity gate's test programs (src/textlibs/gate-build.sh), which the app carries for its own check after a Dota
# update (Contents/Helpers/textlibs-gate, with src/textlibs/gate.sh); not part of the set below
step "gate programs"
"$HERE/gate-build.sh" "$O/gate" || fail "the gate's test programs"
rm -rf "$V/out"; mv "$O" "$V/out"
rm -rf "$V/src/glib-$GLIB_VERSION"
step "done"
ls -l "$V/out"
# A build whose bytes passed the gate before (src/textlibs/verified.txt lists such sets; the gate needs a Dota install,
# which a build machine does not have) gets the tracked list of game files it was checked against. Any other build has
# no known.txt, so the app does not offer the option, until verify.sh has passed for it.
SET=$(cd "$V/out" && shasum -a 256 $(cat libraries.txt) | shasum -a 256 | cut -c1-16)
if grep -q "^$SET " "$HERE/verified.txt" 2>/dev/null && [ -f "$HERE/known.txt" ]; then
    cp "$HERE/known.txt" "$V/out/known.txt"
    echo "textlibs: set $SET is a verified build ($(grep "^$SET " "$HERE/verified.txt" | cut -d' ' -f2-)); known.txt taken from src/textlibs/known.txt"
else
    echo "textlibs: set $SET is not in src/textlibs/verified.txt: no known.txt yet;"
    echo "textlibs: src/textlibs/verify.sh <Dota 2 install folder> checks the libraries against the game and writes it"
fi

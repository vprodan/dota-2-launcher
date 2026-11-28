#!/bin/bash
# Builds the experimental KosmicKrisp option's driver for the app (top-level Makefile: `make kosmickrisp`; docs/MAINTAINING.md,
# "The KosmicKrisp driver"). Everything goes into vendor/kosmickrisp/ (git-ignored):
#   src/      the sources, fetched once at the pinned commits below
#   build-*/  the build folders (incremental)
#   native/   arm64 build tools (mesa_clc, vtn_bindgen2, kk_clc) built from the SAME patched tree as the driver
#   x86/      x86_64 static libraries (zstd, SPIRV-Tools) and the Khronos loader, installed
#   out/      what src/Makefile bundles into Contents/Helpers/kosmickrisp/: libvulkan.1.dylib (Khronos loader),
#             libvulkan_kosmickrisp.dylib (Mesa's KosmicKrisp with patches/kosmickrisp/), kosmickrisp_icd.json,
#             build.txt (what it was built from) and licenses/
# The game is x86_64 (Rosetta), so the driver and the loader are x86_64; Mesa's build tools run on this Mac (arm64).
# Needs, besides Xcode's tools: Homebrew's llvm, spirv-llvm-translator and spirv-tools (the native tools only), meson,
# ninja, cmake, git and python3. The network is used once per source (git fetch of one commit) and for three Python
# build modules (pinned versions, into a venv here).
# Revert: rm -rf vendor/kosmickrisp (plain `make` never needs it; the app then has no KosmicKrisp row).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
V="$ROOT/vendor/kosmickrisp"
PATCHES="$ROOT/patches/kosmickrisp"
# Homebrew's GNU ranlib corrupts the archives: the system tools first.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/bin"
J=${J:-$(sysctl -n hw.ncpu)}
MAP="-ffile-prefix-map=$V=."   # no checkout path in the binaries (make dist refuses them)

MESA_URL=https://gitlab.freedesktop.org/mesa/mesa.git
MESA_COMMIT=674c54fd70e3c9b969075da767601254f826a447
ZSTD_URL=https://github.com/facebook/zstd.git
ZSTD_COMMIT=f8745da6ff1ad1e7bab384bd1f9d742439278e99          # v1.5.7
SPIRV_TOOLS_URL=https://github.com/KhronosGroup/SPIRV-Tools.git
SPIRV_TOOLS_COMMIT=b1d2dc272aee6e6c9454d202fe88cbcbbeaab72c
SPIRV_HEADERS_URL=https://github.com/KhronosGroup/SPIRV-Headers.git
SPIRV_HEADERS_COMMIT=f6f78c717057ac7f5f3ea021f3f962aaf9d4da7e
VK_HEADERS_URL=https://github.com/KhronosGroup/Vulkan-Headers.git
VK_HEADERS_COMMIT=d277a0a3cda9c682708c93279f0c72cd6b0ae3f3    # v1.4.369
VK_LOADER_URL=https://github.com/KhronosGroup/Vulkan-Loader.git
VK_LOADER_COMMIT=7d76ff3c3eac272ed37f606e13915b3bd288c30b

step() { echo; echo "=== kosmickrisp: $* ($(date +%H:%M:%S))"; }
fetch() { # fetch <folder> <url> <commit>: one commit, no history
    local dir="$V/src/$1"
    if [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$3" ]; then return; fi
    rm -rf "$dir"; mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" fetch -q --depth 1 "$2" "$3"
    git -C "$dir" checkout -q --detach FETCH_HEAD
    test "$(git -C "$dir" rev-parse HEAD)" = "$3"
}

for tool in meson ninja cmake git python3; do command -v $tool >/dev/null || { echo "kosmickrisp: $tool is missing" >&2; exit 1; }; done
test -x /opt/homebrew/opt/llvm/bin/clang || { echo "kosmickrisp: Homebrew's llvm is missing (brew install llvm spirv-llvm-translator spirv-tools)" >&2; exit 1; }
mkdir -p "$V/src"

step "sources"
fetch zstd "$ZSTD_URL" "$ZSTD_COMMIT"
fetch SPIRV-Tools "$SPIRV_TOOLS_URL" "$SPIRV_TOOLS_COMMIT"
fetch SPIRV-Tools/external/spirv-headers "$SPIRV_HEADERS_URL" "$SPIRV_HEADERS_COMMIT"
fetch Vulkan-Headers "$VK_HEADERS_URL" "$VK_HEADERS_COMMIT"
fetch Vulkan-Loader "$VK_LOADER_URL" "$VK_LOADER_COMMIT"
# Mesa: the pinned commit, then patches/kosmickrisp/ in name order. A tree whose recorded patch digest differs
# (patches changed) is fetched again; the build folders stay and rebuild what changed.
PATCH_DIGEST=$(cat "$PATCHES"/*.patch | shasum -a 256 | cut -c1-16)
if [ "$(cat "$V/src/mesa.patched" 2>/dev/null)" != "$MESA_COMMIT $PATCH_DIGEST" ]; then
    rm -f "$V/src/mesa.patched"
    rm -rf "$V/src/mesa"
    fetch mesa "$MESA_URL" "$MESA_COMMIT"
    for p in "$PATCHES"/*.patch; do git -C "$V/src/mesa" apply --whitespace=nowarn "$p"; done
    echo "$MESA_COMMIT $PATCH_DIGEST" > "$V/src/mesa.patched"
fi

step "python build modules"
# Homebrew's Python when there is one (the system's 3.9 is too old for these versions)
PY=$(command -v /opt/homebrew/bin/python3 || command -v python3)
[ -x "$V/venv/bin/python3" ] && "$V/venv/bin/python3" -c 'import sys; sys.exit(sys.version_info < (3, 10))' || { rm -rf "$V/venv"; "$PY" -m venv "$V/venv"; }
"$V/venv/bin/pip" -q install mako==1.4.3 MarkupSafe==3.0.4 packaging==26.4 PyYAML==6.0.4
export PATH="$V/venv/bin:$PATH"

X86="-DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_SYSTEM_PROCESSOR=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_BUILD_TYPE=Release"
step "zstd (x86_64, static)"
cmake -S "$V/src/zstd/build/cmake" -B "$V/build-zstd" -G Ninja $X86 -DCMAKE_INSTALL_PREFIX="$V/x86" \
    -DCMAKE_C_FLAGS="$MAP" -DZSTD_BUILD_SHARED=OFF -DZSTD_BUILD_STATIC=ON -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_TESTS=OFF >/dev/null
ninja -C "$V/build-zstd" -j$J install >/dev/null
step "SPIRV-Tools (x86_64, static)"
cmake -S "$V/src/SPIRV-Tools" -B "$V/build-spirv-tools" -G Ninja $X86 -DCMAKE_INSTALL_PREFIX="$V/x86" \
    -DCMAKE_CXX_FLAGS="$MAP" -DSPIRV_SKIP_TESTS=ON -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_WERROR=OFF -DBUILD_SHARED_LIBS=OFF >/dev/null
ninja -C "$V/build-spirv-tools" -j$J install >/dev/null
step "Vulkan headers and the Khronos loader (x86_64)"
cmake -S "$V/src/Vulkan-Headers" -B "$V/build-vk-headers" -G Ninja -DCMAKE_INSTALL_PREFIX="$V/x86" >/dev/null
ninja -C "$V/build-vk-headers" install >/dev/null
# Built for /usr/local (only its search-path defaults hold the prefix, and the shim gives the loader its driver with
# VK_DRIVER_FILES), installed into x86/.
cmake -S "$V/src/Vulkan-Loader" -B "$V/build-loader" -G Ninja $X86 -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_INSTALL_PREFIX=/usr/local \
    -DCMAKE_PREFIX_PATH="$V/x86" -DVULKAN_HEADERS_INSTALL_DIR="$V/x86" -DCMAKE_C_FLAGS="$MAP" -DCMAKE_CXX_FLAGS="$MAP" -DBUILD_TESTS=OFF >/dev/null
ninja -C "$V/build-loader" -j$J >/dev/null
cmake --install "$V/build-loader" --prefix "$V/x86" >/dev/null

step "Mesa build tools (arm64) from $(cat "$V/src/mesa.patched")"
if [ ! -f "$V/build-native/build.ninja" ]; then
    meson setup "$V/build-native" "$V/src/mesa" --prefix="$V/native" --buildtype=release \
        -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= -Dplatforms=macos -Dopengl=false -Dglx=disabled -Degl=disabled \
        -Dgles1=disabled -Dgles2=disabled -Dgbm=disabled -Dllvm=enabled -Dxmlconfig=disabled -Dmesa-clc=enabled \
        -Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true -Dzstd=enabled \
        -Dbuild-tests=false -Dvideo-codecs= >/dev/null
fi
ninja -C "$V/build-native" -j$J src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 src/kosmickrisp/clc/kk_clc
mkdir -p "$V/native/bin"
cp "$V/build-native/src/compiler/clc/mesa_clc" "$V/build-native/src/compiler/spirv/vtn_bindgen2" \
   "$V/build-native/src/kosmickrisp/clc/kk_clc" "$V/native/bin/"

step "KosmicKrisp (x86_64)"
cat > "$V/x86_64.ini" <<EOF
[binaries]
c = ['/usr/bin/clang', '-arch', 'x86_64']
cpp = ['/usr/bin/clang++', '-arch', 'x86_64']
objc = ['/usr/bin/clang', '-arch', 'x86_64']
objcpp = ['/usr/bin/clang++', '-arch', 'x86_64']
ar = '/usr/bin/ar'
strip = '/usr/bin/strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'darwin'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
[properties]
needs_exe_wrapper = false
[built-in options]
c_args = ['-mmacosx-version-min=26.0', '$MAP']
c_link_args = ['-arch', 'x86_64', '-mmacosx-version-min=26.0']
cpp_args = ['-mmacosx-version-min=26.0', '$MAP']
cpp_link_args = ['-arch', 'x86_64', '-mmacosx-version-min=26.0']
objc_args = ['-mmacosx-version-min=26.0', '$MAP']
objc_link_args = ['-arch', 'x86_64', '-mmacosx-version-min=26.0']
objcpp_args = ['-mmacosx-version-min=26.0', '$MAP']
objcpp_link_args = ['-arch', 'x86_64', '-mmacosx-version-min=26.0']
EOF
if [ ! -f "$V/build-x86/build.ninja" ]; then
    PATH="$V/native/bin:$PATH" PKG_CONFIG_LIBDIR="$V/x86/lib/pkgconfig:$V/x86/share/pkgconfig" \
    meson setup "$V/build-x86" "$V/src/mesa" --cross-file "$V/x86_64.ini" --prefix="$V/x86" --buildtype=release \
        -Dvulkan-drivers=kosmickrisp -Dgallium-drivers= -Dplatforms=macos -Dopengl=false -Dglx=disabled -Degl=disabled \
        -Dgles1=disabled -Dgles2=disabled -Dgbm=disabled -Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system \
        -Dspirv-tools=enabled -Dzstd=enabled -Dxmlconfig=disabled -Dbuild-tests=false -Dvideo-codecs= --prefer-static >/dev/null
fi
PATH="$V/native/bin:$PATH" ninja -C "$V/build-x86" -j$J src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib

step "out/"
rm -rf "$V/out.new"; mkdir -p "$V/out.new/licenses"
cp "$V/build-x86/src/kosmickrisp/vulkan/libvulkan_kosmickrisp.dylib" "$V/out.new/"
cp "$V/x86/lib/libvulkan.1.dylib" "$V/out.new/"
install_name_tool -id @rpath/libvulkan_kosmickrisp.dylib "$V/out.new/libvulkan_kosmickrisp.dylib" 2>/dev/null
install_name_tool -id @rpath/libvulkan.1.dylib "$V/out.new/libvulkan.1.dylib" 2>/dev/null
# the driver next to its manifest (the loader resolves a relative library_path from the manifest's folder)
cat > "$V/out.new/kosmickrisp_icd.json" <<'EOF'
{
    "ICD": {
        "api_version": "1.4.368",
        "library_path": "./libvulkan_kosmickrisp.dylib"
    },
    "file_format_version": "1.0.1"
}
EOF
cp "$V/src/mesa/docs/license.rst" "$V/out.new/licenses/Mesa-license.rst"
cp "$V/src/Vulkan-Loader/LICENSE.txt" "$V/out.new/licenses/Vulkan-Loader-LICENSE.txt"
cp "$V/src/SPIRV-Tools/LICENSE" "$V/out.new/licenses/SPIRV-Tools-LICENSE.txt"
cp "$V/src/zstd/LICENSE" "$V/out.new/licenses/zstd-LICENSE.txt"
{
    echo "mesa $MESA_COMMIT patches $PATCH_DIGEST ($(ls "$PATCHES"/*.patch | wc -l | tr -d ' ') files)"
    echo "vulkan-loader $VK_LOADER_COMMIT vulkan-headers $VK_HEADERS_COMMIT spirv-tools $SPIRV_TOOLS_COMMIT zstd $ZSTD_COMMIT"
} > "$V/out.new/build.txt"
# Only system libraries and frameworks (and the loader's own id) may be linked.
for lib in "$V/out.new"/*.dylib; do
    lipo -archs "$lib" | grep -qx x86_64 || { echo "kosmickrisp: $lib is not x86_64" >&2; exit 1; }
    bad=$(otool -L "$lib" | tail -n +2 | awk '{print $1}' | grep -v -E '^(/usr/lib/|/System/Library/|@rpath/libvulkan)' || true)
    test -z "$bad" || { echo "kosmickrisp: $lib links outside the system: $bad" >&2; exit 1; }
done
if grep -lF -e "$ROOT" -e "$HOME/" "$V/out.new"/*.dylib; then echo "kosmickrisp: the build path is in a library above" >&2; exit 1; fi
rm -rf "$V/out"; mv "$V/out.new" "$V/out"
step "done"
ls -l "$V/out"

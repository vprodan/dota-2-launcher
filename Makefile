# Builds the app, "Dota 2 Launcher.app" (built as src/bin/Dota2Launcher.app), which
# contains everything it needs.
#   make               fetch + build Fossilize and fetch the ValveResourceFormat CLI (first time), then the app
#   make install       copy it to "/Applications/Dota 2 Launcher.app" (PREFIX=<folder> for another folder)
#   make dist          zip "Dota 2 Launcher.app" for a release: dist/Dota2Launcher-<version>.zip
#   make vcsexport     the shader lister alone (part of `make`; needs the .NET 9 SDK)
#   make kosmickrisp   optional: also the experimental KosmicKrisp driver (vendor/kosmickrisp; about 3 minutes on
#                      an M4 Pro the first time, fetches included), then the app with it (src/kosmickrisp/build-driver.sh says what it needs)
#   make textlibs      optional: also the experimental text libraries (HarfBuzz, Fontconfig, FreeType, Pango as the
#                      game ships them, at -O2; vendor/textlibs; under a minute) and their identity gate against the Dota 2
#                      install at Steam's default location, then the app with them (src/textlibs/build.sh says what it needs)
#   make experiments   optional: the capture hook, fozmodules and fozjoin (experiments/misslog builds
#                      with its own `make -C`)
#   make clean         build output; `make distclean` also the Fossilize build, vendor/vrf, vendor/kosmickrisp,
#                      vendor/textlibs and the patches
# Needs Xcode 26 (or its command line tools), cmake, ninja, git and the .NET 9 SDK. Build from a git clone (the
# Fossilize submodule). Uses the network once, to fetch Fossilize and the ValveResourceFormat CLI (bundled into
# the app; checked against SHA-256 values pinned here). A Dota 2 install is not needed to build.
FOZ := vendor/Fossilize
PATCHES := patches/fossilize-macos-prctl.patch patches/fossilize-readonly-pipeline-cache.patch

all: deps vrf vcsexport
	$(MAKE) -C src VRF_VERSION=$(VRF_VERSION)

# The ValveResourceFormat CLI (MIT; Source2Viewer-CLI, macOS arm64), bundled into the app: the rebuild reads the
# game files with it, and the shader lister (src/VcsExport.cs) was written against this version. Downloaded once
# from its GitHub release into vendor/vrf (git-ignored) and checked against the SHA-256 GitHub lists for the asset.
# To move to another version: change VRF_VERSION and VRF_SHA256, delete vendor/vrf, check the shader lister.
VRF_VERSION := 21.1
VRF_SHA256 := fdd1c7ae632af3b948560b38979e2e350fc18c328720ffe6efee38c6baf0ae06
VRF_LICENSE_SHA256 := 19549e9b3203eaf3938f35f98e63fc6b166a16af29936affa3df6ec7e2ae7f8d
VRF_RELEASE := https://github.com/ValveResourceFormat/ValveResourceFormat/releases/download/$(VRF_VERSION)
vrf: vendor/vrf/Source2Viewer-CLI vendor/vrf/LICENSE
vendor/vrf/Source2Viewer-CLI:
	mkdir -p vendor/vrf
	curl -fL --retry 3 -o vendor/vrf/cli-macos-arm64.zip $(VRF_RELEASE)/cli-macos-arm64.zip
	echo "$(VRF_SHA256)  vendor/vrf/cli-macos-arm64.zip" | shasum -a 256 -c -
	unzip -q -o vendor/vrf/cli-macos-arm64.zip -d vendor/vrf/unpacked
	@cli="$$(find vendor/vrf/unpacked -name Source2Viewer-CLI -type f | head -1)"; \
		test -n "$$cli" || { echo "vrf: Source2Viewer-CLI not found in the release zip" >&2; exit 1; }; \
		mv "$$(dirname "$$cli")"/* vendor/vrf/
	rm -r vendor/vrf/unpacked
	rm vendor/vrf/cli-macos-arm64.zip
	chmod +x $@
vendor/vrf/LICENSE:
	mkdir -p vendor/vrf
	curl -fsSL --retry 3 -o $@ https://raw.githubusercontent.com/ValveResourceFormat/ValveResourceFormat/$(VRF_VERSION)/LICENSE
	echo "$(VRF_LICENSE_SHA256)  $@" | shasum -a 256 -c -

# Fossilize is a git submodule pinned to the commit this was developed against. It is built for
# x86_64 on purpose: Dota 2 for macOS is an x86_64 program (Rosetta) and these pieces have to
# match the game's MoltenVK. The patches (a one-line macOS build fix; FOSSILIZE_PIPELINE_CACHE_READONLY=1
# for replays that must not rewrite the cache file) are applied to the working tree only (the submodule
# is marked "ignore = dirty"). After moving the submodule to another commit, run `make distclean` first.
# The binaries must not carry the checkout's path (Fossilize's asserts print __FILE__): it is mapped to "." here and in
# src/Makefile, and `make dist` refuses a package with the checkout's or the home folder's path in it. A Fossilize
# build from before this flag still has the path: `make distclean` once.
PREFIX_MAP := -ffile-prefix-map=$(CURDIR)=.
deps: $(FOZ)/build-x86_64/cli/fossilize-replay
$(FOZ)/build-x86_64/cli/fossilize-replay: $(PATCHES)
	git submodule update --init $(FOZ)
	git -C $(FOZ) submodule update --init --depth 1 rapidjson cli/volk cli/SPIRV-Headers cli/SPIRV-Tools cli/SPIRV-Cross
	@for p in $(PATCHES); do \
		if git -C $(FOZ) apply --check ../../$$p 2>/dev/null; then git -C $(FOZ) apply ../../$$p; \
		elif ! git -C $(FOZ) apply --reverse --check ../../$$p 2>/dev/null; then \
			echo "$$p neither applies nor is already applied (Fossilize moved?)" >&2; exit 1; fi; done
	cmake -S $(FOZ) -B $(FOZ)/build-x86_64 -G Ninja \
		-DCMAKE_C_FLAGS="$(PREFIX_MAP)" -DCMAKE_CXX_FLAGS="$(PREFIX_MAP)" \
		-DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 -DCMAKE_BUILD_TYPE=Release \
		-DFOSSILIZE_VULKAN_LAYER=OFF -DFOSSILIZE_TESTS=OFF -DFOSSILIZE_CLI=ON -DFOSSILIZE_REPLAYER_SPIRV_VAL=OFF \
		-DSPIRV_SKIP_TESTS=ON -DSPIRV_SKIP_EXECUTABLES=ON
	cmake --build $(FOZ)/build-x86_64 --target fossilize fossilize-replay fossilize-merge-db

# The app is built as src/bin/Dota2Launcher.app (no spaces, so make can handle the path)
# and installed and shipped under its display name.
APP_NAME := Dota 2 Launcher.app
BUILT := src/bin/Dota2Launcher.app

# PREFIX: another folder to install into (tests, a fresh-clone check), for example `make install PREFIX=/tmp/apps`.
PREFIX ?= /Applications
install: all
	@mkdir -p "$(PREFIX)"
	rm -rf "$(PREFIX)/$(APP_NAME)"
	cp -R $(BUILT) "$(PREFIX)/$(APP_NAME)"
	@# the whole bundle signed ad hoc, as `make dist` signs it (the build leaves only the linker's signature on each
	@# binary, which `codesign --verify` reports as unsealed); no Apple developer identity
	codesign --force --deep --sign - "$(PREFIX)/$(APP_NAME)"
	codesign --verify --deep --strict "$(PREFIX)/$(APP_NAME)"
	@echo "Installed $(PREFIX)/$(APP_NAME). Open it instead of pressing Play in Steam."

# Release file: just the app, zipped (a .app is a folder, so it has to be zipped to be attached
# to a release). It is signed ad hoc (no Apple developer identity), so it is not notarized:
# after downloading, macOS asks the user to confirm opening it (README, "Install").
VERSION := $(shell sed -n 's/^let appVersion = "\(.*\)"/\1/p' src/launcher/Core.swift)
STAGE := dist/stage
LICENSES = "$(STAGE)/$(APP_NAME)/Contents/Resources/licenses"
dist: all
	rm -rf dist && mkdir -p $(STAGE)
	cp -R $(BUILT) "$(STAGE)/$(APP_NAME)"
	mkdir -p $(LICENSES)
	cp LICENSE $(LICENSES)/Dota2Launcher-LICENSE.txt
	cp THIRD_PARTY_NOTICES.md $(LICENSES)/
	cp $(FOZ)/LICENSE $(LICENSES)/Fossilize-LICENSE.txt
	cp $(FOZ)/miniz/LICENSE $(LICENSES)/miniz-LICENSE.txt
	cp $(FOZ)/rapidjson/license.txt $(LICENSES)/rapidjson-license.txt
	cp $(FOZ)/cli/volk/LICENSE.md $(LICENSES)/volk-LICENSE.md
	cp $(FOZ)/cli/SPIRV-Headers/LICENSE $(LICENSES)/SPIRV-Headers-LICENSE.txt
	@# The Vulkan headers in Fossilize carry no licence file, only "SPDX-License-Identifier: Apache-2.0 OR MIT"; they
	@# are used under MIT: their copyright line, then the MIT text (Fossilize's, without its own copyright line).
	{ grep -m1 'Copyright' $(FOZ)/khronos/vulkan/vulkan_core.h | sed 's/^\*\* *//'; \
		echo "SPDX-License-Identifier: Apache-2.0 OR MIT (used here under the MIT licence below)"; \
		sed '1{/Copyright/d;}' $(FOZ)/LICENSE; } > $(LICENSES)/Vulkan-Headers-LICENSE.txt
	@# the experimental KosmicKrisp driver, when this app carries it (make kosmickrisp)
	if [ -d "$(STAGE)/$(APP_NAME)/Contents/Helpers/kosmickrisp" ]; then cp vendor/kosmickrisp/out/licenses/* $(LICENSES)/; fi
	@# the experimental text libraries, when this app carries them (make textlibs)
	if [ -d "$(STAGE)/$(APP_NAME)/Contents/Helpers/textlibs" ]; then cp vendor/textlibs/out/licenses/* $(LICENSES)/; fi
	cp vendor/vrf/LICENSE $(LICENSES)/ValveResourceFormat-LICENSE.txt
	cp vendor/vrf/THIRD_PARTY_NOTICES.txt $(LICENSES)/ValveResourceFormat-THIRD_PARTY_NOTICES.txt
	@bad="$$(find "$(STAGE)/$(APP_NAME)" -type f ! -path '*/Helpers/vrf/*' -exec grep -lF -e "$(CURDIR)" -e "$(HOME)/" {} +)"; \
		test -z "$$bad" || { echo "dist: the build path or home folder is in: $$bad (make distclean, then make dist)" >&2; exit 1; }
	codesign --force --deep --sign - "$(STAGE)/$(APP_NAME)"
	codesign --verify --deep --strict "$(STAGE)/$(APP_NAME)"
	@# Pango is LGPL: a download that carries the rebuilt text libraries must offer its source from the same place.
	@# The upstream tarball (whatever version build.sh fetched) and this project's patches and build scripts go next to
	@# the zip; attach both to the release.
	if [ -d "$(STAGE)/$(APP_NAME)/Contents/Helpers/textlibs" ]; then \
		cp vendor/textlibs/dl/pango-*.tar.xz dist/ && \
		tar -czf dist/Dota2Launcher-$(VERSION)-textlibs-source.tar.gz patches/textlibs src/textlibs; fi
	ditto -c -k --norsrc --noextattr --keepParent "$(STAGE)/$(APP_NAME)" dist/Dota2Launcher-$(VERSION).zip
	rm -rf $(STAGE)
	@ls -l dist

vcsexport:
	$(MAKE) -C src vcsexport
# The experimental KosmicKrisp option (docs/MAINTAINING.md, "KosmicKrisp (experimental)"): Mesa at a pinned commit with
# patches/kosmickrisp/, the Khronos loader, built for x86_64 into vendor/kosmickrisp/out, then the app, which bundles
# them when they are there. Plain `make` never builds or needs them. Revert: rm -rf vendor/kosmickrisp, make.
kosmickrisp:
	src/kosmickrisp/build-driver.sh
	$(MAKE) all
# The experimental text libraries (patches/textlibs/README.md): HarfBuzz 0.9.35, Fontconfig 2.11.1, FreeType 2.5.3 +
# Infinality and Pango 1.36.8 with Valve's changes, built for x86_64 at -O2 into vendor/textlibs/out, then the identity gate
# (src/textlibs/verify.sh, read-only on the install, never starts the game), which writes out/known.txt, the digests of
# the game files they were checked against; then the app, which bundles them when they are there. Without a Dota 2
# install at Steam's default location the gate is not run and known.txt is missing (the app then cannot offer the
# option): run src/textlibs/verify.sh <Dota 2 install folder> (or make textlibs TEXTLIBS_GAME=<that folder>). Plain
# `make` never builds or needs them.
# Revert: rm -rf vendor/textlibs, make.
TEXTLIBS_GAME := $(HOME)/Library/Application Support/Steam/steamapps/common/dota 2 beta
textlibs:
	src/textlibs/build.sh
	@if [ -d "$(TEXTLIBS_GAME)/game/bin/osx64" ]; then src/textlibs/verify.sh "$(TEXTLIBS_GAME)"; \
	else echo "textlibs: no Dota 2 install at Steam's default location, so vendor/textlibs/out/known.txt is missing;"; \
		echo "textlibs: run src/textlibs/verify.sh <Dota 2 install folder> to check the libraries and write it"; fi
	$(MAKE) all
experiments: deps
	$(MAKE) -C src/capture-hook
	$(MAKE) -C src bin/fozmodules
	$(MAKE) -C experiments
clean:
	rm -rf dist
	$(MAKE) -C src/capture-hook clean
	$(MAKE) -C src clean
	$(MAKE) -C experiments clean
	$(MAKE) -C experiments/misslog clean
	find experiments -name __pycache__ -type d -prune -exec rm -r {} +
# Also what `make` fetched or patched: the Fossilize build and working tree, the ValveResourceFormat CLI and the
# KosmicKrisp driver's sources and build (make kosmickrisp) and the text libraries' (make textlibs).
distclean: clean
	rm -rf vendor/Fossilize/build-x86_64
	rm -rf vendor/vrf
	rm -rf vendor/kosmickrisp
	rm -rf vendor/textlibs
	git -C vendor/Fossilize checkout -- .
.PHONY: all deps vrf install dist vcsexport kosmickrisp textlibs experiments clean distclean

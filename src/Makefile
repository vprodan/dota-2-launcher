# Builds Dota2Launcher.app and the helper programs bundled inside it. The helpers are x86_64 like
# the game; they link against the x86_64 Fossilize build and against capture-hook/libMoltenVK.tbd, a
# text stub for the game's MoltenVK, so the build needs no Dota install. The launcher itself is
# native arm64.
GAMEBIN ?= $(HOME)/Library/Application Support/Steam/steamapps/common/dota 2 beta/game/bin/osx64
FOZ ?= ../vendor/Fossilize
LAUNCHER := bin/Dota2Launcher.app
X86 := -arch x86_64 -mmacosx-version-min=12.0 -O2 -Wall -ffile-prefix-map=$(abspath ..)=.

all: bin/cachetool bin/fozsynth launcher

# Fossilize's static libraries (built by the top-level `make`).
FOZLIBS := $(FOZ)/build-x86_64/libfossilize.a $(FOZ)/build-x86_64/libminiz.a

# Inspect, check and prime MoltenVK pipeline-cache blobs.
bin/cachetool: cachetool.c capture-hook/libMoltenVK.tbd
	@mkdir -p bin
	xcrun --sdk macosx clang $(X86) -Wextra -I$(FOZ)/khronos $< capture-hook/libMoltenVK.tbd -o $@

# List the shader modules of a Fossilize capture with their SHA-256 (experiments only: `make experiments`).
bin/fozmodules: fozmodules.cpp $(FOZLIBS)
	@mkdir -p bin
	xcrun --sdk macosx clang++ $(X86) -std=gnu++14 -fno-exceptions -pthread -I$(FOZ) -I$(FOZ)/khronos -I$(FOZ)/rapidjson/include \
		$< $(FOZLIBS) -o $@

# fozsynth: derive (the Invoker set from the install), learn (the engine table, maintainers) and whitelist
# (hash lists for the spread passes); invoker.cpp.
bin/fozsynth: fozsynth.cpp invoker.cpp invoker-rules.h $(FOZLIBS)
	@mkdir -p bin
	xcrun --sdk macosx clang++ $(X86) -std=gnu++14 -fno-exceptions -pthread -I$(FOZ) -I$(FOZ)/khronos -I$(FOZ)/rapidjson/include \
		$< $(FOZLIBS) -o $@

# The launcher app (opened on its own, or as a Steam launch option). It contains a helper bundle, RebuildShaders.app:
# a copy of Fossilize's replay tool (x86_64) whose Info.plist carries Dota's bundle identifier.
# Apple keeps its Metal shader cache per bundle identifier, so shaders compiled by the helper
# land in Dota's cache. The launcher itself cannot carry that identifier (and is arm64).
HELPER := $(LAUNCHER)/Contents/Helpers/RebuildShaders.app
DOTA_ID := $(shell plutil -extract CFBundleIdentifier raw "$(GAMEBIN)/dota2.app/Contents/Info.plist" 2>/dev/null || echo com.valvesoftware.dota2)
$(HELPER)/Contents/MacOS/rebuildshaders: $(FOZ)/build-x86_64/cli/fossilize-replay
	@mkdir -p $(HELPER)/Contents/MacOS
	cp $< $@
	@printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<plist version="1.0"><dict>' \
		'<key>CFBundleIdentifier</key><string>$(DOTA_ID)</string>' \
		'<key>CFBundleExecutable</key><string>rebuildshaders</string><key>CFBundleName</key><string>rebuildshaders</string>' \
		'<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleIconName</key><string>AppIcon</string>' \
		'<key>CFBundlePackageType</key><string>APPL</string>' '</dict></plist>' > $(HELPER)/Contents/Info.plist
launcher: $(LAUNCHER)/Contents/MacOS/Dota2Launcher $(HELPER)/Contents/MacOS/rebuildshaders \
	$(LAUNCHER)/Contents/Resources/AppIcon.icns $(HELPER)/Contents/Resources/AppIcon.icns bundled kosmickrisp textlibs gamelaunch

# Everything else the app needs at run time is copied into it, so the app can be moved anywhere: the cache
# tool, the pipeline-database helper (fozsynth), Invoker's built-in engine table and tier table, and the shader lister that
# reads the game files (VcsExport.dll, built by `make vcsexport`; without it the app cannot rebuild, so the
# build warns). fozmodules and the capture hook are built by `make experiments`, not bundled.
BUNDLED := $(LAUNCHER)/Contents/Helpers/cachetool $(LAUNCHER)/Contents/Helpers/fozsynth \
	$(LAUNCHER)/Contents/Resources/invoker-engine.txt $(LAUNCHER)/Contents/Resources/invoker-engine-known.txt \
	$(LAUNCHER)/Contents/Resources/invoker-tier.txt $(LAUNCHER)/Contents/Helpers/vrf/Source2Viewer-CLI
bundled: $(BUNDLED)
	@if [ -f bin/VcsExport.dll ]; then cp bin/VcsExport.dll $(LAUNCHER)/Contents/Resources/; \
	else echo "warning: bin/VcsExport.dll not built (make vcsexport): this app cannot rebuild the caches" >&2; fi
$(LAUNCHER)/Contents/Resources/invoker-engine.txt: invoker-engine.txt
	@mkdir -p $(dir $@) && cp $< $@
# The engine table's baseline for the staleness signal (docs/incremental-rebuild.md); not part of the stamp.
$(LAUNCHER)/Contents/Resources/invoker-engine-known.txt: invoker-engine-known.txt
	@mkdir -p $(dir $@) && cp $< $@
# The first tier's table (which pipelines are built and installed first; docs/shader-cache.md, "The first tier"): it
# decides the build order only and is not part of the stamp.
$(LAUNCHER)/Contents/Resources/invoker-tier.txt: invoker-tier.txt
	@mkdir -p $(dir $@) && cp $< $@
# The ValveResourceFormat CLI with its native libraries (fetched by the top-level make into vendor/vrf), in a folder
# of its own; only code goes here (a text file in Helpers breaks the signature after zipping), its licence and notices
# go into Resources/licenses with `make dist`. Its version is checked, so a stale vendor/vrf is not shipped.
VRF_VERSION ?= 21.1
$(LAUNCHER)/Contents/Helpers/vrf/Source2Viewer-CLI: ../vendor/vrf/Source2Viewer-CLI ../vendor/vrf/LICENSE
	@mkdir -p bin/vrf-home
	@v="$$(env -i PATH=/usr/bin:/bin HOME="$(abspath bin/vrf-home)" DOTNET_BUNDLE_EXTRACT_BASE_DIR="$(abspath bin/vrf-home)" \
		../vendor/vrf/Source2Viewer-CLI --version 2>/dev/null | sed -n 's/^Version: //p')"; \
		case "$$v" in $(VRF_VERSION).*) ;; *) echo "src: vendor/vrf is ValveResourceFormat '$$v', want $(VRF_VERSION) (delete vendor/vrf and run make)" >&2; exit 1;; esac
	rm -rf $(LAUNCHER)/Contents/Helpers/vrf
	mkdir -p $(LAUNCHER)/Contents/Helpers/vrf
	cp -c ../vendor/vrf/Source2Viewer-CLI ../vendor/vrf/*.dylib $(LAUNCHER)/Contents/Helpers/vrf/
	chmod 644 $(LAUNCHER)/Contents/Helpers/vrf/*
	chmod 755 $(LAUNCHER)/Contents/Helpers/vrf/Source2Viewer-CLI
	touch $@
# The experimental KosmicKrisp option (docs/MAINTAINING.md, "KosmicKrisp (experimental)"). Bundled only when the
# top-level `make kosmickrisp` has built the driver into vendor/kosmickrisp/out; without it the app has no KosmicKrisp
# row and nothing of it is in the bundle. Helpers/kosmickrisp/: the shim (libMoltenVK.dylib, x86_64 like the game),
# the Khronos loader and the driver (x86_64). Resources/kosmickrisp/build.txt says what the driver was built from (text
# stays out of Helpers). The game is started by Helpers/game-launch (below).
KK_OUT := ../vendor/kosmickrisp/out
KK_DIR := $(LAUNCHER)/Contents/Helpers/kosmickrisp
KK_HAVE := $(wildcard $(KK_OUT)/libvulkan_kosmickrisp.dylib)
ifneq ($(KK_HAVE),)
kosmickrisp: $(KK_DIR)/libMoltenVK.dylib $(KK_DIR)/libvulkan.1.dylib $(KK_DIR)/libvulkan_kosmickrisp.dylib \
	$(LAUNCHER)/Contents/Resources/kosmickrisp/build.txt
	@rm -f $(KK_DIR)/kk-launch # its place before 2026-12-01 (now Helpers/game-launch)
else
kosmickrisp:
	@rm -rf $(KK_DIR) $(LAUNCHER)/Contents/Resources/kosmickrisp
endif
bin/kosmickrisp/libMoltenVK.dylib: kosmickrisp/shim.c
	@mkdir -p $(dir $@)
	xcrun --sdk macosx clang $(X86) -Wextra -Wno-unused-parameter -I$(FOZ)/khronos -dynamiclib -install_name libMoltenVK.dylib \
		-fvisibility=hidden $< -o $@
$(KK_DIR)/libMoltenVK.dylib: $(KK_DIR)/%: bin/kosmickrisp/%
	@mkdir -p $(dir $@) && cp $< $@
$(KK_DIR)/libvulkan.1.dylib $(KK_DIR)/libvulkan_kosmickrisp.dylib: $(KK_DIR)/%: $(KK_OUT)/%
	@mkdir -p $(dir $@) && cp -c $< $@
$(LAUNCHER)/Contents/Resources/kosmickrisp/build.txt: $(KK_OUT)/build.txt
	@mkdir -p $(dir $@) && cp $< $@

# The experimental text libraries (TextLibs.swift): rebuilt copies of some of the game's text libraries (the same
# versions, compiled with optimisation), which the top-level `make textlibs` leaves in TEXTLIBS_OUT with libraries.txt
# (their file names, one per line), build.txt (what they were built from) and known.txt (the SHA-256 of the game files
# they were checked against). Bundled only when libraries.txt, every library it names and known.txt are there:
# Helpers/textlibs/ (the libraries, x86_64), Resources/textlibs/ (libraries.txt, build.txt, known.txt; text stays out of
# Helpers). The two folders are made again on every build, so they hold exactly what TEXTLIBS_OUT names. Without them
# the app has no row and nothing of it is in the bundle. Their licences go into Resources/licenses with `make dist`
# (top-level Makefile).
TEXTLIBS_OUT ?= ../vendor/textlibs/out
TL_DIR := $(LAUNCHER)/Contents/Helpers/textlibs
TL_RES := $(LAUNCHER)/Contents/Resources/textlibs
TL_LIBS := $(if $(wildcard $(TEXTLIBS_OUT)/libraries.txt),$(shell cat '$(TEXTLIBS_OUT)/libraries.txt'))
TL_MISSING := $(filter-out $(notdir $(wildcard $(addprefix $(TEXTLIBS_OUT)/,$(TL_LIBS)))),$(TL_LIBS))
TL_HAVE := $(if $(and $(TL_LIBS),$(wildcard $(TEXTLIBS_OUT)/known.txt)),$(if $(TL_MISSING),,yes))
# The app's own check after a Dota update changed one of the game's text files (TextLibs.swift): the identity gate's
# behaviour checks (textlibs/gate.sh into Resources/textlibs/) and their test programs (TEXTLIBS_OUT/gate/, built by
# textlibs/gate-build.sh, into Helpers/textlibs-gate/). Without them the app checks symbols only.
TL_GATE := $(LAUNCHER)/Contents/Helpers/textlibs-gate
TL_GATE_PROGRAMS := textbench ftglyphs pangocases prewarmguard
TL_GATE_HAVE := $(if $(TL_HAVE),$(if $(filter-out $(notdir $(wildcard $(TEXTLIBS_OUT)/gate/*)),$(TL_GATE_PROGRAMS)),,yes))
.PHONY: textlibs
textlibs:
	@rm -rf $(TL_DIR) $(TL_RES) $(TL_GATE)
ifneq ($(TL_HAVE),)
	@mkdir -p $(TL_DIR) $(TL_RES)
	@for l in $(TL_LIBS); do cp '$(TEXTLIBS_OUT)'/$$l $(TL_DIR)/; done
	@cp '$(TEXTLIBS_OUT)/libraries.txt' '$(TEXTLIBS_OUT)/known.txt' $(TL_RES)/
	@if [ -f '$(TEXTLIBS_OUT)/build.txt' ]; then cp '$(TEXTLIBS_OUT)/build.txt' $(TL_RES)/; fi
endif
ifneq ($(TL_GATE_HAVE),)
	@mkdir -p $(TL_GATE)
	@for t in $(TL_GATE_PROGRAMS); do cp '$(TEXTLIBS_OUT)'/gate/$$t $(TL_GATE)/; done
	@cp textlibs/gate.sh $(TL_RES)/
endif

# game-launch (launch/game-launch.c; arm64): starts the game as dota.sh does, with the KosmicKrisp shim's folder and/or
# the text libraries' folder first in DYLD_LIBRARY_PATH. In the bundle whenever either option is.
GAME_LAUNCH := $(LAUNCHER)/Contents/Helpers/game-launch
ifneq ($(KK_HAVE)$(TL_HAVE),)
gamelaunch: $(GAME_LAUNCH)
else
gamelaunch:
	@rm -f $(GAME_LAUNCH)
endif
bin/game-launch: launch/game-launch.c
	@mkdir -p $(dir $@)
	xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=12.0 -O2 -Wall -Wextra $< -o $@
$(GAME_LAUNCH): bin/game-launch
	@mkdir -p $(dir $@) && cp $< $@

$(LAUNCHER)/Contents/Helpers/cachetool: bin/cachetool
	@mkdir -p $(dir $@) && cp $< $@
$(LAUNCHER)/Contents/Helpers/fozsynth: bin/fozsynth
	@mkdir -p $(dir $@) && cp $< $@

# Icons are layered Liquid Glass icons: launcher/icon.swift draws the layers, launcher/icon.json
# describes how they stack, and actool compiles both into each bundle (Assets.car, plus a flat
# AppIcon.icns for systems without Liquid Glass). macOS then renders the glass and its icon
# appearances (default, dark, clear, tinted) itself. The only image files in git are the README
# previews in docs/images, made by `readme-icons`.
# ICON_STYLE=flat is a fallback for build machines whose Xcode cannot compile layered icons: the
# same drawing flattened into a plain .icns (no glass, no appearances). It is the default when actool is missing
# (the Command Line Tools alone have no actool; it comes with Xcode).
ICON_STYLE ?= $(if $(shell xcrun -f actool 2>/dev/null),liquid,flat)
# $(1) = app bundle, $(2) = launcher|helper. Work folder: bin/icon-work-<app>/.
ifeq ($(ICON_STYLE),flat)
define LIQUID_ICON
	@mkdir -p bin/icon-work-$(2)/AppIcon.iconset $(1)/Contents/Resources
	xcrun swift launcher/icon.swift $(2) bin/icon-work-$(2)/AppIcon.iconset flat
	iconutil -c icns -o $(1)/Contents/Resources/AppIcon.icns bin/icon-work-$(2)/AppIcon.iconset
	@rm -f $(1)/Contents/Resources/Assets.car && touch $(1)
endef
else
define LIQUID_ICON
	@mkdir -p bin/icon-work-$(2)/AppIcon.icon/Assets $(1)/Contents/Resources
	xcrun swift launcher/icon.swift $(2) bin/icon-work-$(2)/AppIcon.icon/Assets
	@cp launcher/icon.json bin/icon-work-$(2)/AppIcon.icon/icon.json
	xcrun actool bin/icon-work-$(2)/AppIcon.icon --compile $(1)/Contents/Resources --app-icon AppIcon --platform macosx \
		--minimum-deployment-target 12.0 --output-partial-info-plist bin/icon-work-$(2)/partial.plist >/dev/null
	@touch $(1)
endef
endif
$(LAUNCHER)/Contents/Resources/AppIcon.icns: launcher/icon.swift launcher/icon.json
	$(call LIQUID_ICON,$(LAUNCHER),launcher)
$(HELPER)/Contents/Resources/AppIcon.icns: launcher/icon.swift launcher/icon.json
	$(call LIQUID_ICON,$(HELPER),helper)

# The icon pictures shown in README.md (docs/images/): each icon in four appearances, rendered by
# the ictool that ships inside Xcode's Icon Composer.
readme-icons: launcher/icon.swift launcher/icon.json
	@ic="$$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"; \
	[ -x "$$ic" ] || { echo "readme-icons: Icon Composer's ictool not found in Xcode" >&2; exit 1; }; \
	mkdir -p ../docs/images; \
	for app in launcher helper; do \
		mkdir -p bin/icon-work-$$app/Preview.icon/Assets && \
		xcrun swift $< $$app bin/icon-work-$$app/Preview.icon/Assets && cp launcher/icon.json bin/icon-work-$$app/Preview.icon/ && \
		for look in Default Dark ClearLight TintedDark; do \
			"$$ic" bin/icon-work-$$app/Preview.icon --export-preview macOS $$look 256 256 1 "$(abspath ../docs/images)/$$app-icon-$$look.png" >/dev/null || exit 1; \
		done; \
	done; ls ../docs/images
# The launcher's sources. Window rows come from their own files (Sections.swift); a new one is added here.
# The version in Info.plist comes from appVersion in launcher/Core.swift (one place).
APP_VERSION := $(shell sed -n 's/^let appVersion = "\(.*\)"/\1/p' launcher/Core.swift)
# The app's Swift sources.
LAUNCHER_SOURCES := main.swift Core.swift Invoker.swift Incremental.swift Update.swift SystemInfo.swift Sections.swift FullSet.swift CleanCache.swift KosmicKrisp.swift TextLibs.swift MachO.swift LaunchSettings.swift FontsDerive.swift Help.swift DockProgress.swift WorkAlert.swift AppUpdate.swift
# $(1) = app bundle, $(2) = bundle identifier, $(3) = name.
define LAUNCHER_PLIST
	@printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<plist version="1.0"><dict>' \
		'<key>CFBundleIdentifier</key><string>$(2)</string>' \
		'<key>CFBundleExecutable</key><string>Dota2Launcher</string><key>CFBundleName</key><string>$(3)</string>' \
		'<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleIconName</key><string>AppIcon</string>' \
		'<key>CFBundleShortVersionString</key><string>$(APP_VERSION)</string><key>CFBundleVersion</key><string>$(APP_VERSION)</string>' \
		'<key>LSMinimumSystemVersion</key><string>12.0</string>' \
		'<key>CFBundlePackageType</key><string>APPL</string><key>NSHighResolutionCapable</key><true/>' '</dict></plist>' > $(1)/Contents/Info.plist
endef
$(LAUNCHER)/Contents/MacOS/Dota2Launcher: $(addprefix launcher/,$(LAUNCHER_SOURCES))
	@mkdir -p $(LAUNCHER)/Contents/MacOS
	xcrun --sdk macosx swiftc -O -target arm64-apple-macos12.0 $^ -o $@
	$(call LAUNCHER_PLIST,$(LAUNCHER),io.github.vprodan.dota-2-launcher,Dota 2 Launcher)

# Required: VcsExport.dll, a .NET startup hook for the ValveResourceFormat CLI that reads the game's
# shaders, materials, models and particle effects for the rebuild (the Invoker export and module extraction).
# Compiled with the installed .NET 9 SDK's C# compiler (the newest 9.x when several are installed); no project
# file, no NuGet. The top-level `make` builds it before the app.
DOTNET ?= /usr/local/share/dotnet
CSC ?= $(lastword $(sort $(wildcard $(DOTNET)/sdk/9.*/Roslyn/bincore/csc.dll)))
NETREF ?= $(lastword $(sort $(wildcard $(DOTNET)/packs/Microsoft.NETCore.App.Ref/9.*/ref/net9.0)))
vcsexport: bin/VcsExport.dll
bin/VcsExport.dll: VcsExport.cs
	@mkdir -p bin
	@test -n "$(CSC)" && test -n "$(NETREF)" || { echo "src: .NET 9 SDK not found under $(DOTNET)" >&2; exit 1; }
	DOTNET_CLI_HOME="$(abspath bin)" DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1 $(DOTNET)/dotnet $(CSC) \
		-nologo -noconfig -nostdlib+ -target:library -langversion:13 -nullable:enable -optimize+ -deterministic+ \
		$(addprefix -r:,$(wildcard $(NETREF)/*.dll)) -out:$@ $<

# The tests of the incremental rebuild's logic (launcher/Incremental.swift): fingerprints, list diff, thresholds, the
# delta schedule, failure memory and back-off, the quarantine search, the staleness signal, the lock, the shader
# quality levels, the first tier's two-step state, the conditions of the window's instructions (launcher/Help.swift); and Invoker's quality rules and tier table rules (tests/rules.cpp). No game, no
# network, a few seconds; fixtures are written by the tests into a temporary folder.
test: bin/tests/incremental-tests bin/tests/rules-tests
	bin/tests/incremental-tests
	bin/tests/rules-tests
bin/tests/incremental-tests: launcher/Incremental.swift launcher/Help.swift launcher/FontsDerive.swift launcher/MachO.swift tests/main.swift
	@mkdir -p bin/tests
	xcrun --sdk macosx swiftc -O -target arm64-apple-macos12.0 $^ -o $@
# Invoker's shader-quality and tier table rules (invoker-rules.h) on fixtures; C++ only (no Swift): `make -C src bin/tests/rules-tests`.
bin/tests/rules-tests: tests/rules.cpp invoker-rules.h
	@mkdir -p bin/tests
	xcrun --sdk macosx clang++ -std=gnu++14 -O1 $< -o $@

clean:
	rm -rf bin
.PHONY: all launcher bundled kosmickrisp textlibs gamelaunch vcsexport test clean
.PHONY: readme-icons

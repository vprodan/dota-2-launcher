# libfozcapture.dylib: records the game's Vulkan create calls with Fossilize's StateRecorder.
# x86_64, because the game is an x86_64 program (Rosetta). It links against libMoltenVK.tbd, a
# text stub that names the MoltenVK functions used here, so no Dota install is needed to build;
# at run time the game's own libMoltenVK.dylib is the one that gets used.
# Needs vendor/Fossilize built for x86_64 (the top-level `make` does that).
FOZ ?= ../../vendor/Fossilize
FOZLIBS := $(FOZ)/build-x86_64/libfossilize.a $(FOZ)/build-x86_64/libminiz.a
bin/libfozcapture.dylib: fozcapture.cpp libMoltenVK.tbd $(FOZLIBS)
	@mkdir -p bin
	xcrun --sdk macosx clang++ -arch x86_64 -mmacosx-version-min=12.0 -std=gnu++14 -O2 -Wall -fno-exceptions -pthread -dynamiclib \
		-I$(FOZ) -I$(FOZ)/khronos -I$(FOZ)/rapidjson/include $< \
		$(FOZLIBS) libMoltenVK.tbd -o $@
clean:
	rm -rf bin
.PHONY: clean

# libmisslog.dylib (experiments only): fozcapture plus per-call pipeline timings. x86_64, like the game.
FOZ ?= ../../vendor/Fossilize
FOZLIBS := $(FOZ)/build-x86_64/libfossilize.a $(FOZ)/build-x86_64/libminiz.a
bin/libmisslog.dylib: misslog.cpp ../../src/capture-hook/libMoltenVK.tbd $(FOZLIBS)
	@mkdir -p bin
	xcrun --sdk macosx clang++ -arch x86_64 -mmacosx-version-min=12.0 -std=gnu++14 -O2 -Wall -fno-exceptions -pthread -dynamiclib \
		-I$(FOZ) -I$(FOZ)/khronos -I$(FOZ)/rapidjson/include $< \
		$(FOZLIBS) ../../src/capture-hook/libMoltenVK.tbd -o $@
clean:
	rm -rf bin
.PHONY: clean

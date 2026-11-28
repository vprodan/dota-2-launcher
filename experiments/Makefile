# Tools for the experiments (not needed for normal use).
all: bin/fozjoin
# fozjoin: split a capture into state and shader code, build module records from SPIR-V files,
# dump a tag's records as JSON lines.
FOZ ?= ../vendor/Fossilize
FOZLIBS := $(FOZ)/build-x86_64/libfossilize.a $(FOZ)/build-x86_64/libminiz.a
bin/fozjoin: fozjoin.cpp $(FOZLIBS)
	@mkdir -p bin
	xcrun --sdk macosx clang++ -arch x86_64 -mmacosx-version-min=12.0 -std=gnu++14 -O2 -Wall -fno-exceptions -pthread \
		-I$(FOZ) -I$(FOZ)/khronos -I$(FOZ)/rapidjson/include $< $(FOZLIBS) -o $@
clean:
	rm -rf bin
.PHONY: all clean

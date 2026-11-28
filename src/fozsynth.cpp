// fozsynth: the app's pipeline-database helper (bundled into the app as Contents/Helpers/fozsynth).
//
//   fozsynth derive <invoker-export.bin> <engine-table.txt> <out-dir> [...]
//                  the Invoker set, every pipeline derived from the installed game files (invoker.cpp)
//   fozsynth learn <invoker-export.bin> <out-table.txt> <capture.foz>...
//                  the built-in engine table from answer-key captures (invoker.cpp; maintainers only)
//   fozsynth whitelist <out.foz> <hashes.txt>
//                  pipeline hashes only, for a replay over a subset (the spread passes)
//
// The capture-based synthesis of predicted shaders (the default mode before 2026-11-25) and `write`
// (the capture-free set of route 2) were removed with the capture-based rebuild; both are in git history.
//
// Build (x86_64, against vendor/Fossilize/build-x86_64): make -C src bin/fozsynth
#include "fossilize.hpp"
#include "fossilize_db.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <algorithm>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

using namespace Fossilize;

// A JSON string the way Python's json module writes it (ensure_ascii).
static void py_string(std::string &out, const char *s, size_t n)
{
	out += '"';
	for (size_t i = 0; i < n; i++)
	{
		unsigned char c = (unsigned char)s[i];
		if (c == '"') out += "\\\"";
		else if (c == '\\') out += "\\\\";
		else if (c == '\n') out += "\\n";
		else if (c == '\t') out += "\\t";
		else if (c == '\r') out += "\\r";
		else if (c < 0x20 || c >= 0x7f) { char u[8]; snprintf(u, sizeof(u), "\\u%04x", c); out += u; }
		else out += char(c);
	}
	out += '"';
}

static std::unique_ptr<DatabaseInterface> open_db(const char *path, DatabaseMode mode)
{
	std::unique_ptr<DatabaseInterface> db(create_stream_archive_database(path, mode));
	if (!db || !db->prepare()) { fprintf(stderr, "fozsynth: cannot open %s\n", path); return nullptr; }
	return db;
}

static std::string hex16(uint64_t h)
{
	char b[17];
	snprintf(b, sizeof(b), "%016" PRIx64, h);
	return b;
}

#include "invoker.cpp"

// fozsynth whitelist <out.foz> <hashes.txt>: graphics-pipeline hashes with 1-byte payloads, for
// fossilize-replay --on-disk-replay-whitelist (it only asks whether a hash is present), so a pass over a
// subset of a large database needs this small file instead of a copy of the database.
static int whitelist_mode(const char *out_path, const char *list_path)
{
	FILE *f = fopen(list_path, "r");
	if (!f) { fprintf(stderr, "fozsynth: cannot read %s\n", list_path); return 1; }
	auto db = open_db(out_path, DatabaseMode::OverWrite);
	if (!db) { fclose(f); return 1; }
	char buf[64]; size_t n = 0, line = 0; const uint8_t zero = 0;
	while (fgets(buf, sizeof(buf), f))
	{
		line++;
		const char *p = buf;
		while (isspace((unsigned char)*p)) p++;
		if (!*p) continue; // blank line
		char *end = nullptr;
		errno = 0;
		unsigned long long h = strtoull(p, &end, 16);
		while (end && isspace((unsigned char)*end)) end++;
		if (end == p || errno || !end || *end || !isxdigit((unsigned char)*p))
		{ fprintf(stderr, "fozsynth whitelist: %s:%zu: not a pipeline hash\n", list_path, line); fclose(f); return 1; }
		if (!db->write_entry(RESOURCE_GRAPHICS_PIPELINE, h, &zero, 1, 0))
		{ fprintf(stderr, "fozsynth whitelist: cannot write %s\n", out_path); fclose(f); return 1; }
		n++;
	}
	fclose(f);
	db->flush();
	printf("wrote %zu pipeline hashes\n", n);
	return 0;
}

int main(int argc, char **argv)
{
	if (argc >= 2 && !strcmp(argv[1], "derive")) return inv::derive(argc - 2, argv + 2);
	if (argc >= 2 && !strcmp(argv[1], "learn")) return inv::learn(argc - 2, argv + 2);
	if (argc == 4 && !strcmp(argv[1], "whitelist")) return whitelist_mode(argv[2], argv[3]);
	fprintf(stderr, "usage: fozsynth derive <invoker-export.bin> <engine-table.txt> <out-dir> [...]   (invoker.cpp)\n"
	                "       fozsynth learn <invoker-export.bin> <out-table.txt> <capture.foz>...       (invoker.cpp)\n"
	                "       fozsynth whitelist <out.foz> <hashes.txt>\n");
	return 2;
}

// fozjoin: split a Fossilize capture into pipeline state and shader code, and build shader-module
// records from SPIR-V files, so a state-only capture can be joined with the SPIR-V of a local
// install (experiment, see docs/FINDINGS.md "State-only capture joined with the install's SPIR-V").
//
//   fozjoin strip   <capture.foz> <state.foz>      copy every record except shader modules
//   fozjoin modules <out.foz> <file.spv>...        write one shader-module record per SPIR-V file
//                                                  (flags 0, the way the game creates them) and
//                                                  print "fossilize_hash <tab> file" for each
//   fozjoin needed  <state.foz>                    print the module hashes the pipelines reference
//                                                  that the file does not contain
//   fozjoin compare <a.foz> <b.foz>                same records? hash sets per tag and every payload
//                                                  (decompressed) byte for byte; exit 0 when identical
//   fozjoin whitelist <out.foz> <hashes>           graphics-pipeline hashes only, for
//                                                  fossilize-replay --on-disk-replay-whitelist
//   fozjoin drop    <in.foz> <out.foz> <hashes>    copy everything except the listed graphics
//                                                  pipelines (e.g. the ones a replay failed on)
//   fozjoin dump    <in.foz> <tag>                 print the records of one tag, one per line: hash <tab> JSON
//   fozjoin load    <out.foz> <records>            write a database from such lines
//
// Join the two outputs with Fossilize's own tool: fossilize-merge-db <joined.foz> state.foz modules.foz
// Build: make -C experiments bin/fozjoin (x86_64, against vendor/Fossilize/build-x86_64).

#include "fossilize.hpp"
#include "fossilize_db.hpp"
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <memory>
#include <set>
#include <vector>

using namespace Fossilize;

static std::unique_ptr<DatabaseInterface> open_db(const char *path, DatabaseMode mode)
{
	std::unique_ptr<DatabaseInterface> db(create_stream_archive_database(path, mode));
	if (!db || !db->prepare())
	{
		fprintf(stderr, "fozjoin: cannot open %s\n", path);
		return nullptr;
	}
	return db;
}

static std::vector<Hash> hashes(DatabaseInterface &db, ResourceTag tag)
{
	size_t count = 0;
	if (!db.get_hash_list_for_resource_tag(tag, &count, nullptr)) return {};
	std::vector<Hash> list(count);
	if (count && !db.get_hash_list_for_resource_tag(tag, &count, list.data())) return {};
	return list;
}

// strip (drop == nullptr): copy everything except shader modules. drop: copy everything except
// the graphics pipelines whose hashes are listed (one per line, "0x" prefix optional).
static int copy_without(const char *in_path, const char *out_path, const char *drop_list)
{
	std::set<Hash> drop;
	if (drop_list)
	{
		FILE *f = fopen(drop_list, "r");
		if (!f) { fprintf(stderr, "fozjoin: cannot read %s\n", drop_list); return 1; }
		char buf[64];
		while (fgets(buf, sizeof(buf), f)) if (*buf > ' ') drop.insert(strtoull(buf, nullptr, 16));
		fclose(f);
	}
	auto in = open_db(in_path, DatabaseMode::ReadOnly);
	auto out = open_db(out_path, DatabaseMode::OverWrite);
	if (!in || !out) return 1;
	size_t copied = 0, skipped = 0;
	for (unsigned t = 0; t < RESOURCE_COUNT; t++)
	{
		auto tag = ResourceTag(t);
		for (Hash h : hashes(*in, tag))
		{
			bool leave = drop_list ? (tag == RESOURCE_GRAPHICS_PIPELINE && drop.count(h)) : tag == RESOURCE_SHADER_MODULE;
			if (leave) { skipped++; continue; }
			size_t size = 0;
			if (!in->read_entry(tag, h, &size, nullptr, PAYLOAD_READ_RAW_FOSSILIZE_DB_BIT)) return 1;
			std::vector<uint8_t> blob(size);
			if (!in->read_entry(tag, h, &size, blob.data(), PAYLOAD_READ_RAW_FOSSILIZE_DB_BIT) ||
			    !out->write_entry(tag, h, blob.data(), size, PAYLOAD_WRITE_RAW_FOSSILIZE_DB_BIT))
				return 1;
			copied++;
		}
	}
	out->flush();
	printf("copied %zu records, left out %zu %s\n", copied, skipped, drop_list ? "listed graphics pipelines" : "shader modules");
	return 0;
}

// A database of graphics-pipeline hashes with 1-byte payloads: fossilize-replay's
// --on-disk-replay-whitelist only asks whether a hash is present, so a pass over a subset needs this
// small file instead of a copy of the database.
static int whitelist(const char *out_path, const char *hash_list)
{
	FILE *f = fopen(hash_list, "r");
	if (!f) { fprintf(stderr, "fozjoin: cannot read %s\n", hash_list); return 1; }
	auto out = open_db(out_path, DatabaseMode::OverWrite);
	if (!out) { fclose(f); return 1; }
	char buf[64]; size_t n = 0; const uint8_t one = 0;
	while (fgets(buf, sizeof(buf), f))
		if (*buf > ' ' && out->write_entry(RESOURCE_GRAPHICS_PIPELINE, strtoull(buf, nullptr, 16), &one, 1, 0)) n++;
	fclose(f);
	printf("%zu pipeline hashes\n", n);
	return 0;
}

static int modules(const char *out_path, int count, char **files)
{
	auto out = open_db(out_path, DatabaseMode::OverWrite);
	if (!out) return 1;
	StateRecorder recorder;
	recorder.set_database_enable_application_feature_links(false);
	recorder.set_database_enable_compression(true);
	recorder.init_recording_synchronized(out.get());
	for (int i = 0; i < count; i++)
	{
		FILE *f = fopen(files[i], "rb");
		if (!f) { fprintf(stderr, "fozjoin: cannot read %s\n", files[i]); return 1; }
		std::vector<uint32_t> code;
		fseek(f, 0, SEEK_END);
		long size = ftell(f);
		fseek(f, 0, SEEK_SET);
		code.resize(size / 4);
		bool ok = size % 4 == 0 && fread(code.data(), 1, size, f) == size_t(size);
		fclose(f);
		if (!ok) { fprintf(stderr, "fozjoin: %s is not SPIR-V\n", files[i]); return 1; }
		VkShaderModuleCreateInfo info = { VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO };
		info.codeSize = size_t(size);
		info.pCode = code.data();
		Hash h = 0;
		if (!Hashing::compute_hash_shader_module(info, &h) ||
		    !recorder.record_shader_module((VkShaderModule)(uintptr_t)(i + 1), info, h))
		{
			fprintf(stderr, "fozjoin: cannot record %s\n", files[i]);
			return 1;
		}
		printf("%016" PRIx64 "\t%s\n", h, files[i]);
	}
	return 0;
}

// Pipelines reference modules by hash; the parser needs every referenced object, so this walks
// the JSON of each pipeline record cheaply: a module reference is "module": "<16 hex digits>".
static int needed(const char *path)
{
	auto db = open_db(path, DatabaseMode::ReadOnly);
	if (!db) return 1;
	std::set<Hash> have, want;
	for (Hash h : hashes(*db, RESOURCE_SHADER_MODULE)) have.insert(h);
	for (ResourceTag tag : { RESOURCE_GRAPHICS_PIPELINE, RESOURCE_COMPUTE_PIPELINE })
		for (Hash h : hashes(*db, tag))
		{
			size_t size = 0;
			if (!db->read_entry(tag, h, &size, nullptr, PAYLOAD_READ_NO_FLAGS)) return 1;
			std::string json(size, '\0');
			if (!db->read_entry(tag, h, &size, &json[0], PAYLOAD_READ_NO_FLAGS)) return 1;
			for (size_t at = json.find("\"module\""); at != std::string::npos; at = json.find("\"module\"", at + 8))
			{
				size_t q = json.find('"', json.find(':', at) + 1);
				if (q == std::string::npos) break;
				want.insert(strtoull(json.c_str() + q + 1, nullptr, 16));
			}
		}
	size_t missing = 0;
	for (Hash h : want)
		if (!have.count(h)) { printf("%016" PRIx64 "\n", h); missing++; }
	fprintf(stderr, "%zu modules referenced, %zu present, %zu missing\n", want.size(), want.size() - missing, missing);
	return 0;
}

// dump: one line per record of a tag: "<hash hex> <tab> <JSON payload>" (non-module tags are JSON).
static int dump(const char *path, int tag)
{
	auto db = open_db(path, DatabaseMode::ReadOnly);
	if (!db || tag < 0 || tag >= RESOURCE_COUNT || tag == RESOURCE_SHADER_MODULE) return 1;
	for (Hash h : hashes(*db, ResourceTag(tag)))
	{
		size_t size = 0;
		if (!db->read_entry(ResourceTag(tag), h, &size, nullptr, PAYLOAD_READ_NO_FLAGS)) return 1;
		std::string json(size, '\0');
		if (!db->read_entry(ResourceTag(tag), h, &size, &json[0], PAYLOAD_READ_NO_FLAGS)) return 1;
		for (char &c : json) if (c == '\n' || c == '\t') c = ' ';
		printf("%016" PRIx64 "\t%s\n", h, json.c_str());
	}
	return 0;
}

// load: write records "<tag> <tab> <hash hex> <tab> <JSON>" (as made by a script from dump output)
// into a new database. The hash is taken as given; the replayer does not recompute it.
static int load(const char *out_path, const char *tsv)
{
	auto out = open_db(out_path, DatabaseMode::OverWrite);
	FILE *f = fopen(tsv, "r");
	if (!out || !f) return 1;
	size_t n = 0;
	std::string line;
	for (int c; (c = fgetc(f)) != EOF;)
	{
		if (c != '\n') { line += char(c); continue; }
		size_t a = line.find('\t'), b = line.find('\t', a + 1);
		if (a != std::string::npos && b != std::string::npos)
		{
			int tag = atoi(line.c_str());
			Hash h = strtoull(line.c_str() + a + 1, nullptr, 16);
			const char *json = line.c_str() + b + 1;
			if (!out->write_entry(ResourceTag(tag), h, json, strlen(json), PAYLOAD_WRITE_COMPRESS_BIT)) { fclose(f); return 1; }
			n++;
		}
		line.clear();
	}
	fclose(f);
	out->flush();
	printf("wrote %zu records\n", n);
	return 0;
}

// compare: same records in both files? Per tag the hash sets, and for every hash in both the decompressed
// payloads byte for byte (how a derivation is checked against the set it replaces).
static int compare(const char *a_path, const char *b_path)
{
	auto a = open_db(a_path, DatabaseMode::ReadOnly);
	auto b = open_db(b_path, DatabaseMode::ReadOnly);
	if (!a || !b) return 1;
	static const char *names[] = { "application info", "sampler", "set layout", "pipeline layout", "shader module", "render pass",
	                               "graphics pipeline", "compute pipeline", "application blob link", "raytracing pipeline" };
	bool same = true;
	for (unsigned t = 0; t < RESOURCE_COUNT; t++)
	{
		auto tag = ResourceTag(t);
		auto ha = hashes(*a, tag), hb = hashes(*b, tag);
		std::set<Hash> sa(ha.begin(), ha.end()), sb(hb.begin(), hb.end());
		if (sa.empty() && sb.empty()) continue;
		size_t only_a = 0, only_b = 0, differ = 0, equal = 0;
		std::vector<uint8_t> pa, pb;
		for (Hash h : sa)
		{
			if (!sb.count(h)) { only_a++; continue; }
			size_t na = 0, nb = 0;
			if (!a->read_entry(tag, h, &na, nullptr, 0) || !b->read_entry(tag, h, &nb, nullptr, 0)) return 1;
			pa.resize(na); pb.resize(nb);
			if (!a->read_entry(tag, h, &na, pa.data(), 0) || !b->read_entry(tag, h, &nb, pb.data(), 0)) return 1;
			if (na == nb && !memcmp(pa.data(), pb.data(), na)) equal++;
			else if (differ++ < 3) printf("  %s %016" PRIx64 " differs (%zu / %zu bytes)\n", t < 10 ? names[t] : "?", h, na, nb);
		}
		for (Hash h : sb) if (!sa.count(h)) only_b++;
		printf("%-20s %8zu / %8zu records, %8zu equal, %zu differ, %zu only in the first, %zu only in the second\n",
		       t < 10 ? names[t] : "?", sa.size(), sb.size(), equal, differ, only_a, only_b);
		if (only_a || only_b || differ) same = false;
	}
	printf(same ? "SAME\n" : "DIFFERENT\n");
	return same ? 0 : 3;
}

int main(int argc, char **argv)
{
	if (argc == 4 && !strcmp(argv[1], "compare")) return compare(argv[2], argv[3]);
	if (argc == 4 && !strcmp(argv[1], "whitelist")) return whitelist(argv[2], argv[3]);
	if (argc == 4 && !strcmp(argv[1], "strip")) return copy_without(argv[2], argv[3], nullptr);
	if (argc == 5 && !strcmp(argv[1], "drop")) return copy_without(argv[2], argv[3], argv[4]);
	if (argc == 4 && !strcmp(argv[1], "modules") && argv[3][0] == '@')
	{
		// @list: one SPIR-V path per line (avoids xargs splitting the call and overwriting the file)
		std::vector<std::string> paths;
		FILE *f = fopen(argv[3] + 1, "r");
		if (!f) return 1;
		char buf[4096];
		while (fgets(buf, sizeof(buf), f)) { buf[strcspn(buf, "\n")] = 0; if (*buf) paths.push_back(buf); }
		fclose(f);
		std::vector<char *> ptrs;
		for (auto &p : paths) ptrs.push_back(&p[0]);
		return modules(argv[2], int(ptrs.size()), ptrs.data());
	}
	if (argc >= 4 && !strcmp(argv[1], "modules")) return modules(argv[2], argc - 3, argv + 3);
	if (argc == 3 && !strcmp(argv[1], "needed")) return needed(argv[2]);
	if (argc == 4 && !strcmp(argv[1], "dump")) return dump(argv[2], atoi(argv[3]));
	if (argc == 4 && !strcmp(argv[1], "load")) return load(argv[2], argv[3]);
	fprintf(stderr, "usage: fozjoin strip <capture.foz> <state.foz> | compare <a.foz> <b.foz> | drop <in.foz> <out.foz> <hashes> | whitelist <out.foz> <hashes> | modules <out.foz> <file.spv>... | needed <state.foz>\n"
	                "       fozjoin dump <in.foz> <tag> | load <out.foz> <records.tsv>\n");
	return 2;
}

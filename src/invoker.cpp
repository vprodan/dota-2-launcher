// Invoker (way D, docs/ways.md): every graphics pipeline the game may need, with its full Metal-relevant
// state, derived from the installed game's files alone. A port of an unpublished Python prototype
// (docs/FINDINGS.md, the two "Invoker (way D)" entries of 2026-11-23); the comments below name the
// prototype's steps (dc2, skinall, ppair, opair, build2, fullset, makedb, meshlay, fullstate).
// Compiled into fozsynth (included by fozsynth.cpp):
//
//   fozsynth derive <invoker-export.bin> <engine-table.txt> <out-dir> [--spv <dir>] [--modules-only]
//                   [--quality N] [--hashes] [--set FILE] [--families FILE]
//                   [--tier TABLE] [--tier-dump PREFIX] [--module-hashes FILE (with --spv)]
//
//   invoker-export.bin  VcsExport.dll VCS_MODE=invoker (src/VcsExport.cs): the install's shader
//                       combos and SPIR-V facts, materials, particle renderers, meshes and draw calls
//   engine-table.txt    the engine conventions the files do not hold (output state per shader family and
//                       pass, engine-made vertex buffers, the global descriptor set 3): the built-in
//                       src/invoker-engine.txt (bundled in the app), made with `fozsynth learn`
//   out-dir/modules.txt "sha256 <tab> vcs" of every module the set uses (for VCS_MODULES)
//   out-dir/invoker.foz the database (with --spv: <dir>/<sha256>.spv of those modules)
//   out-dir/groups.tsv  "pipeline hash <tab> m <tab> f <tab> b <tab> v": the pipeline's place (1, 2, ...)
//                       in its sibling groups for the spread passes, each group in hash order:
//                       m = same shaders and output state, f = same shaders, vertex input, which
//                       attachments exist, blend and topology, b = same shaders, vertex input, topology and
//                       attachment count, v = same shaders, topology and attachment count
//                       (then five group ids: the m, f, b, v group and the shader pair, numbered in key order)
//   --hashes            also out-dir/hashes.txt (every pipeline hash), for comparisons
//   --set FILE          the set in the installed-list format (sorted "g <hash>" / "c <hash>" lines; compute
//                       hashes name modules by SHA-256) and out-dir/pairs.tsv (pair id, vertex, pixel sha256).
//                       Known difference: FILE lists every compute pipeline, but invoker.foz leaves out those
//                       whose module declares push constants (the derived layout has no push-constant range).
//                       Kept as is: FILE feeds the stamp's set digest.
//   --families FILE     the shader families materials use without engine rows, with material counts
//                       (the staleness signal; src/invoker-engine-known.txt is this for the build learned on)
//   --quality N         S_SHADER_QUALITY (the user's video.txt setting.shaderquality; default 0)
//   --tier TABLE        the first tier (src/invoker-tier.txt): out-dir/tier.txt, the sorted graphics hashes the
//                       table selects (not written when the table looks stale; ignored with --modules-only)
//   --tier-dump PREFIX  relearning the tier table: PREFIX.modules and PREFIX.pairs
//                       (experiments/invoker/tier-table.py learn)
//   --module-hashes FILE  "sha256 <tab> Fossilize module hash" of every used module (needs --spv)
//
// Pipeline hashes are FNV-1a 64 over the pipeline's JSON text with sorted keys and "@<sha256>" module
// references, exactly as the prototype computed them, so the two can be compared hash for hash.
// Checked against the prototype's set (build 6988, docs/FINDINGS.md 2026-11-24 "Invoker in C++"): the
// same 1,240,446 pipelines, 11,911 modules, layouts and sibling groups, record for record.
// One deliberate difference: the prototype rebinds its draw call's material inside the loop over the
// material's alternatives, so later bone-weight / morph passes of the same draw call start from the last
// alternative (8 triples fewer on build 6988, none of them a new pipeline); here every pass starts from
// the draw call's own material.
// Coverage checks: `derive --dump-text <file or ->` writes every pipeline's text. No environment variable is read.
#include "miniz/miniz.h"
#include "invoker-rules.h"
#include <cctype>
#include <array>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <climits>
#include <deque>
#include <mutex>
#include <thread>
#include <tuple>

namespace inv {

// ---- strings ----

static std::unordered_map<std::string, int> pool_index;
static std::deque<std::string> pool;
static int S(const std::string &s)
{
	auto it = pool_index.find(s);
	if (it != pool_index.end()) return it->second;
	int id = int(pool.size());
	pool.push_back(s);
	pool_index.emplace(s, id);
	return id;
}
static const std::string &T(int id) { return pool[id]; }

static std::vector<std::string> split(const std::string &s, const std::string &sep)
{
	std::vector<std::string> out;
	size_t at = 0;
	for (size_t f; (f = s.find(sep, at)) != std::string::npos; at = f + sep.size()) out.push_back(s.substr(at, f - at));
	out.push_back(s.substr(at));
	return out;
}
static std::string replace_all(std::string s, const std::string &a, const std::string &b)
{
	for (size_t at = 0; (at = s.find(a, at)) != std::string::npos; at += b.size()) s.replace(at, a.size(), b);
	return s;
}
static bool ends_with(const std::string &s, const std::string &e) { return s.size() >= e.size() && !s.compare(s.size() - e.size(), e.size(), e); }
static bool starts_with(const std::string &s, const std::string &e) { return !s.compare(0, e.size(), e); }
static bool is_digits(const std::string &s) { if (s.empty()) return false; for (char c : s) if (c < '0' || c > '9') return false; return true; }
// a combo id (or another count) in the export: a whole decimal number in [0, INT_MAX]
static bool parse_id(const std::string &s, int &v)
{
	char *end = nullptr;
	errno = 0;
	long long x = strtoll(s.c_str(), &end, 10);
	if (end == s.c_str() || *end || errno || x < 0 || x > INT_MAX) return false;
	v = int(x);
	return true;
}
static std::string basename_of(const std::string &p) { size_t s = p.rfind('/'); return s == std::string::npos ? p : p.substr(s + 1); }
// name.rsplit("_vulkan_50_", 1)[0]
static std::string family_of_name(const std::string &n) { size_t a = n.rfind("_vulkan_50_"); return a == std::string::npos ? n : n.substr(0, a); }
static std::string family(const std::string &path) { return family_of_name(basename_of(path)); }

// a setting "S_X" or "S_X=2": key and value ((x.split("=") + ["1"])[:2])
static std::vector<int> kv_key, kv_val;
static void kv(int id, int &key, int &val)
{
	auto grow = [] { size_t n = std::max(pool.size() + 1, kv_key.size() * 2); kv_key.resize(n, -1); kv_val.resize(n, -1); };
	if (id >= int(kv_key.size())) grow();
	if (kv_key[id] < 0)
	{
		const std::string s = T(id);
		size_t e = s.find('=');
		int k = S(e == std::string::npos ? s : s.substr(0, e));
		int v = S(e == std::string::npos ? "1" : s.substr(e + 1, s.find('=', e + 1) == std::string::npos ? std::string::npos : s.find('=', e + 1) - e - 1));
		kv_key[id] = k; kv_val[id] = v;
	}
	key = kv_key[id]; val = kv_val[id];
}
static int key_of(int id) { int k, v; kv(id, k, v); return k; }

using Set = std::vector<int>;                       // a frozenset of strings: sorted, unique
using Dict = std::vector<std::pair<int, int>>;      // key -> value, sorted by key
static Set make_set(std::vector<int> v) { std::sort(v.begin(), v.end()); v.erase(std::unique(v.begin(), v.end()), v.end()); return v; }
static Set settings(const std::string &text)        // frozenset(x for x in text.split(", ") if x)
{
	std::vector<int> v;
	for (auto &x : split(text, ", ")) if (!x.empty()) v.push_back(S(x));
	return make_set(v);
}
static Dict dict_of(const std::string &text)        // dict((x.split("=") + ["1"])[:2] for x in ...)
{
	std::map<int, int> m;
	for (auto &x : split(text, ", ")) if (!x.empty()) { int k, v; kv(S(x), k, v); m[k] = v; }
	return Dict(m.begin(), m.end());
}
static int ZERO, ONE;
static int get(const Dict &d, int key, int dflt)
{
	auto it = std::lower_bound(d.begin(), d.end(), std::make_pair(key, INT32_MIN));
	return it != d.end() && it->first == key ? it->second : dflt;
}
static bool contains(const Set &s, int x) { return std::binary_search(s.begin(), s.end(), x); }

struct H2 { size_t operator()(const std::pair<int, int> &k) const { return std::hash<uint64_t>()((uint64_t(uint32_t(k.first)) << 32) | uint32_t(k.second)); } };
struct H3 { size_t operator()(const std::tuple<int, int, int> &k) const { return std::hash<uint64_t>()((uint64_t(uint32_t(std::get<0>(k))) << 40) ^ (uint64_t(uint32_t(std::get<1>(k))) << 12) ^ uint32_t(std::get<2>(k))); } };
struct HV { size_t operator()(const std::vector<int> &v) const { uint64_t h = 1469598103934665603ull; for (int x : v) { h ^= uint32_t(x); h *= 1099511628211ull; } return h; } };

// ---- the export file ----

struct Row { char table; std::vector<int> f; };
struct Section { char kind; std::string key; std::vector<Row> rows; };

// A bounded reader over p[0, n): every read checks the bytes are there.
struct Cursor
{
	const uint8_t *p; size_t n, i;
	bool need(size_t k) const { return k <= n - i; }
	bool varint(uint64_t &v)
	{
		v = 0;
		for (int shift = 0; shift <= 63; shift += 7)
		{
			if (i >= n) return false;
			uint8_t b = p[i++];
			v |= uint64_t(b & 0x7f) << shift;
			if (!(b & 0x80)) return true;
		}
		return false; // more than 10 bytes
	}
	bool size(size_t &v) { uint64_t x; if (!varint(x) || x > SIZE_MAX) return false; v = size_t(x); return true; }
	bool u32(uint32_t &v) { if (!need(4)) return false; v = uint32_t(p[i]) | uint32_t(p[i + 1]) << 8 | uint32_t(p[i + 2]) << 16 | uint32_t(p[i + 3]) << 24; i += 4; return true; }
};

static bool read_export(const char *path, std::vector<Section> &out)
{
	FILE *f = fopen(path, "rb");
	if (!f) { fprintf(stderr, "fozsynth derive: cannot read %s\n", path); return false; }
	long size = -1;
	if (fseek(f, 0, SEEK_END) == 0) size = ftell(f);
	if (size < 0 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); fprintf(stderr, "fozsynth derive: cannot read %s\n", path); return false; }
	std::vector<uint8_t> all(size);
	bool ok = fread(all.data(), 1, size, f) == size_t(size);
	fclose(f);
	if (!ok || size < 8 || memcmp(all.data(), "INVX", 4) || all[4] != 1) { fprintf(stderr, "fozsynth derive: %s is not an Invoker export\n", path); return false; }
	auto bad = [&](const std::string &where) { fprintf(stderr, "fozsynth derive: %s is truncated/malformed (%s)\n", path, where.c_str()); return false; };
	Cursor c{ all.data(), all.size(), 8 };
	std::vector<uint8_t> raw;
	while (c.i < c.n)
	{
		Section s;
		s.kind = char(c.p[c.i++]);
		size_t n;
		if (!c.size(n) || !c.need(n)) return bad("section key at byte " + std::to_string(c.i));
		s.key.assign((const char *)c.p + c.i, n); c.i += n;
		if (!c.size(n) || !c.need(n)) return bad("section " + s.key); // version
		c.i += n;
		uint32_t raw_size, stored;
		if (!c.u32(raw_size) || !c.u32(stored) || !c.need(stored)) return bad("section " + s.key);
		const uint8_t *p = c.p + c.i;
		if (stored < raw_size)
		{
			if (uint64_t(raw_size) > uint64_t(stored) * 1032 + 64) return bad("section " + s.key); // more than deflate can expand
			raw.resize(raw_size);
			mz_ulong len = raw_size;
			if (mz_uncompress(raw.data(), &len, p, stored) != MZ_OK || len != raw_size) return bad("section " + s.key + ", cannot decompress");
			p = raw.data();
		}
		c.i += stored;
		Cursor r{ p, raw_size, 0 };
		size_t count;
		if (!r.size(count) || count > r.n - r.i) return bad("section " + s.key + ", strings");
		std::vector<int> ids(count);
		for (size_t k = 0; k < count; k++)
		{
			size_t len;
			if (!r.size(len) || !r.need(len)) return bad("section " + s.key + ", strings");
			ids[k] = S(std::string((const char *)r.p + r.i, len)); r.i += len;
		}
		while (r.i < r.n)
		{
			Row row;
			row.table = char(r.p[r.i++]);
			size_t nf;
			if (!r.size(nf) || nf > r.n - r.i) return bad("section " + s.key + ", rows");
			row.f.resize(nf);
			for (size_t k = 0; k < nf; k++)
			{
				size_t at;
				if (!r.size(at) || at >= ids.size()) return bad("section " + s.key + ", rows");
				row.f[k] = ids[at];
			}
			s.rows.push_back(std::move(row));
		}
		out.push_back(std::move(s));
	}
	return true;
}

// ---- SPIR-V facts (VcsExport.cs Reflect) ----

struct Type2 { char base; int size; bool operator==(const Type2 &o) const { return base == o.base && size == o.size; } };
struct Module
{
	int entry = -1;
	std::map<int, Type2> vin;                         // input_types
	std::map<std::pair<int, int>, Type2> vout, fin;   // outputs, frag_inputs
	std::vector<std::array<int, 4>> desc;             // set, binding, type, count (sorted)
	int vin_text = -1;
	int file = -1;                                    // first .vcs it appears in
	// derived
	std::vector<int> u1;                              // locations of ('u',1) inputs, sorted
	std::set<int> morph;                              // locations of ('f',1)
};
static std::unordered_map<int, Module> modules; // by sha id
static Type2 type2(const std::string &t) { return Type2{ t[0], atoi(t.c_str() + 1) }; }

// ---- layouts, vertex inputs, output states (interned) ----

struct Layout
{
	std::vector<std::pair<int, int>> fields; // (Vulkan format, offset)
	int stride = 0;
	int extra = 0;                            // 1: the "(1,)" morph-slot marker of the prototype (L[2])
	bool operator<(const Layout &o) const { return std::tie(fields, stride, extra) < std::tie(o.fields, o.stride, o.extra); }
};
static std::map<Layout, int> layout_ids;
static std::vector<Layout> layouts;
static int L_id(const Layout &l) { auto it = layout_ids.find(l); if (it != layout_ids.end()) return it->second; int id = int(layouts.size()); layouts.push_back(l); layout_ids.emplace(l, id); return id; }

struct VI
{
	std::vector<std::array<int, 4>> attrs; // location, binding, format, offset (sorted)
	std::vector<std::array<int, 3>> binds; // binding, stride, input rate (sorted)
	bool operator<(const VI &o) const { return std::tie(attrs, binds) < std::tie(o.attrs, o.binds); }
};
static std::map<VI, int> vi_ids;
static std::vector<VI> vis_;
static int VI_id(VI v)
{
	std::sort(v.attrs.begin(), v.attrs.end());
	std::sort(v.binds.begin(), v.binds.end());
	auto it = vi_ids.find(v); if (it != vi_ids.end()) return it->second;
	int id = int(vis_.size()); vis_.push_back(v); vi_ids.emplace(v, id); return id;
}

struct Out
{
	std::vector<int> fmts;
	int dep = 0, stn = 0;
	int dt = -1, dw = -1, dcmp = 3; // depth test, depth write, compare op (v4 rows; -1 = the old rule: on with a depth attachment)
	std::vector<std::vector<int>> blends; // (0, mask) or the 8 fields
	std::string topo;
};
static std::vector<Out> outs_;
static std::map<std::string, int> out_ids;

static const std::map<std::string, int> VK = {
	{"R32G32B32_FLOAT",106},{"R16G16_FLOAT",83},{"R16G16_SNORM",78},{"R8G8B8A8_UNORM",37},{"R8G8B8A8_UINT",41},{"R32_UINT",98},{"R32G32_FLOAT",103},
	{"R32G32B32A32_FLOAT",109},{"R32_FLOAT",100},{"R8G8B8A8_SNORM",38},{"R16G16B16A16_FLOAT",97},{"R16G16_UNORM",77},{"R16G16B16A16_SNORM",91},
	{"B8G8R8A8_UNORM",44},{"R10G10B10A2_UNORM",64},{"R16G16B16A16_UINT",95},{"R16G16_UINT",81},{"R8G8B8A8_UNORM_SRGB",43},{"R16G16B16A16_UNORM",90},
	{"R32G32_UINT",101},{"R32G32B32A32_UINT",107},{"R16_UINT",74},{"R8G8_UNORM",16},{"R16G16_SINT",82},{"R16G16B16A16_SINT",96} };
// what a shader input of each type can be fed from (Vulkan format -> base, components)
static const std::map<int, Type2> FT = {
	{106,{'f',3}},{83,{'f',2}},{78,{'f',2}},{37,{'f',4}},{41,{'u',4}},{98,{'u',1}},{103,{'f',2}},{109,{'f',4}},{100,{'f',1}},{38,{'f',4}},{97,{'f',4}},
	{77,{'f',2}},{91,{'f',4}},{44,{'f',4}},{64,{'f',4}},{95,{'u',4}},{81,{'u',2}},{43,{'f',4}},{90,{'f',4}},{101,{'u',2}},{107,{'u',4}},{74,{'u',1}},{16,{'f',2}},{82,{'i',2}},{96,{'i',4}} };
// false (one warning per format) for a format not in FT: such a field feeds no input
static bool ft(int fmt, Type2 &out)
{
	auto it = FT.find(fmt);
	if (it != FT.end()) { out = it->second; return true; }
	static std::set<int> warned;
	if (warned.insert(fmt).second) fprintf(stderr, "fozsynth derive: unknown format %d (treated as feeding no shader input)\n", fmt);
	return false;
}
// strict (dc2): float inputs from float/normalized formats, unsigned from unsigned, signed from signed
static bool feeds(int fmt, Type2 t) { Type2 b; return ft(fmt, b) && b.base == t.base && b.size >= t.size; }
// lenient (meshlay): integer inputs from either integer kind
static bool feeds_lenient(int fmt, Type2 t)
{
	Type2 b;
	if (!ft(fmt, b)) return false;
	if (b.base == 'f') return b.base == t.base && b.size >= t.size;
	return (b.base == t.base || ((b.base == 'u' || b.base == 'i') && (t.base == 'u' || t.base == 'i'))) && b.size >= t.size;
}

// ---- the derivation ----

static const char *RT_KEYS[] = { "S_MODE_FORWARD","S_MODE_DEPTH","S_MODE_DEFERRED","S_ENABLE_CLOAK","S_SHADER_QUALITY","S_TOOLS_ENABLED","S_GLOBAL_LIGHT","S_TINT_BY_FOW","S_ENABLE_WIND","S_REVERSE_DEPTH" };
static const char *PASSKEYS[] = { "S_MODE_FORWARD","S_MODE_DEPTH","S_MODE_DEFERRED","S_TRANSLUCENT","S_ADDITIVE_BLEND","S_MOD2X","S_ALPHA_TEST","S_ENABLE_CLOAK","S_REFRACT","S_MAXLUMINANCE_BLENDING","S_PREMULTIPLY","S_OVERLAY","S_SATURATE_COLOR_PRE_ALPHA_BLEND","S_OPAQUE" };

struct Binding { int file; int sid; int did; int sha; };
struct StaticInfo { Set all, base, rt; };
struct PairHash { size_t operator()(const std::pair<int, int> &k) const { return H2()(k); } };

struct Derive
{
	int quality;
	// shader tables
	std::vector<Binding> bindings;
	std::unordered_map<std::pair<int, int>, StaticInfo, PairHash> stat;              // (file, static)
	std::vector<std::pair<int, int>> stat_order;
	std::unordered_map<int, std::set<int>> keysof, dkeys, depthkeys;                 // file -> keys
	std::unordered_map<int, std::set<int>> name2path;                                // basename -> files
	std::map<std::pair<int, Set>, std::map<Set, std::vector<int>>> bybase;          // (file, base) -> rt -> statics
	std::unordered_map<std::tuple<int, int, int>, Dict, H3> dynv;                    // (file, static, dynamic)
	std::unordered_map<std::pair<int, int>, std::vector<std::pair<const Dict *, int>>, PairHash> dmods; // (file, static) -> (dyn, sha)
	std::unordered_map<std::tuple<int, int, int>, int, H3> vsin;                     // -> signature
	std::map<std::pair<int, int>, std::vector<int>> sigs;                           // (file, signature) -> semantics in order
	std::unordered_map<int, std::vector<std::pair<int, int>>> sha2c;                 // sha -> (file, static) in bindings order
	std::unordered_map<int, std::set<std::pair<int, int>>> vinfo;                    // vs sha -> (file, signature or -1)
	// materials
	std::unordered_map<int, std::map<int, std::pair<int, int>>> matprog;             // material -> program -> (vcs name, static)
	std::vector<int> matprog_order;
	std::unordered_map<int, std::set<int>> matfiles;                                 // material -> vs names
	// meshes
	struct Key3 { int r, m, b; bool operator==(const Key3 &o) const { return r == o.r && m == o.m && b == o.b; } };
	struct HK3 { size_t operator()(const Key3 &k) const { return H3()(std::make_tuple(k.r, k.m, k.b)); } };
	std::unordered_map<Key3, int, HK3> vbuf, vb_mx;                                  // -> layout id
	std::unordered_map<Key3, std::vector<std::pair<int, int>>, HK3> vsem;
	std::set<std::pair<int, int>> hasbi;
	struct Draw { int package, res, mesh, material; std::vector<int> buffers; int bone_weights, bones; bool morph, compressed; };
	std::vector<Draw> draws, draws_mx;
	std::vector<int> Ls;                                                             // fullstate mesh layouts, first-seen order
	std::map<int, int> allfreq;
	std::unordered_map<int, std::map<int, int>> freq;                                // vs name -> layout -> count
	std::unordered_map<int, std::map<int, std::map<int, int>>> groups;               // resource -> group -> index -> material
	std::unordered_map<int, std::set<int>> overrides;
	std::vector<std::vector<int>> particles;
	// conventions
	std::map<std::pair<int, int>, std::set<int>> OUT;                                // (family, pass keys) -> outputs
	std::map<int, std::set<int>> OUTF;
	std::map<std::pair<int, int>, std::set<int>> VONLY_OUT;                          // (vs family, vs pass keys) -> depth-only outputs
	static const int VONLY = -2;                                                     // Cand.p of a pipeline without a pixel shader
	std::map<std::pair<int, int>, std::set<int>> ENG, STRUCTS;                       // (family, input types) -> vertex inputs
	std::vector<std::array<int, 4>> set3;                                            // binding, type, count, stage flags

	std::set<int> RT, MESHKEYS, EXC, MODEFREE;
	int K_TOOLS, K_QUALITY, K_FWD, K_DEPTH, K_DEFERRED, S_TRANSLUCENT_, S_ALLOW_LIT_, K_BWC, K_MORPH, K_CNT, QUALITY;

	// ---------------- loading ----------------
	// false (reported) for a malformed row
	bool load(const std::vector<Section> &sections)
	{
		ZERO = S("0"); ONE = S("1");
		for (auto k : RT_KEYS) RT.insert(S(k));
		MESHKEYS = { S("D_BLEND_WEIGHT_COUNT"), S("D_MORPH"), S("D_COMPRESSED_NORMALS_AND_TANGENTS") };
		EXC = { S("D_NORMAL_MAP"), S("D_BAKE_GRASS") };
		MODEFREE = { S("S_MODE_FORWARD"), S("S_MODE_DEPTH") };
		K_TOOLS = S("S_TOOLS_ENABLED"); K_QUALITY = S("S_SHADER_QUALITY"); K_FWD = S("S_MODE_FORWARD"); K_DEPTH = S("S_MODE_DEPTH");
		K_DEFERRED = S("S_MODE_DEFERRED");
		S_TRANSLUCENT_ = S("S_TRANSLUCENT"); S_ALLOW_LIT_ = S("S_ALLOW_LIGHTING_ON_TRANSLUCENT");
		K_BWC = S("D_BLEND_WEIGHT_COUNT"); K_MORPH = S("D_MORPH"); K_CNT = S("D_COMPRESSED_NORMALS_AND_TANGENTS");
		QUALITY = S(std::to_string(quality));
		for (auto &s : sections)
		{
			for (auto &r : s.rows)
			{
				auto &f = r.f;
				auto bad = [&](const std::string &what) {
					std::string row;
					for (int x : f) row += (row.empty() ? "" : "\t") + T(x);
					fprintf(stderr, "fozsynth derive: export section %s, '%c' row: %s: %s\n", s.key.c_str(), r.table, what.c_str(), row.substr(0, 300).c_str());
					return false;
				};
				int n1 = 0, n2 = 0, n3 = 0; // numeric fields (combo ids, signatures)
				auto num = [&](size_t i, int &v) { return parse_id(T(f[i]), v); };
				if (s.kind == 'S')
				{
					if (r.table == 's' && f.size() >= 3 && is_digits(T(f[1])))
					{
						if (!num(1, n1)) return bad("bad combo id");
						int file = f[0], st = n1;
						StaticInfo si; si.all = settings(T(f[2]));
						for (int x : si.all) { (RT.count(key_of(x)) ? si.rt : si.base).push_back(x); keysof[file].insert(key_of(x)); }
						auto key = std::make_pair(file, st);
						if (!stat.count(key)) stat_order.push_back(key);
						stat[key] = si;
						name2path[S(basename_of(T(file)))].insert(file);
					}
					else if (r.table == 'b' && f.size() > 3 && is_digits(T(f[1])))
					{
						if (!num(1, n1) || !num(2, n2)) return bad("bad combo id");
						bindings.push_back({ f[0], n1, n2, f[3] });
					}
					else if (r.table == 'd' && f.size() >= 4 && is_digits(T(f[1])))
					{
						if (!num(1, n1) || !num(2, n2)) return bad("bad combo id");
						Dict d = dict_of(T(f[3]));
						for (auto &x : d) dkeys[f[0]].insert(x.first);
						dynv[std::make_tuple(f[0], n1, n2)] = std::move(d);
					}
					else if (r.table == 'i' && f.size() >= 4 && is_digits(T(f[1])))
					{
						if (!num(1, n1) || !num(2, n2) || !num(3, n3)) return bad("bad combo id or signature");
						vsin[std::make_tuple(f[0], n1, n2)] = n3;
					}
					else if (r.table == 'g' && f.size() >= 7 && is_digits(T(f[1])))
					{
						if (!num(1, n1) || !num(2, n2)) return bad("bad signature or element index");
						auto &v = sigs[{ f[0], n1 }];
						size_t e = size_t(n2);
						if (v.size() <= e) v.resize(e + 1, -1);
						v[e] = f[4];
					}
					else if (r.table == 'm' && f.size() >= 6 && !modules.count(f[0]))
					{
						Module m;
						m.entry = f[1];
						m.vin_text = f[2];
						// "location:type,...", "location.component:type,..." (outputs, pixel inputs), "set.binding.type.count,..."
						for (auto &x : split(T(f[2]), ",")) if (!x.empty()) { auto p = split(x, ":"); if (p.size() < 2) return bad("bad vertex input"); m.vin[atoi(p[0].c_str())] = type2(p[1]); }
						auto io = [](const std::string &text, std::map<std::pair<int, int>, Type2> &out) {
							for (auto &x : split(text, ",")) if (!x.empty())
							{
								auto p = split(x, ":");
								if (p.size() < 2) return false;
								auto lc = split(p[0], ".");
								if (lc.size() < 2) return false;
								out[{ atoi(lc[0].c_str()), atoi(lc[1].c_str()) }] = type2(p[1]);
							}
							return true;
						};
						if (!io(T(f[3]), m.vout) || !io(T(f[4]), m.fin)) return bad("bad stage interface");
						for (auto &x : split(T(f[5]), ",")) if (!x.empty())
						{
							auto p = split(x, ".");
							if (p.size() < 4) return bad("bad descriptor");
							m.desc.push_back({ atoi(p[0].c_str()), atoi(p[1].c_str()), atoi(p[2].c_str()), atoi(p[3].c_str()) });
						}
						for (auto &kv2 : m.vin) { if (kv2.second == Type2{ 'u', 1 }) m.u1.push_back(kv2.first); if (kv2.second == Type2{ 'f', 1 }) m.morph.insert(kv2.first); }
						m.file = s.kind == 'S' ? S(s.key) : -1;
						modules.emplace(f[0], std::move(m));
					}
				}
				else if (s.kind == 'M' && r.table == 'r' && f.size() >= 7 && is_digits(T(f[5])))
				{
					const std::string &prog = T(f[3]);
					if (prog == "vs" || prog == "ps")
					{
						if (!num(5, n1)) return bad("bad combo id");
						int m = S(replace_all(T(f[1]), ".vmat_c", ""));
						if (!matprog.count(m)) matprog_order.push_back(m);
						matprog[m][f[3]] = { f[4], n1 };
					}
				}
				if (s.kind == 'M' && r.table == 'r' && f.size() >= 7 && T(f[3]) == "vs") // fullstate: no static id check
					matfiles[S(replace_all(T(f[1]), ".vmat_c", ""))].insert(f[4]);
				if (s.kind == 'M') {}
				else if (s.kind == 'P')
				{
					if (r.table == 'r') particles.push_back(f);
					else if (r.table == 'o' && f.size() >= 5 && !T(f[4]).empty())
						overrides[S(T(f[3]) + "_c")].insert(S(replace_all(T(f[4]), ".vmat", "")));
				}
				else if (s.kind == 'G' || s.kind == 'H')
				{
					if (r.table == 'v' && f.size() >= 6)
					{
						// "semantic:index:format:offset,...": a buffer with a format the derivation does not know is
						// left out (as if no shader could read it), with one warning per format
						Layout L; std::vector<std::pair<int, int>> sem; bool bi = false, unknown = false;
						for (auto &x : split(T(f[5]), ",")) if (!x.empty())
						{
							auto p = split(x, ":");
							if (p.size() < 4) return bad("bad vertex field");
							auto vk = VK.find(p[2]);
							if (vk == VK.end())
							{
								static std::set<std::string> warned;
								if (warned.insert(p[2]).second) fprintf(stderr, "fozsynth derive: unknown vertex format %s (buffers with it are left out)\n", p[2].c_str());
								unknown = true;
								break;
							}
							L.fields.push_back({ vk->second, atoi(p[3].c_str()) });
							sem.push_back({ S(p[0]), atoi(p[1].c_str()) });
							if (p[0] == "BLENDINDICES") bi = true;
						}
						if (unknown) continue;
						L.stride = atoi(T(f[4]).c_str());
						int id = L_id(L);
						Key3 k{ f[1], f[2], f[3] };
						vbuf[k] = id; vsem[k] = sem;
						if (bi) hasbi.insert({ f[1], f[2] });
						if (s.kind == 'G') { vb_mx[k] = id; if (std::find(Ls.begin(), Ls.end(), id) == Ls.end()) Ls.push_back(id); }
					}
					else if (r.table == 'c' && f.size() >= 10)
					{
						Draw d{ f[0], f[1], f[2], f[3], {}, atoi(T(f[5]).c_str()), atoi(T(f[9]).c_str()), T(f[6]) == "True", T(f[7]) == "True" };
						for (auto &b : split(T(f[4]), ",")) if (!b.empty()) d.buffers.push_back(S(b));
						draws.push_back(d);
						if (s.kind == 'G') draws_mx.push_back(d);
					}
					else if (r.table == 'g' && f.size() >= 5)
						groups[f[1]][f[2]][atoi(T(f[3]).c_str())] = S(replace_all(T(f[4]), ".vmat", ""));
				}
			}
		}
		for (auto &key : stat_order)
		{
			auto &si = stat[key];
			bybase[{ key.first, si.base }][si.rt].push_back(key.second);
			bool depth = false;
			for (int x : si.all) if (key_of(x) == K_DEPTH) depth = true;
			if (depth) for (int x : si.all) depthkeys[key.first].insert(key_of(x));
		}
		for (auto &b : bindings)
		{
			auto it = dynv.find(std::make_tuple(b.file, b.sid, b.did));
			static const Dict empty;
			dmods[{ b.file, b.sid }].push_back({ it == dynv.end() ? &empty : &it->second, b.sha });
			sha2c[b.sha].push_back({ b.file, b.sid });
			if (ends_with(T(b.file), "_vs.vcs"))
			{
				auto s = vsin.find(std::make_tuple(b.file, b.sid, b.did));
				vinfo[b.sha].insert({ b.file, s == vsin.end() ? -1 : s->second });
			}
		}
		// fullstate: layout frequencies of the pak01 draw calls, overall and per vertex shader file
		for (auto &d : draws_mx)
		{
			if (d.buffers.empty()) continue;
			auto it = vb_mx.find(Key3{ d.res, d.mesh, d.buffers[0] });
			if (it == vb_mx.end()) continue;
			allfreq[it->second]++;
			auto mf = matfiles.find(S(replace_all(T(d.material), ".vmat", "")));
			if (mf != matfiles.end()) for (int f : mf->second) freq[f][it->second]++;
		}
		return true;
	}

	bool load_conventions(const char *path)
	{
		FILE *f = fopen(path, "r");
		if (!f) { fprintf(stderr, "fozsynth derive: cannot read %s\n", path); return false; }
		char buf[1 << 16];
		size_t line_no = 0;
		while (fgets(buf, sizeof(buf), f))
		{
			line_no++;
			std::string line(buf);
			while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) line.pop_back();
			// "q<N>:" in front of a line: it applies only at shader quality N or higher (the rows learned from the
			// quality-1 answer keys; docs/shader-cache.md, "Shader quality levels")
			if (line.size() > 3 && line[0] == 'q' && isdigit((unsigned char)line[1]))
			{
				size_t colon = line.find(':');
				if (colon != std::string::npos && colon > 1)
				{
					if (quality < atoi(line.c_str() + 1)) continue;
					line = line.substr(colon + 1);
				}
			}
			if (line.empty() || line[0] == '#') continue;
			auto c = split(line, "\t");
			auto bad = [&](const char *what) {
				fprintf(stderr, "fozsynth derive: %s:%zu: %s: %s\n", path, line_no, what, line.substr(0, 300).c_str());
				fclose(f);
				return false;
			};
			// "location.binding.format.offset,...|binding.stride.rate,..."
			auto parse_vi = [&](const std::string &t, int &id) {
				VI v; auto halves = split(t, "|");
				if (halves.size() < 2) return false;
				for (auto &a : split(halves[0], ",")) if (!a.empty()) { auto p = split(a, "."); if (p.size() < 4) return false; v.attrs.push_back({ atoi(p[0].c_str()), atoi(p[1].c_str()), atoi(p[2].c_str()), atoi(p[3].c_str()) }); }
				for (auto &b : split(halves[1], ",")) if (!b.empty()) { auto p = split(b, "."); if (p.size() < 3) return false; v.binds.push_back({ atoi(p[0].c_str()), atoi(p[1].c_str()), atoi(p[2].c_str()) }); }
				id = VI_id(v);
				return true;
			};
			if ((c[0] == "out" || c[0] == "vonly") && c.size() >= 4)
			{
				auto it = out_ids.find(c[3]);
				int id;
				if (it != out_ids.end()) id = it->second;
				else
				{
					// "formats|depth|stencil|blend;blend...|topology[|test,write,compare]", a blend "0,mask" or 8 fields
					Out o; auto p = split(c[3], "|");
					if (p.size() < 5) return bad("bad output state");
					for (auto &x : split(p[0], ",")) if (!x.empty()) o.fmts.push_back(atoi(x.c_str()));
					o.dep = atoi(p[1].c_str()); o.stn = atoi(p[2].c_str());
					for (auto &b : split(p[3], ";")) if (!b.empty())
					{
						std::vector<int> v; for (auto &x : split(b, ",")) v.push_back(atoi(x.c_str()));
						if (v.size() < (v[0] == 0 ? 2u : 8u)) return bad("bad blend state");
						o.blends.push_back(v);
					}
					o.topo = p[4];
					if (p.size() > 5) { auto d = split(p[5], ","); if (d.size() >= 3) { o.dt = atoi(d[0].c_str()); o.dw = atoi(d[1].c_str()); o.dcmp = atoi(d[2].c_str()); } }
					id = int(outs_.size()); outs_.push_back(o); out_ids[c[3]] = id;
				}
				if (c[0] == "vonly") { VONLY_OUT[{ S(c[1]), S(c[2]) }].insert(id); continue; }
				OUT[{ S(c[1]), S(c[2]) }].insert(id);
				OUTF[S(c[1])].insert(id);
			}
			else if ((c[0] == "eng" || c[0] == "struct") && c.size() >= 4)
			{
				int id;
				if (!parse_vi(c[3], id)) return bad("bad vertex input state");
				(c[0] == "eng" ? ENG : STRUCTS)[{ S(c[1]), S(c[2]) }].insert(id);
			}
			else if (c[0] == "set3" && c.size() >= 5)
				set3.push_back({ atoi(c[1].c_str()), atoi(c[2].c_str()), atoi(c[3].c_str()), atoi(c[4].c_str()) });
		}
		fclose(f);
		if (OUT.empty() || set3.empty()) { fprintf(stderr, "fozsynth derive: %s holds no output states or no set 3\n", path); return false; }
		return true;
	}

	const Module *mod(int sha) const { auto it = modules.find(sha); return it == modules.end() ? nullptr : &it->second; }

	// ---------------- dc2 ----------------
	bool rt_ok(const Set &rt, int f)
	{
		Dict d; for (int x : rt) { int k, v; kv(x, k, v); d.push_back({ k, v }); }
		std::sort(d.begin(), d.end());
		if (get(d, K_TOOLS, ZERO) != ZERO) return false;
		auto &ks = keysof[f];
		invoker_rules::Combo c;
		c.file_has_quality = ks.count(K_QUALITY) > 0;
		c.quality_is_want = get(d, K_QUALITY, ZERO) == QUALITY;
		c.quality_is_zero = get(d, K_QUALITY, ZERO) == ZERO;
		c.file_has_fwd = ks.count(K_FWD) > 0; c.file_has_depth = ks.count(K_DEPTH) > 0;
		c.fwd = get(d, K_FWD, ZERO) != ZERO; c.depth = get(d, K_DEPTH, ZERO) != ZERO; c.deferred = get(d, K_DEFERRED, ZERO) != ZERO;
		return invoker_rules::pass_ok(c, QUALITY == ZERO);
	}
	bool mode_ok(const Set &vrt, const Set &prt)
	{
		std::set<int> v, p;
		for (int x : vrt) if (MODEFREE.count(key_of(x))) v.insert(key_of(x));
		for (int x : prt) if (MODEFREE.count(key_of(x))) p.insert(key_of(x));
		return v == p || (p == std::set<int>{ K_DEPTH } && v == std::set<int>{ K_FWD });
	}
	std::vector<Set> bases_for(int f, const Set &b)
	{
		std::vector<Set> out{ b };
		if (contains(b, S_TRANSLUCENT_) && keysof[f].count(S_ALLOW_LIT_)) { Set x = b; x.push_back(S_ALLOW_LIT_); out.push_back(make_set(x)); }
		auto dk = depthkeys.find(f);
		if (dk != depthkeys.end())
		{
			Set pj; for (int x : b) if (dk->second.count(key_of(x))) pj.push_back(x);
			if (pj != b) out.push_back(pj);
		}
		return out;
	}
	std::map<std::pair<int, Dict>, std::vector<std::pair<int, int>>> pair_cache;
	const std::vector<std::pair<int, int>> &pairs(int m, const Dict &mesh)
	{
		auto ck = std::make_pair(m, mesh);
		auto cit = pair_cache.find(ck);
		if (cit != pair_cache.end()) return cit->second;
		std::set<std::pair<int, int>> out;
		auto pm = matprog.find(m);
		if (pm != matprog.end() && pm->second.count(S("vs")) && pm->second.count(S("ps")))
		{
			auto vsp = pm->second[S("vs")], psp = pm->second[S("ps")];
			for (int vfile : name2path[vsp.first])
			{
				auto vst = stat.find({ vfile, vsp.second });
				if (vst == stat.end()) continue;
				for (int pfile : name2path[psp.first])
				{
					auto pst = stat.find({ pfile, psp.second });
					if (pst == stat.end()) continue;
					const Set &vb = vst->second.base, &pb = pst->second.base;
					std::set<int> sh2, dsh, mk;
					for (int k : keysof[vfile]) if (keysof[pfile].count(k) && RT.count(k) && !MODEFREE.count(k)) sh2.insert(k);
					for (int k : dkeys[vfile]) if (dkeys[pfile].count(k) && !EXC.count(k)) dsh.insert(k);
					for (int k : dkeys[vfile]) if (MESHKEYS.count(k)) mk.insert(k);
					std::map<Set, std::vector<int>> PB;
					for (auto &pb2 : bases_for(pfile, pb))
					{
						auto bb = bybase.find({ pfile, pb2 });
						if (bb == bybase.end()) continue;
						for (auto &e : bb->second)
						{
							if (pb2 != pb && !contains(pb2, S_ALLOW_LIT_))
							{
								bool depth = false; for (int x : e.first) if (key_of(x) == K_DEPTH) depth = true;
								if (!depth) continue;
							}
							auto &l = PB[e.first]; l.insert(l.end(), e.second.begin(), e.second.end());
						}
					}
					auto vbb = bybase.find({ vfile, vb });
					if (vbb == bybase.end()) continue;
					for (auto &ve : vbb->second)
					{
						const Set &vrt = ve.first;
						if (!rt_ok(vrt, vfile)) continue;
						Set vsh; for (int x : vrt) if (sh2.count(key_of(x))) vsh.push_back(x);
						for (auto &pe : PB)
						{
							const Set &prt = pe.first;
							if (!rt_ok(prt, pfile)) continue;
							Set psh; for (int x : prt) if (sh2.count(key_of(x))) psh.push_back(x);
							if (vsh != psh) continue;
							if (!mode_ok(vrt, prt)) continue;
							for (int vs_ : ve.second)
							{
								std::vector<std::pair<std::vector<int>, int>> V;
								for (auto &dm : dmods[{ vfile, vs_ }])
								{
									bool ok = true;
									for (int k : mk) if (get(*dm.first, k, ZERO) != get(mesh, k, ZERO)) { ok = false; break; }
									if (!ok) continue;
									std::vector<int> sig; for (int k : dsh) sig.push_back(get(*dm.first, k, ZERO));
									V.push_back({ sig, dm.second });
								}
								if (V.empty()) continue;
								for (int ps_ : pe.second)
								{
									std::unordered_map<std::vector<int>, std::vector<int>, HV> P;
									for (auto &dm : dmods[{ pfile, ps_ }])
									{
										std::vector<int> sig; for (int k : dsh) sig.push_back(get(*dm.first, k, ZERO));
										P[sig].push_back(dm.second);
									}
									for (auto &v : V)
									{
										auto pit = P.find(v.first);
										if (pit != P.end()) for (int b : pit->second) out.insert({ v.second, b });
									}
								}
							}
						}
					}
				}
			}
		}
		return pair_cache[ck] = std::vector<std::pair<int, int>>(out.begin(), out.end());
	}
	std::set<int> alternatives(int res, int m)
	{
		std::set<int> out{ m };
		auto ov = overrides.find(res);
		if (ov != overrides.end()) out.insert(ov->second.begin(), ov->second.end());
		auto G = groups.find(res);
		if (G == groups.end()) return out;
		for (auto &g : G->second)
			for (auto &kx : g.second)
				if (kx.second == m)
					for (auto &h : G->second) { auto at = h.second.find(kx.first); if (at != h.second.end()) out.insert(at->second); }
		return out;
	}
	// the layout as stored, and with float2 texcoords re-encoded to 16 bits (fields after them 4 bytes back)
	std::vector<Layout> variants(const Layout &L)
	{
		std::vector<Layout> out{ L };
		std::vector<int> packed; for (auto &f : L.fields) if (f.first == 103) packed.push_back(f.second);
		if (!packed.empty())
			for (int fmt : { 83, 78 })
			{
				Layout n; n.stride = L.stride - 4 * int(packed.size()); n.extra = L.extra;
				for (auto &f : L.fields)
				{
					int before = 0; for (int p : packed) if (p < f.second) before++;
					n.fields.push_back({ f.first == 103 ? fmt : f.first, f.second - 4 * before });
				}
				out.push_back(n);
			}
		// A mesh stored with 16-bit texcoords is drawn with either 16-bit encoding (78 or 83; captures
		// show both for the same hero layouts).
		if (std::any_of(L.fields.begin(), L.fields.end(), [](const std::pair<int, int> &f) { return f.first == 78 || f.first == 83; }))
		{
			Layout x = L;
			for (auto &f : x.fields) { if (f.first == 78) f.first = 83; else if (f.first == 83) f.first = 78; }
			out.push_back(x);
		}
		return out;
	}
	bool fits(int v, const Layout &L)
	{
		const Module *m = mod(v);
		if (!m) return false;
		int nf = m->u1.empty() ? int(L.fields.size()) : m->u1.back();
		if (nf > int(L.fields.size())) return false;
		for (auto &it : m->vin)
		{
			int l = it.first;
			if (l < nf && !m->morph.count(l) && !feeds(L.fields[l].first, it.second)) return false;
		}
		return true;
	}
	int nfields(int v) { const Module *m = mod(v); return m && !m->u1.empty() ? m->u1.back() : -1; }
	Layout truncate(const Layout &V, int nf, int extra) { Layout o = V; if (nf >= 0 && nf < int(o.fields.size())) o.fields.resize(nf); o.extra = extra; return o; }

	std::set<std::tuple<int, int, int>> triples;  // (vs, ps, layout id)
	void dc2_triples()
	{
		std::set<std::tuple<int, int, int, int>> seen; // material, mesh options id, layout id (LL)
		std::map<Dict, int> mesh_ids;
		int multiblend = S("multiblend"), vsn = S("vs");
		std::map<std::string, int> SEMORDER = { {"POSITION",0},{"TEXCOORD",1},{"NORMAL",2},{"TANGENT",3},{"BLENDINDICES",4},{"BLENDWEIGHT",5},{"BLENDWEIGHTS",5},{"COLOR",6} };
		for (auto &r : draws)
		{
			int m = S(replace_all(T(r.material), ".vmat", ""));
			if (r.buffers.empty()) continue;
			auto vb = vbuf.find(Key3{ r.res, r.mesh, r.buffers[0] });
			if (vb == vbuf.end()) continue;
			Layout L = layouts[vb->second];
			auto pm = matprog.find(m);
			std::string vsname = pm != matprog.end() && pm->second.count(vsn) ? T(pm->second[vsn].first) : "";
			if (S(family_of_name(vsname)) == multiblend)
			{
				auto &sem = vsem[Key3{ r.res, r.mesh, r.buffers[0] }];
				std::vector<int> idx(L.fields.size());
				for (size_t i = 0; i < idx.size(); i++) idx[i] = int(i);
				auto order = [&](int i) { auto o = SEMORDER.find(T(sem[i].first)); return std::make_pair(o == SEMORDER.end() ? 9 : o->second, sem[i].second); };
				std::stable_sort(idx.begin(), idx.end(), [&](int a, int b) { return order(a) < order(b); });
				Layout s2; s2.stride = L.stride;
				for (int i : idx) s2.fields.push_back(L.fields[i]);
				L = s2;
			}
			bool skinned = hasbi.count({ r.res, r.mesh }) > 0;
			std::vector<int> bws = skinned ? std::vector<int>{ 0, 1, 2, 3, 4 } : std::vector<int>{ 0 }; // BWALL=1
			std::vector<int> mos = r.morph ? std::vector<int>{ 1, 0 } : std::vector<int>{ 0 };     // MORPHOFF=1
			Layout LL = L; LL.extra = r.morph ? 1 : 0;
			int LLid = L_id(LL);
			auto alts = alternatives(r.res, m);
			auto vars = variants(L);
			for (int bw : bws)
				for (int mo : mos)
				{
					Dict mesh;
					if (bw) mesh.push_back({ K_BWC, S(std::to_string(bw)) });
					if (mo) mesh.push_back({ K_MORPH, ONE });
					if (r.compressed) mesh.push_back({ K_CNT, ONE });
					std::sort(mesh.begin(), mesh.end());
					int mid = mesh_ids.emplace(mesh, int(mesh_ids.size())).first->second;
					for (int m2 : alts)
					{
						if (!seen.insert(std::make_tuple(m2, mid, LLid, 0)).second) continue;
						for (auto &ab : pairs(m2, mesh))
						{
							if (!fits(ab.first, L)) continue;
							int nf = nfields(ab.first);
							for (auto &V : vars) triples.insert(std::make_tuple(ab.first, ab.second, L_id(truncate(V, nf, LL.extra))));
						}
					}
				}
		}
	}
	// skinall (NLAY=12, FAMS=hero,global_lit_simple)
	void skin_triples()
	{
		std::map<int, int> cnt; std::vector<int> order;
		for (auto &r : draws)
		{
			if (r.buffers.empty() || !hasbi.count({ r.res, r.mesh })) continue;
			auto vb = vbuf.find(Key3{ r.res, r.mesh, r.buffers[0] });
			if (vb == vbuf.end()) continue;
			Layout L = layouts[vb->second]; L.extra = r.morph ? 1 : 0;
			int id = L_id(L);
			if (!cnt.count(id)) order.push_back(id);
			cnt[id]++;
		}
		std::stable_sort(order.begin(), order.end(), [&](int a, int b) { return cnt[a] > cnt[b]; });
		if (order.size() > 12) order.resize(12);
		std::set<int> fams = { S("hero"), S("global_lit_simple") };
		int vsn = S("vs"), psn = S("ps");
		for (int m : matprog_order)
		{
			auto &pr = matprog[m];
			if (!pr.count(vsn) || !pr.count(psn) || !fams.count(S(family_of_name(T(pr[vsn].first))))) continue;
			for (int bw = 1; bw <= 4; bw++)
			{
				Dict mesh = { { K_BWC, S(std::to_string(bw)) }, { K_CNT, ONE } };
				std::sort(mesh.begin(), mesh.end());
				for (auto &ab : pairs(m, mesh))
					for (int lid : order)
					{
						Layout L2 = layouts[lid]; int extra = L2.extra; L2.extra = 0;
						if (!fits(ab.first, L2)) continue;
						int nf = nfields(ab.first);
						for (auto &V : variants(L2)) triples.insert(std::make_tuple(ab.first, ab.second, L_id(truncate(V, nf, extra))));
					}
			}
		}
	}
	// layouts: every draw call's layout as stored and repacked, with the morph marker
	std::vector<int> LAYS;
	void all_layouts()
	{
		std::set<int> s;
		for (auto &r : draws)
		{
			if (r.buffers.empty()) continue;
			auto vb = vbuf.find(Key3{ r.res, r.mesh, r.buffers[0] });
			if (vb == vbuf.end()) continue;
			for (auto &V : variants(layouts[vb->second])) { Layout x = V; x.extra = r.morph ? 1 : 0; s.insert(L_id(x)); }
		}
		LAYS.assign(s.begin(), s.end());
	}

	// ---------------- ppair ----------------
	std::set<std::pair<int, int>> ppairs;
	void particle_pairs()
	{
		// spritecard statics as dicts, their modules
		std::map<int, std::vector<std::pair<int, Dict>>> pstat; // file -> (static, settings) in order
		std::map<int, std::set<int>> pkeys;
		std::map<std::pair<int, int>, std::set<int>> mods;
		for (auto &key : stat_order)
		{
			if (T(key.first).find("spritecard") == std::string::npos) continue;
			Dict d; std::map<int, int> m;
			for (int x : stat[key].all) { int k, v; kv(x, k, v); m[k] = v; }
			d.assign(m.begin(), m.end());
			auto &pk = pkeys[key.first];
			for (auto &x : d) pk.insert(x.first);
			pstat[key.first].push_back({ key.second, d });
		}
		for (auto &b : bindings) if (T(b.file).find("spritecard") != std::string::npos) mods[{ b.file, b.sid }].insert(b.sha);
		static const std::map<std::string, std::string> ORIENT = {
			{"PARTICLE_ORIENTATION_SCREEN_ALIGNED","0"},{"PARTICLE_ORIENTATION_SCREEN_Z_ALIGNED","1"},{"PARTICLE_ORIENTATION_WORLD_Z_ALIGNED","2"},
			{"PARTICLE_ORIENTATION_ALIGN_TO_PARTICLE_NORMAL","3"},{"PARTICLE_ORIENTATION_SCREENALIGN_TO_PARTICLE_NORMAL","4"},{"PARTICLE_ORIENTATION_FULL_3AXIS_ROTATION","5"} };
		std::set<std::map<std::string, std::string>> bases;
		for (auto &r : particles)
		{
			auto col = [&](size_t i) -> std::string { return i < r.size() ? T(r[i]) : std::string(); };
			std::string cls = col(3);
			if (cls != "C_OP_RenderSprites" && cls != "C_OP_RenderTrails" && cls != "C_OP_RenderRopes") continue;
			// columns: 4 m_bBlendFramesSeq0, 5 m_bSaturateColorPreAlphaBlend, 6 m_bMaxLuminanceBlendingSequence0,
			// 7 m_nHSVShiftControlPoint, 8 m_bRefract, 9 m_bRefractSolid, 10 m_nRefractBlurRadius, 11 m_nOutputBlendMode,
			// 12 m_nOrientationType, 13 m_bFogParticles, 14 m_bAnimateInFPS, 15 m_bTintByFOW, 16 m_bTintByGlobalLight, 17 textures_nested
			auto b01 = [](bool x) { return std::string(x ? "1" : "0"); };
			bool refract = col(8) == "true";
			std::map<std::string, std::string> b;
			b["S_BLENDFRAMES_SEQ0"] = b01(col(4) != "false");
			b["S_SATURATE_COLOR_PRE_ALPHA_BLEND"] = b01(col(5) != "false");
			b["S_DRAW_AS_TRAIL"] = b01(cls == "C_OP_RenderTrails");
			b["S_MAXLUMINANCE_BLENDING"] = b01(col(6) == "true");
			b["S_HSV_SHIFT"] = b01((col(7).empty() ? "-1" : col(7)) != "-1");
			b["S_REFRACT"] = b01(refract);
			b["S_REFRACT_SOLID"] = b01(col(9) == "true");
			b["S_REFRACT_BLUR"] = b01(refract && (col(10).empty() ? "0" : col(10)) != "0");
			b["S_MOD2X"] = b01(col(11).find("MOD2X") != std::string::npos);
			int nested = col(17).empty() ? 0 : atoi(col(17).c_str());
			b["S_TEXTURE_LAYERS"] = std::to_string(std::max(0, nested - 1));
			auto o = ORIENT.find(col(12));
			b["S_PARTICLE_ORIENTATION"] = o == ORIENT.end() ? "0" : o->second;
			for (auto k : { "S_TOOLS_ENABLED","S_MODE_TOOLS_WIREFRAME","S_ADDRESS_V_CLAMP","S_MODE_DEPTH","S_HAS_NO_NORMAL_FOR_LIGHTING","S_OPAQUE","S_REVERSE_DEPTH" }) b[k] = "0";
			b["S_TINT_BY_FOW"] = b01(col(15) == "true");
			b["S_GLOBAL_LIGHT"] = b01(col(16) == "true");
			b["S_FOG_PARTICLES"] = b01(col(13) == "true");
			b["S_ANIMATE_IN_FPS"] = b01(col(14) == "true");
			b["S_SHADER_QUALITY"] = T(QUALITY);
			if (cls == "C_OP_RenderTrails" && col(12).empty())
				for (auto t : { "0", "2", "3", "4" }) { auto b2 = b; b2["S_PARTICLE_ORIENTATION"] = t; bases.insert(b2); } // TRAILO
			bases.insert(b);
		}
		// NEIGH: every base with one of these settings changed
		const std::vector<std::pair<std::string, std::string>> NEIGH = { {"S_SATURATE_COLOR_PRE_ALPHA_BLEND","01"},{"S_TEXTURE_LAYERS","012"},
			{"S_FOG_PARTICLES","01"},{"S_MOD2X","01"},{"S_REFRACT","01"},{"S_PARTICLE_ORIENTATION","012345"} };
		std::set<std::map<std::string, std::string>> nb;
		for (auto &b : bases)
			for (auto &k : NEIGH)
				for (char c : k.second)
				{
					std::string val(1, c);
					auto it = b.find(k.first);
					if ((it == b.end() ? "0" : it->second) != val) { auto d2 = b; d2[k.first] = val; nb.insert(d2); }
				}
		bases.insert(nb.begin(), nb.end());
		std::vector<int> vsf;
		for (auto &fs : pstat) if (starts_with(T(fs.first), "dota/") && ends_with(T(fs.first), "_vs.vcs")) vsf.push_back(fs.first);
		std::set<std::pair<std::pair<int, int>, std::pair<int, int>>> spairs;
		// matches(f, base) depends only on the base's settings f has: cached by that projection
		std::map<std::pair<int, std::vector<std::pair<int, int>>>, std::vector<int>> mcache;
		auto matches = [&](int f, const std::map<std::string, std::string> &base) -> const std::vector<int> & {
			std::vector<std::pair<int, int>> proj;
			for (auto &kvp : base) { int k = S(kvp.first); if (pkeys[f].count(k)) proj.push_back({ k, S(kvp.second) }); }
			auto key = std::make_pair(f, proj);
			auto it = mcache.find(key);
			if (it != mcache.end()) return it->second;
			std::vector<int> out;
			for (auto &st : pstat[f])
			{
				bool ok = true;
				for (auto &p : proj) if (get(st.second, p.first, ZERO) != p.second) { ok = false; break; }
				if (ok) out.push_back(st.first);
			}
			return mcache[key] = out;
		};
		for (auto &base : bases)
			for (int vf : vsf)
			{
				int pf = S(replace_all(T(vf), "_vs.vcs", "_ps.vcs"));
				if (!pkeys.count(pf)) continue;
				std::vector<int> sh; for (int k : pkeys[vf]) if (pkeys[pf].count(k)) sh.push_back(k);
				std::sort(sh.begin(), sh.end(), [](int a, int b) { return T(a) < T(b); });
				const auto &V = matches(vf, base);
				const auto &Pp = matches(pf, base);
				std::map<int, const Dict *> pdict, vdict;
				for (auto &st : pstat[pf]) pdict[st.first] = &st.second;
				for (auto &st : pstat[vf]) vdict[st.first] = &st.second;
				std::map<std::vector<int>, std::vector<int>> g;
				for (int s : Pp) { std::vector<int> sig; for (int k : sh) sig.push_back(get(*pdict[s], k, ZERO)); g[sig].push_back(s); }
				auto fb = base.find("S_FOG_PARTICLES");
				if (fb != base.end() && fb->second != "0")
				{
					auto b0 = base; b0["S_FOG_PARTICLES"] = "0";
					for (int s : matches(pf, b0)) { std::vector<int> sig; for (int k : sh) sig.push_back(get(*pdict[s], k, ZERO)); auto &v = g[sig]; if (std::find(v.begin(), v.end(), s) == v.end()) v.push_back(s); }
				}
				// fog is applied in the vertex stage: a vertex combo with S_FOG_PARTICLES also pairs with the pixel
				// combo without it (every disagreement in the answer keys is vs=1, ps=0; FINDINGS 2026-11-24)
				int fog_at = -1;
				for (size_t i = 0; i < sh.size(); i++) if (sh[i] == S("S_FOG_PARTICLES")) fog_at = int(i);
				for (int s : V)
				{
					std::vector<int> sig; for (int k : sh) sig.push_back(get(*vdict[s], k, ZERO));
					auto it = g.find(sig);
					if (it != g.end()) for (int t : it->second) spairs.insert({ { vf, s }, { pf, t } });
					if (fog_at >= 0 && sig[fog_at] != ZERO)
					{
						sig[fog_at] = ZERO;
						auto it2 = g.find(sig);
						if (it2 != g.end()) for (int t : it2->second) spairs.insert({ { vf, s }, { pf, t } });
					}
				}
			}
		for (auto &sp : spairs)
			for (int a : mods[sp.first]) for (int b : mods[sp.second]) ppairs.insert({ a, b });
		fprintf(stderr, "invoker: particle bases %zu, static pairs %zu, module pairs %zu\n", bases.size(), spairs.size(), ppairs.size());
	}

	// ---------------- opair ----------------
	std::set<std::pair<int, int>> opairs;
	void other_pairs()
	{
		std::set<int> SKIP = { S("hero"), S("global_lit_simple"), S("spritecard") };
		if (invoker_rules::skip_multiblend_in_other_pairs(QUALITY == ZERO)) SKIP.insert(S("multiblend"));
		std::vector<std::pair<int, int>> FIX = { { K_TOOLS, ZERO }, { S("S_MODE_TOOLS_WIREFRAME"), ZERO }, { K_QUALITY, QUALITY } };
		std::unordered_map<std::pair<int, int>, Dict, PairHash> sdict;
		std::unordered_map<int, std::set<int>> skeys;
		for (auto &key : stat_order)
		{
			std::map<int, int> m; for (int x : stat[key].all) { int k, v; kv(x, k, v); m[k] = v; }
			Dict d(m.begin(), m.end());
			for (auto &x : d) skeys[key.first].insert(x.first);
			sdict[key] = d;
		}
		struct Combo { const Dict *st, *dy; int sha; };
		std::map<int, std::vector<Combo>> combos; std::vector<int> order;
		static const Dict empty;
		for (auto &b : bindings)
		{
			auto s = sdict.find({ b.file, b.sid });
			auto d = dynv.find(std::make_tuple(b.file, b.sid, b.did));
			if (!combos.count(b.file)) order.push_back(b.file);
			combos[b.file].push_back({ s == sdict.end() ? &empty : &s->second, d == dynv.end() ? &empty : &d->second, b.sha });
		}
		auto ok = [&](const Dict &st, int file) {
			for (auto &f : FIX)
			{
				bool present = std::binary_search(st.begin(), st.end(), std::make_pair(f.first, INT32_MIN), [](const std::pair<int, int> &a, const std::pair<int, int> &b) { return a.first < b.first; });
				if (!invoker_rules::fixed_ok(present, skeys[file].count(f.first) > 0, f.second == ZERO, get(st, f.first, ZERO) == f.second)) return false;
			}
			return true;
		};
		for (int vf : order)
		{
			const std::string &vn = T(vf);
			if (!ends_with(vn, "_vs.vcs") || SKIP.count(S(family(vn)))) continue;
			int pf = S(vn.substr(0, vn.size() - 7) + "_ps.vcs");
			if (!combos.count(pf)) continue;
			std::vector<int> ss, ds;
			// Options the two stages may disagree on (seen in captures of engine-drawn families such as
			// cables and crystal): the pass keys (a vertex shader without S_MODE_FORWARD drawn with a
			// forward pixel shader) and normal mapping.
			auto free_key = [&](int k) { const std::string &n = T(k); return n.rfind("S_MODE_", 0) == 0 || n == "S_NORMAL_MAP" || n == "D_NORMAL_MAP" || n == "D_BAKE_GRASS"; }; // D_BAKE_GRASS: the game pairs vs 1 with ps 2 (v4c)
			for (int k : skeys[vf]) if (skeys[pf].count(k) && !free_key(k)) ss.push_back(k);
			for (int k : dkeys[vf]) if (dkeys[pf].count(k) && !free_key(k)) ds.push_back(k);
			std::sort(ss.begin(), ss.end(), [](int a, int b) { return T(a) < T(b); });
			std::sort(ds.begin(), ds.end(), [](int a, int b) { return T(a) < T(b); });
			auto sig = [&](const Combo &c) { std::vector<int> v; for (int k : ss) v.push_back(get(*c.st, k, ZERO)); v.push_back(-1); for (int k : ds) v.push_back(get(*c.dy, k, ZERO)); return v; };
			std::map<std::vector<int>, std::set<int>> g;
			for (auto &c : combos[pf]) if (ok(*c.st, pf)) g[sig(c)].insert(c.sha);
			for (auto &c : combos[vf])
			{
				if (!ok(*c.st, vf)) continue;
				auto it = g.find(sig(c));
				if (it != g.end()) for (int b : it->second) opairs.insert({ c.sha, b });
			}
		}
		fprintf(stderr, "invoker: other pairs %zu\n", opairs.size());
	}

	// ---------------- build2 / fullset ----------------
	bool iface_ok(int v, int p)
	{
		const Module *a = mod(v), *b = mod(p);
		if (!a || !b) return false;
		for (auto &x : b->fin) { auto it = a->vout.find(x.first); if (it == a->vout.end() || !(it->second == x.second)) return false; }
		return true;
	}
	// a pixel shader's family and the pass settings its static combo sets (the key of the `out` rows)
	std::pair<std::string, std::string> pass_key(int f)
	{
		std::string fam_ = "?", pk;
		auto cs = sha2c.find(f);
		if (cs != sha2c.end() && !cs->second.empty())
		{
			auto key = cs->second[0];
			fam_ = family(T(key.first));
			Dict d; std::map<int, int> m; for (int x : stat[key].all) { int k, v; kv(x, k, v); m[k] = v; }
			d.assign(m.begin(), m.end());
			for (auto k : PASSKEYS) if (get(d, S(k), ZERO) != ZERO) { if (!pk.empty()) pk += ","; pk += k; }
		}
		return { fam_, pk };
	}
	std::unordered_map<int, std::vector<int>> outs_cache;
	const std::vector<int> &outs(int f)
	{
		auto c = outs_cache.find(f);
		if (c != outs_cache.end()) return c->second;
		auto key = pass_key(f);
		int fam_ = S(key.first); std::string pk = key.second;
		std::vector<int> out;
		auto o = OUT.find({ fam_, S(pk) });
		if (o != OUT.end()) out.assign(o->second.begin(), o->second.end());
		else { auto of = OUTF.find(fam_); if (of != OUTF.end()) out.assign(of->second.begin(), of->second.end()); }
		return outs_cache[f] = out;
	}
	// fullset.vi_mesh: the mesh fields before the instance index, then instance and morph streams
	int vi_mesh(int v, const Layout &L)
	{
		const Module *m = mod(v);
		static const Module none;
		if (!m) m = &none;
		int nf = m->u1.empty() ? int(L.fields.size()) : m->u1.back();
		VI x;
		for (int i = 0; i < nf && i < int(L.fields.size()); i++) x.attrs.push_back({ i, 0, L.fields[i].first, L.fields[i].second });
		x.attrs.push_back({ nf, 1, 98, 0 });
		x.binds = { { 0, L.stride, 0 }, { 1, 4, 1 } };
		int nb = L.extra ? 4 : 3;
		for (int l : m->morph) { x.attrs.push_back({ l, 2, 100, 0 }); x.binds.push_back({ 2, 4, 0 }); nb = 4; }
		if (nb == 4 && x.binds.size() == 2) x.binds.push_back({ 2, 0, 0 });
		for (int b = int(x.binds.size()); b < nb; b++) x.binds.push_back({ b, 0, 1 });
		return VI_id(x);
	}
	bool mesh_reader(int v)
	{
		auto ss = vinfo_sorted(v);
		if (ss.empty()) return false;
		auto sg = sigs.find(ss[0]);
		if (sg == sigs.end()) return false;
		int itu = S("InstanceTransformUv");
		for (int s : sg->second) if (s == itu) return true;
		return false;
	}
	// sorted(vinfo[v]) in Python order (by file path text, then signature)
	std::vector<std::pair<int, int>> vinfo_sorted(int v)
	{
		std::vector<std::pair<int, int>> ss;
		auto vi = vinfo.find(v);
		if (vi != vinfo.end()) ss.assign(vi->second.begin(), vi->second.end());
		std::sort(ss.begin(), ss.end(), [](const std::pair<int, int> &a, const std::pair<int, int> &b) { return T(a.first) != T(b.first) ? T(a.first) < T(b.first) : a.second < b.second; });
		return ss;
	}
	std::vector<int> vertex_inputs(int v) // fullstate.vertex_inputs(v, top=2); empty where Python raised
	{
		const Module *m = mod(v);
		if (!m) return {};
		auto ss = vinfo_sorted(v);
		int F = ss.empty() ? S("?") : S(family(T(ss[0].first)));
		auto st = STRUCTS.find({ F, m->vin_text });
		if (st != STRUCTS.end()) return std::vector<int>(st->second.begin(), st->second.end());
		bool itu = false;
		if (!ss.empty()) { auto sg = sigs.find(ss[0]); if (sg != sigs.end()) for (int s : sg->second) if (s == S("InstanceTransformUv")) itu = true; }
		if (itu)
		{
			if (m->u1.empty()) return {};
			int nf = m->u1.back();
			std::vector<int> b0; for (auto &x : m->vin) if (x.first < nf && !m->morph.count(x.first)) b0.push_back(x.first);
			std::vector<int> K;
			for (int lid : Ls)
			{
				auto &L = layouts[lid];
				if (int(L.fields.size()) < nf) continue;
				bool ok = true;
				for (int l : b0) if (!(l < nf && feeds_lenient(L.fields[l].first, m->vin.at(l)))) { ok = false; break; }
				if (ok) K.push_back(lid);
			}
			std::map<int, long> fr;
			for (auto &fs : ss) { auto it = freq.find(S(basename_of(T(fs.first)))); if (it != freq.end()) for (auto &c : it->second) fr[c.first] += c.second; }
			std::stable_sort(K.begin(), K.end(), [&](int a, int b) {
				auto ka = std::make_tuple(int(layouts[a].fields.size()) != nf, -fr[a], -long(allfreq[a]));
				auto kb = std::make_tuple(int(layouts[b].fields.size()) != nf, -fr[b], -long(allfreq[b]));
				return ka < kb;
			});
			if (K.size() > 2) K.resize(2);
			std::vector<int> out;
			for (int lid : K)
			{
				auto &L = layouts[lid];
				VI x;
				for (int i = 0; i < nf; i++) x.attrs.push_back({ i, 0, L.fields[i].first, L.fields[i].second });
				x.attrs.push_back({ nf, 1, 98, 0 });
				x.binds = { { 0, L.stride, 0 }, { 1, 4, 1 } };
				int nb = 3;
				for (int l : m->morph) { x.attrs.push_back({ l, 2, 100, 0 }); x.binds.push_back({ 2, 4, 0 }); nb = 4; }
				for (int b = int(x.binds.size()); b < nb; b++) x.binds.push_back({ b, 0, 1 });
				out.push_back(VI_id(x));
			}
			return out;
		}
		// screen space: packed by type in binding 0, one empty binding
		static const std::map<std::pair<char, int>, std::pair<int, int>> TYPEFMT = {
			{{'f',1},{100,4}},{{'f',2},{103,8}},{{'f',3},{106,12}},{{'f',4},{109,16}},{{'u',1},{98,4}},{{'u',4},{41,4}},{{'i',1},{99,4}},{{'u',2},{101,8}},{{'u',3},{104,12}} };
		VI x; int off = 0;
		for (auto &it : m->vin)
		{
			auto t = TYPEFMT.find({ it.second.base, it.second.size });
			auto fs = t == TYPEFMT.end() ? std::make_pair(109, 16) : t->second;
			x.attrs.push_back({ it.first, 0, fs.first, off }); off += fs.second;
		}
		x.binds = { { 0, off, 0 }, { 1, 0, 1 } };
		return { VI_id(x) };
	}
	std::unordered_map<int, std::vector<int>> vis_cache;
	const std::vector<int> &vis(int v)
	{
		auto c = vis_cache.find(v);
		if (c != vis_cache.end()) return c->second;
		std::vector<int> out;
		if (mesh_reader(v))
		{
			std::set<int> s;
			for (int lid : LAYS) if (fits(v, layouts[lid])) s.insert(vi_mesh(v, layouts[lid]));
			// v4c: a mesh reader the engine also draws from its own buffers (ice_surface_dota: the uint at
			// location 1 is R32_UINT there, RGBA8_UINT in the model files) takes the learned eng rows too
			auto ss = vinfo_sorted(v);
			const Module *m = mod(v);
			if (!ss.empty() && m)
			{
				auto it = ENG.find({ S(family(T(ss[0].first))), m->vin_text });
				if (it != ENG.end()) s.insert(it->second.begin(), it->second.end());
			}
			out.assign(s.begin(), s.end());
		}
		if (out.empty())
		{
			auto ss = vinfo_sorted(v);
			const Module *m = mod(v);
			std::set<int> e;
			if (!ss.empty())
			{
				auto it = ENG.find({ S(family(T(ss[0].first))), m ? m->vin_text : S("") });
				if (it != ENG.end()) e = it->second;
			}
			if (!e.empty()) out.assign(e.begin(), e.end());
			else out = vertex_inputs(v);
		}
		return vis_cache[v] = out;
	}

	struct Cand { int v, p, vi, o; bool operator<(const Cand &x) const { return std::tie(v, p, vi, o) < std::tie(x.v, x.p, x.vi, x.o); } bool operator==(const Cand &x) const { return v == x.v && p == x.p && vi == x.vi && o == x.o; } };
	std::vector<Cand> cand;
	void build()
	{
		size_t iface_drop = 0, from_mesh = 0, from_p = 0, from_o = 0;
		std::unordered_map<uint64_t, bool> iface;
		auto iok = [&](int a, int b) { uint64_t k = (uint64_t(uint32_t(a)) << 32) | uint32_t(b); auto it = iface.find(k); if (it != iface.end()) return it->second; return iface[k] = iface_ok(a, b); };
		for (auto &t : triples)
		{
			int a = std::get<0>(t), b = std::get<1>(t);
			if (!iok(a, b)) { iface_drop++; continue; }
			int vi = vi_mesh(a, layouts[std::get<2>(t)]);
			for (int o : outs(b)) { cand.push_back({ a, b, vi, o }); from_mesh++; }
		}
		for (auto *ps : { &ppairs, &opairs })
			for (auto &ab : *ps)
			{
				if (!iok(ab.first, ab.second)) { iface_drop++; continue; }
				for (int vi : vis(ab.first))
					for (int o : outs(ab.second)) { cand.push_back({ ab.first, ab.second, vi, o }); (ps == &ppairs ? from_p : from_o)++; }
			}
		// v4: the engine's depth-only passes draw some meshes with the vertex shader alone (vonly rows)
		size_t from_vonly = 0;
		if (!VONLY_OUT.empty())
		{
			std::set<std::pair<int, int>> vv;
			for (auto &t : triples) vv.insert({ std::get<0>(t), vi_mesh(std::get<0>(t), layouts[std::get<2>(t)]) });
			for (auto &x : vv)
			{
				auto k = pass_key(x.first);
				auto it = VONLY_OUT.find({ S(k.first), S(k.second) });
				if (it != VONLY_OUT.end()) for (int o : it->second) { cand.push_back({ x.first, VONLY, x.second, o }); from_vonly++; }
			}
		}
		std::sort(cand.begin(), cand.end());
		cand.erase(std::unique(cand.begin(), cand.end()), cand.end());
		// makedb: both modules must exist
		cand.erase(std::remove_if(cand.begin(), cand.end(), [&](const Cand &c) { return !mod(c.v) || (c.p != VONLY && !mod(c.p)); }), cand.end());
		fprintf(stderr, "invoker: vertex-only candidates %zu\n", from_vonly);
		// staleness signal (v4c): pixel-shader families that game materials select but the engine table has no
		// output rows for draw nothing in the set; after a game update a new family shows up here first
		std::map<std::string, int> missing;
		for (auto &mp : matprog)
		{
			auto ps = mp.second.find(S("ps"));
			if (ps == mp.second.end()) continue;
			std::string f = family(T(ps->second.first));
			if (!OUTF.count(S(f))) missing[f]++;
		}
		std::vector<std::pair<int, std::string>> top;
		size_t mats = 0;
		for (auto &x : missing) { top.push_back({ -x.second, x.first }); mats += x.second; }
		std::sort(top.begin(), top.end());
		std::string list;
		for (size_t i = 0; i < top.size() && i < 8; i++) list += " " + top[i].second + "(" + std::to_string(-top[i].first) + ")";
		fprintf(stderr, "invoker: families without engine rows %zu (%zu materials):%s\n", missing.size(), mats, list.c_str());
		missing_families = missing;
		fprintf(stderr, "invoker: candidates %zu (mesh %zu, particles %zu, other %zu, interface drops %zu)\n", cand.size(), from_mesh, from_p, from_o, iface_drop);
		// compute pipelines have no render state: one per compute module of the game's compute shaders (v4;
		// FINDINGS 2026-11-24: Invoker alone had none, and implicit_surface_cs cost 83-112 ms at first sight)
		std::set<int> cs;
		for (auto &b : bindings) if (ends_with(T(b.file), "_cs.vcs") && mod(b.sha)) cs.insert(b.sha);
		// only modules whose descriptors are all in sets 0, 1 and the engine's set 3: layout() declares no
		// other set, and a missing one makes MoltenVK's buffer indices collide (the library then fails to
		// compile and the game would reject the whole cache)
		size_t other_sets = 0;
		for (int c : cs)
		{
			bool ok = true;
			for (auto &d : mod(c)->desc) if (d[0] != 0 && d[0] != 1 && d[0] != 3) ok = false;
			if (ok) compute.push_back(c); else other_sets++;
		}
		fprintf(stderr, "invoker: compute pipelines %zu (%zu left out: descriptor sets other than 0, 1, 3)\n", compute.size(), other_sets);
	}
	std::vector<int> compute;
	// the families without engine rows and their material counts (build), for `derive --families`
	std::map<std::string, int> missing_families;

	// ---------------- makedb ----------------
	static uint64_t fnv(const std::string &a, const std::string &b)
	{
		uint64_t h = 0xcbf29ce484222325ull;
		for (unsigned char c : a) { h ^= c; h *= 0x100000001b3ull; }
		for (unsigned char c : b) { h ^= c; h *= 0x100000001b3ull; }
		return h;
	}
	struct Rec { unsigned tag; uint64_t hash; std::string json; };
	std::vector<Rec> records;
	std::unordered_map<std::string, uint64_t> record_seen;
	uint64_t put(unsigned tag, const char *member, const std::string &sorted_text, const std::string &record_text)
	{
		uint64_t h = fnv(member, sorted_text);
		std::string key = std::to_string(tag) + ":" + hex16(h);
		if (record_seen.emplace(key, h).second)
			records.push_back({ tag, h, std::string("{\"version\":6,\"") + member + "\":{\"" + hex16(h) + "\":" + record_text + "}}" });
		return h;
	}
	uint64_t EMPTY_SET = 0, SET3 = 0;
	void base_records()
	{
		EMPTY_SET = put(2, "setLayouts", "{\"bindings\":[],\"flags\":0}", "{\"flags\":0,\"bindings\":[]}");
		std::string a = "{\"bindings\":[", b = "{\"flags\":0,\"bindings\":[";
		for (size_t i = 0; i < set3.size(); i++)
		{
			auto &x = set3[i];
			if (i) { a += ","; b += ","; }
			a += "{\"binding\":" + std::to_string(x[0]) + ",\"descriptorCount\":" + std::to_string(x[2]) + ",\"descriptorType\":" + std::to_string(x[1]) + ",\"stageFlags\":" + std::to_string(x[3]) + "}";
			b += "{\"binding\":" + std::to_string(x[0]) + ",\"descriptorType\":" + std::to_string(x[1]) + ",\"descriptorCount\":" + std::to_string(x[2]) + ",\"stageFlags\":" + std::to_string(x[3]) + "}";
		}
		SET3 = put(2, "setLayouts", a + "],\"flags\":0}", b + "]}");
	}
	std::map<std::pair<int, int>, uint64_t> layout_cache;
	uint64_t layout(int v, int p)
	{
		auto c = layout_cache.find({ v, p });
		if (c != layout_cache.end()) return c->second;
		std::map<int, std::map<int, std::array<int, 3>>> u; // set -> binding -> (type, count, stages)
		std::set<int> used;
		std::vector<std::pair<int, int>> stages_ = v == p ? std::vector<std::pair<int, int>>{ { 32, v } } : p == VONLY ? std::vector<std::pair<int, int>>{ { 1, v } }
		                                         : std::vector<std::pair<int, int>>{ { 1, v }, { 16, p } }; // v == p: a compute module
		for (auto sp : stages_)
			for (auto &d : mod(sp.second)->desc)
			{
				used.insert(d[0]);
				if (d[0] != 0 && d[0] != 1) continue;
				auto &slot = u[d[0]];
				auto o = slot.find(d[1]);
				int flags = (o == slot.end() ? 0 : o->second[2]) | sp.first;
				slot[d[1]] = { d[2], std::max(d[3], 1), flags };
			}
		uint64_t sl[2];
		for (int i = 0; i < 2; i++)
		{
			std::string a = "{\"bindings\":[", b = "{\"flags\":0,\"bindings\":[";
			bool first = true;
			for (auto &x : u[i])
			{
				if (!first) { a += ","; b += ","; }
				first = false;
				a += "{\"binding\":" + std::to_string(x.first) + ",\"descriptorCount\":" + std::to_string(x.second[1]) + ",\"descriptorType\":" + std::to_string(x.second[0]) + ",\"stageFlags\":" + std::to_string(x.second[2]) + "}";
				b += "{\"descriptorType\":" + std::to_string(x.second[0]) + ",\"descriptorCount\":" + std::to_string(x.second[1]) + ",\"stageFlags\":" + std::to_string(x.second[2]) + ",\"binding\":" + std::to_string(x.first) + "}";
			}
			sl[i] = put(2, "setLayouts", a + "],\"flags\":0}", b + "]}");
		}
		// the game's layout ends at the highest set its shaders use (set 3 only when used)
		std::vector<uint64_t> sets = used.count(3) ? std::vector<uint64_t>{ sl[0], sl[1], EMPTY_SET, SET3 } : used.count(1) ? std::vector<uint64_t>{ sl[0], sl[1] } : std::vector<uint64_t>{ sl[0] };
		std::string t = "{\"flags\":0,\"pushConstantRanges\":[],\"setLayouts\":[";
		for (size_t i = 0; i < sets.size(); i++) { if (i) t += ","; t += "\"" + hex16(sets[i]) + "\""; }
		t += "]}";
		return layout_cache[{ v, p }] = put(3, "pipelineLayouts", t, t);
	}
	std::string pipeline_text(const Cand &c, uint64_t lay)
	{
		const Out &o = outs_[c.o];
		const VI &vi = vis_[c.vi];
		std::string q;
		q.reserve(2600);
		q += "{\"basePipelineHandle\":\"0000000000000000\",\"basePipelineIndex\":-1,\"colorBlendState\":{\"attachments\":[";
		for (size_t i = 0; i < o.blends.size(); i++)
		{
			auto &b = o.blends[i];
			if (i) q += ",";
			int f[8];
			if (b[0] == 0) { int d[8] = { 0, 1, 0, 0, 1, 0, 0, b[1] }; memcpy(f, d, sizeof f); }
			else for (int k = 0; k < 8; k++) f[k] = b[k];
			// keys sorted: alphaBlendOp, blendEnable, colorBlendOp, colorWriteMask, dstAlphaBlendFactor, dstColorBlendFactor, srcAlphaBlendFactor, srcColorBlendFactor
			q += "{\"alphaBlendOp\":" + std::to_string(f[6]) + ",\"blendEnable\":" + std::to_string(f[0]) + ",\"colorBlendOp\":" + std::to_string(f[3]) +
			     ",\"colorWriteMask\":" + std::to_string(f[7]) + ",\"dstAlphaBlendFactor\":" + std::to_string(f[5]) + ",\"dstColorBlendFactor\":" + std::to_string(f[2]) +
			     ",\"srcAlphaBlendFactor\":" + std::to_string(f[4]) + ",\"srcColorBlendFactor\":" + std::to_string(f[1]) + "}";
		}
		bool depth = o.dep != 0;
		int dt = o.dt >= 0 ? o.dt : depth, dw = o.dw >= 0 ? o.dw : depth;
		q += "],\"blendConstants\":[0.0,0.0,0.0,0.0],\"flags\":0,\"logicOp\":3,\"logicOpEnable\":0},\"depthStencilState\":{\"back\":{\"compareMask\":0,\"compareOp\":7,\"depthFailOp\":0,\"failOp\":0,\"passOp\":0,\"reference\":0,\"writeMask\":0},\"depthBoundsTestEnable\":0,\"depthCompareOp\":" + std::to_string(o.dcmp) + ",\"depthTestEnable\":";
		q += std::to_string(dt) + ",\"depthWriteEnable\":" + std::to_string(dw);
		q += ",\"flags\":0,\"front\":{\"compareMask\":0,\"compareOp\":7,\"depthFailOp\":0,\"failOp\":0,\"passOp\":0,\"reference\":0,\"writeMask\":0},\"maxDepthBounds\":0.0,\"minDepthBounds\":0.0,\"stencilTestEnable\":0},\"dynamicState\":{\"dynamicState\":[0,1,3,6,7,8,4],\"flags\":0},\"flags\":0,\"inputAssemblyState\":{\"flags\":0,\"primitiveRestartEnable\":0,\"topology\":";
		q += o.topo == "pt" ? "0" : o.topo == "ln" ? "1" : "3";
		q += "},\"layout\":\"" + hex16(lay) + "\",\"multisampleState\":{\"alphaToCoverageEnable\":0,\"alphaToOneEnable\":0,\"flags\":0,\"minSampleShading\":0.0,\"rasterizationSamples\":1,\"sampleMask\":[4294967295],\"sampleShadingEnable\":0},\"pNext\":[{\"colorAttachmentFormats\":[";
		for (size_t i = 0; i < o.fmts.size(); i++) { if (i) q += ","; q += std::to_string(o.fmts[i]); }
		q += "],\"depthAttachmentFormat\":" + std::to_string(o.dep) + ",\"sType\":1000044002,\"stencilAttachmentFormat\":" + std::to_string(o.stn) + ",\"viewMask\":0}],";
		q += "\"rasterizationState\":{\"cullMode\":0,\"depthBiasClamp\":0.0,\"depthBiasConstantFactor\":0.0,\"depthBiasEnable\":1,\"depthBiasSlopeFactor\":0.0,\"depthClampEnable\":0,\"flags\":0,\"frontFace\":0,\"lineWidth\":1.0,\"polygonMode\":0,\"rasterizerDiscardEnable\":0},\"renderPass\":\"0000000000000000\",\"stages\":[";
		std::string pe, ve;
		py_string(ve, T(mod(c.v)->entry).data(), T(mod(c.v)->entry).size());
		if (c.p != VONLY)
		{
			py_string(pe, T(mod(c.p)->entry).data(), T(mod(c.p)->entry).size());
			q += "{\"flags\":0,\"module\":\"@" + T(c.p) + "\",\"name\":" + pe + ",\"stage\":16},";
		}
		q += "{\"flags\":0,\"module\":\"@" + T(c.v) + "\",\"name\":" + ve + ",\"stage\":1}],\"subpass\":0,\"vertexInputState\":{\"attributes\":[";
		for (size_t i = 0; i < vi.attrs.size(); i++)
		{
			auto &a = vi.attrs[i];
			if (i) q += ",";
			q += "{\"binding\":" + std::to_string(a[1]) + ",\"format\":" + std::to_string(a[2]) + ",\"location\":" + std::to_string(a[0]) + ",\"offset\":" + std::to_string(a[3]) + "}";
		}
		q += "],\"bindings\":[";
		for (size_t i = 0; i < vi.binds.size(); i++)
		{
			auto &b = vi.binds[i];
			if (i) q += ",";
			q += "{\"binding\":" + std::to_string(b[0]) + ",\"inputRate\":" + std::to_string(b[2]) + ",\"stride\":" + std::to_string(b[1]) + "}";
		}
		q += "],\"flags\":0},\"viewportState\":{\"flags\":0,\"scissorCount\":1,\"viewportCount\":1}}";
		return q;
	}
};

static void write_lines(const std::string &path, const std::string &text)
{
	FILE *f = fopen(path.c_str(), "w");
	bool ok = f && fwrite(text.data(), 1, text.size(), f) == text.size();
	if (f && fclose(f) != 0) ok = false;
	if (!ok) { fprintf(stderr, "fozsynth: cannot write %s\n", path.c_str()); exit(1); }
}

static double seconds_since(std::chrono::steady_clock::time_point t) { return std::chrono::duration<double>(std::chrono::steady_clock::now() - t).count(); }

// fozsynth learn <invoker-export.bin> <out.txt> <capture.foz>...: the engine-convention rows (`out`, `eng`) that
// the captures' graphics pipelines show, keyed the way the derivation looks them up (outs(), vis()). Used to
// build the app's built-in engine table from answer keys (docs/FINDINGS.md 2026-11-24, "built-in engine
// table"); never run on a user's Mac.
struct Learner : StateCreatorInterface
{
	Derive *d = nullptr;
	std::set<std::string> rows;
	std::unordered_map<Hash, int> sha_of;
	size_t graphics = 0, unknown = 0;
	template <typename X> static X fake(Hash h) { return (X)(uintptr_t)h; }
	bool enqueue_create_sampler(Hash h, const VkSamplerCreateInfo *, VkSampler *s) override { *s = fake<VkSampler>(h); return true; }
	bool enqueue_create_descriptor_set_layout(Hash h, const VkDescriptorSetLayoutCreateInfo *, VkDescriptorSetLayout *l) override { *l = fake<VkDescriptorSetLayout>(h); return true; }
	bool enqueue_create_pipeline_layout(Hash h, const VkPipelineLayoutCreateInfo *, VkPipelineLayout *l) override { *l = fake<VkPipelineLayout>(h); return true; }
	bool enqueue_create_render_pass(Hash h, const VkRenderPassCreateInfo *, VkRenderPass *r) override { *r = fake<VkRenderPass>(h); return true; }
	bool enqueue_create_render_pass2(Hash h, const VkRenderPassCreateInfo2 *, VkRenderPass *r) override { *r = fake<VkRenderPass>(h); return true; }
	bool enqueue_create_raytracing_pipeline(Hash h, const VkRayTracingPipelineCreateInfoKHR *, VkPipeline *p) override { *p = fake<VkPipeline>(h); return true; }
	bool enqueue_create_compute_pipeline(Hash h, const VkComputePipelineCreateInfo *, VkPipeline *p) override { *p = fake<VkPipeline>(h); return true; }
	bool enqueue_create_shader_module(Hash h, const VkShaderModuleCreateInfo *ci, VkShaderModule *m) override
	{
		*m = fake<VkShaderModule>(h);
		unsigned char dg[CC_SHA256_DIGEST_LENGTH];
		CC_SHA256(ci->pCode, (CC_LONG)ci->codeSize, dg);
		char hex[2 * CC_SHA256_DIGEST_LENGTH + 1];
		for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(hex + 2 * i, 3, "%02x", dg[i]);
		sha_of[h] = S(hex);
		return true;
	}
	bool enqueue_create_graphics_pipeline(Hash h, const VkGraphicsPipelineCreateInfo *ci, VkPipeline *p) override
	{
		*p = fake<VkPipeline>(h);
		graphics++;
		int v = -1, f = -1;
		for (uint32_t i = 0; i < ci->stageCount; i++)
		{
			auto it = sha_of.find((Hash)(uintptr_t)ci->pStages[i].module);
			if (it == sha_of.end()) { unknown++; continue; }
			if (ci->pStages[i].stage == VK_SHADER_STAGE_VERTEX_BIT) v = it->second;
			if (ci->pStages[i].stage == VK_SHADER_STAGE_FRAGMENT_BIT) f = it->second;
		}
		const VkPipelineRenderingCreateInfo *rendering = nullptr;
		for (auto *n = (const VkBaseInStructure *)ci->pNext; n; n = n->pNext)
			if (n->sType == VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO) rendering = (const VkPipelineRenderingCreateInfo *)n;
		if ((f >= 0 && d->mod(f)) || (f < 0 && v >= 0 && d->mod(v)))
		{
			auto key = d->pass_key(f >= 0 ? f : v);
			std::string o;
			if (rendering) for (uint32_t i = 0; i < rendering->colorAttachmentCount; i++) o += (i ? "," : "") + std::to_string(rendering->pColorAttachmentFormats[i]);
			o += "|" + std::to_string(rendering ? rendering->depthAttachmentFormat : 0) + "|" + std::to_string(rendering ? rendering->stencilAttachmentFormat : 0) + "|";
			if (ci->pColorBlendState)
				for (uint32_t i = 0; i < ci->pColorBlendState->attachmentCount; i++)
				{
					auto &a = ci->pColorBlendState->pAttachments[i];
					if (i) o += ";";
					if (a.blendEnable)
						o += "1," + std::to_string(a.srcColorBlendFactor) + "," + std::to_string(a.dstColorBlendFactor) + "," + std::to_string(a.colorBlendOp) + "," +
						     std::to_string(a.srcAlphaBlendFactor) + "," + std::to_string(a.dstAlphaBlendFactor) + "," + std::to_string(a.alphaBlendOp) + "," + std::to_string(a.colorWriteMask);
					else o += "0," + std::to_string(a.colorWriteMask);
				}
			auto topo = ci->pInputAssemblyState ? ci->pInputAssemblyState->topology : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
			o += std::string("|") + (topo == VK_PRIMITIVE_TOPOLOGY_POINT_LIST ? "pt" : (topo == VK_PRIMITIVE_TOPOLOGY_LINE_LIST || topo == VK_PRIMITIVE_TOPOLOGY_LINE_STRIP) ? "ln" : "tri");
			auto *ds = ci->pDepthStencilState;
			o += "|" + std::to_string(ds ? ds->depthTestEnable : 0) + "," + std::to_string(ds ? ds->depthWriteEnable : 0) + "," + std::to_string(ds ? int(ds->depthCompareOp) : 3);
			rows.insert(std::string(f >= 0 ? "out" : "vonly") + "\t" + key.first + "\t" + key.second + "\t" + o);
		}
		if (v >= 0 && d->mod(v) && ci->pVertexInputState)
		{
			auto ss = d->vinfo_sorted(v);
			if (!ss.empty())
			{
				std::vector<std::array<uint32_t, 4>> at;
				std::vector<std::array<uint32_t, 3>> bd;
				auto *vi = ci->pVertexInputState;
				for (uint32_t i = 0; i < vi->vertexAttributeDescriptionCount; i++) { auto &a = vi->pVertexAttributeDescriptions[i]; at.push_back({ a.location, a.binding, uint32_t(a.format), a.offset }); }
				for (uint32_t i = 0; i < vi->vertexBindingDescriptionCount; i++) { auto &b = vi->pVertexBindingDescriptions[i]; bd.push_back({ b.binding, b.stride, uint32_t(b.inputRate) }); }
				std::sort(at.begin(), at.end()); std::sort(bd.begin(), bd.end());
				std::string t;
				for (size_t i = 0; i < at.size(); i++) t += (i ? "," : "") + std::to_string(at[i][0]) + "." + std::to_string(at[i][1]) + "." + std::to_string(at[i][2]) + "." + std::to_string(at[i][3]);
				t += "|";
				for (size_t i = 0; i < bd.size(); i++) t += (i ? "," : "") + std::to_string(bd[i][0]) + "." + std::to_string(bd[i][1]) + "." + std::to_string(bd[i][2]);
				rows.insert("eng\t" + family(T(ss[0].first)) + "\t" + T(d->mod(v)->vin_text) + "\t" + t);
			}
		}
		return true;
	}
};

static int learn(int argc, char **argv)
{
	if (argc < 3) { fprintf(stderr, "usage: fozsynth learn <invoker-export.bin> <out.txt> <capture.foz>...\n"); return 2; }
	std::vector<Section> sections;
	if (!read_export(argv[0], sections)) return 1;
	Derive d;
	d.quality = 0;
	if (!d.load(sections)) return 1;
	sections.clear();
	Learner l;
	l.d = &d;
	static const ResourceTag tags[] = { RESOURCE_SAMPLER, RESOURCE_DESCRIPTOR_SET_LAYOUT, RESOURCE_PIPELINE_LAYOUT, RESOURCE_SHADER_MODULE, RESOURCE_RENDER_PASS, RESOURCE_GRAPHICS_PIPELINE };
	for (int i = 2; i < argc; i++)
	{
		std::unique_ptr<DatabaseInterface> db(create_database(argv[i], DatabaseMode::ReadOnly));
		if (!db || !db->prepare()) { fprintf(stderr, "fozsynth learn: cannot open %s\n", argv[i]); return 1; }
		StateReplayer rep;
		size_t before = l.rows.size(), g0 = l.graphics;
		for (ResourceTag tag : tags)
		{
			size_t n = 0;
			if (!db->get_hash_list_for_resource_tag(tag, &n, nullptr)) { fprintf(stderr, "fozsynth learn: %s: cannot list resource tag %d\n", argv[i], int(tag)); return 1; }
			std::vector<Hash> hashes(n);
			if (!db->get_hash_list_for_resource_tag(tag, &n, hashes.data())) { fprintf(stderr, "fozsynth learn: %s: cannot list resource tag %d\n", argv[i], int(tag)); return 1; }
			std::vector<uint8_t> blob;
			for (Hash h : hashes)
			{
				size_t size = 0;
				if (!db->read_entry(tag, h, &size, nullptr, 0)) { fprintf(stderr, "fozsynth learn: %s: cannot read entry %016llx (tag %d)\n", argv[i], (unsigned long long)h, int(tag)); return 1; }
				blob.resize(size);
				if (!db->read_entry(tag, h, &size, blob.data(), 0)) { fprintf(stderr, "fozsynth learn: %s: cannot read entry %016llx (tag %d)\n", argv[i], (unsigned long long)h, int(tag)); return 1; }
				if (!rep.parse(l, db.get(), blob.data(), blob.size()))
					fprintf(stderr, "fozsynth learn: %s: cannot parse entry %016llx (tag %d), skipped\n", argv[i], (unsigned long long)h, int(tag));
			}
		}
		fprintf(stderr, "fozsynth learn: %s: %zu graphics pipelines, %zu new rows\n", argv[i], l.graphics - g0, l.rows.size() - before);
	}
	std::string text;
	for (auto &r : l.rows) text += r + "\n";
	write_lines(argv[1], text);
	printf("%zu rows (%zu stages with modules not in the captures)\n", l.rows.size(), l.unknown);
	return 0;
}

// ---- the first tier (src/invoker-tier.txt, invoker-rules.h; docs/shader-cache.md, "The first tier") ----
// `--tier <table>`: which derived pipelines are built and installed first. The set is the same with or without it;
// only tier.txt (the first tier's graphics hashes) is added. A row the export cannot resolve (an unknown shader family,
// static or flag name) is skipped and counted; a stale table (invoker_rules::tier_stale) writes no tier.txt.

// "hero_vulkan_50_vs.vcs" -> ("hero", "vs"); empty for a file that is not a vertex or pixel shader
static std::pair<std::string, std::string> shader_of_file(const std::string &path)
{
	std::string b = basename_of(path);
	for (const char *st : { "vs", "ps" })
	{
		std::string suffix = std::string("_") + st + ".vcs";
		if (ends_with(b, suffix)) return { family_of_name(b), st };
	}
	return {};
}

struct Tier
{
	std::set<std::pair<int, int>> static_rows;
	std::set<std::tuple<int, int, int>> flag_rows;
	invoker_rules::TierCounts counts;
	size_t malformed = 0;
	std::unordered_map<int, invoker_rules::TierModule> mods; // by module sha id
	std::string stale;                                          // why the tier is not used ("" when it is)

	// the configurations of every used module (all of them: rule 7 accepts any)
	void describe(Derive &d, const std::set<int> &used)
	{
		for (auto &dm : d.dmods)
		{
			auto fs = shader_of_file(T(dm.first.first));
			if (fs.first.empty()) continue;
			std::string stext;
			bool have_stext = false;
			for (auto &e : dm.second)
			{
				if (!used.count(e.second)) continue;
				if (!have_stext)
				{
					auto st = d.stat.find(dm.first);
					if (st != d.stat.end()) for (int k : st->second.all) stext += (stext.empty() ? "" : ",") + T(k);
					stext = invoker_rules::tier_canon(stext, true);
					have_stext = true;
				}
				std::string dtext;
				for (auto &kv2 : *e.first) dtext += (dtext.empty() ? "" : ",") + T(kv2.first) + "=" + T(kv2.second);
				auto &m = mods[e.second];
				m.described = true;
				m.statics.push_back(S(fs.first + " " + fs.second + "\t" + stext));
				m.flags.push_back({ S(fs.first), S(invoker_rules::tier_canon(dtext, false)) });
			}
		}
		for (auto &x : mods)
		{
			auto &m = x.second;
			std::sort(m.statics.begin(), m.statics.end()); m.statics.erase(std::unique(m.statics.begin(), m.statics.end()), m.statics.end());
			std::sort(m.flags.begin(), m.flags.end()); m.flags.erase(std::unique(m.flags.begin(), m.flags.end()), m.flags.end());
		}
	}

	// the table, resolved against the export's shader files, statics and flags
	bool load(Derive &d, const char *path)
	{
		FILE *f = fopen(path, "r");
		if (!f) { fprintf(stderr, "fozsynth derive: cannot read the tier table %s\n", path); return false; }
		std::map<std::string, std::set<int>> skeys, dkeys; // "family stage" -> static / dynamic key names
		std::set<int> ps_dkeys;
		for (auto &key : d.stat_order)
		{
			auto fs = shader_of_file(T(key.first));
			if (fs.first.empty()) continue;
			auto &s = skeys[fs.first + " " + fs.second];
			auto it = d.keysof.find(key.first);
			if (it != d.keysof.end()) s.insert(it->second.begin(), it->second.end());
		}
		for (auto &x : d.dkeys)
		{
			auto fs = shader_of_file(T(x.first));
			if (fs.first.empty()) continue;
			dkeys[fs.first + " " + fs.second].insert(x.second.begin(), x.second.end());
			if (fs.second == "ps") ps_dkeys.insert(x.second.begin(), x.second.end());
		}
		// the shader exists (it has static combos) and has every name of `canon` among its keys of `m`
		auto known = [&](const std::map<std::string, std::set<int>> &m, const std::string &shader, const std::string &canon) {
			if (!skeys.count(shader)) return false;
			auto keys = invoker_rules::tier_keys(canon);
			if (keys.empty()) return true;
			auto it = m.find(shader);
			if (it == m.end()) return false;
			for (auto &k : keys) if (!it->second.count(S(k))) return false;
			return true;
		};
		char line[16384];
		while (fgets(line, sizeof line, f))
		{
			invoker_rules::TierRow row;
			bool bad = false;
			if (!invoker_rules::tier_parse_line(line, row, bad)) { if (bad) malformed++; continue; }
			if (row.is_static)
			{
				counts.static_rows++;
				if (!known(skeys, row.vs_shader, row.vs) || !known(skeys, row.ps_shader, row.ps)) { counts.static_unresolved++; continue; }
				static_rows.insert({ S(row.vs_shader + "\t" + row.vs), S(row.ps_shader + "\t" + row.ps) });
			}
			else
			{
				counts.flag_rows++;
				bool ok = known(dkeys, row.family + " vs", row.vs); // the pixel side: flags of any pixel shader (its family is not in the row)
				for (auto &k : invoker_rules::tier_keys(row.ps)) if (!ps_dkeys.count(S(k))) ok = false;
				if (!ok) { counts.flag_unresolved++; continue; }
				flag_rows.insert(std::make_tuple(S(row.family), S(row.vs), S(row.ps)));
			}
		}
		fclose(f);
		return true;
	}

	// membership of every candidate (memoized per shader pair), the counts and the stale check
	std::vector<char> select(const Derive &d)
	{
		std::vector<char> in(d.cand.size(), 0);
		std::unordered_map<uint64_t, char> memo;
		static const invoker_rules::TierModule none;
		auto mod = [&](int sha) -> const invoker_rules::TierModule & { auto it = mods.find(sha); return it == mods.end() ? none : it->second; };
		for (size_t i = 0; i < d.cand.size(); i++)
		{
			const auto &c = d.cand[i];
			uint64_t k = (uint64_t(uint32_t(c.v)) << 32) | uint32_t(c.p);
			auto it = memo.find(k);
			if (it == memo.end())
				it = memo.emplace(k, invoker_rules::tier_keep(c.p == Derive::VONLY, mod(c.v), c.p == Derive::VONLY ? none : mod(c.p), static_rows, flag_rows)).first;
			in[i] = it->second;
			if (in[i]) counts.kept++;
		}
		counts.total = d.cand.size();
		const char *why = invoker_rules::tier_stale(counts);
		stale = why ? why : "";
		return in;
	}
};

static int derive(int argc, char **argv)
{
	auto t0 = std::chrono::steady_clock::now();
	if (argc < 3) { fprintf(stderr, "usage: fozsynth derive <invoker-export.bin> <engine-table.txt> <out-dir> [--spv dir] [--modules-only] [--quality N] [--hashes] [--set file] [--families file]\n"
	                        "       [--tier table] [--tier-dump prefix] [--module-hashes file (with --spv)] [--dump-text file|-]\n"); return 2; }
	const char *export_path = argv[0], *conv_path = argv[1];
	std::string out_dir = argv[2];
	const char *spv = nullptr;
	bool modules_only = false, want_hashes = false;
	const char *set_path = nullptr, *families_path = nullptr;
	const char *tier_path = nullptr, *tier_dump = nullptr, *module_hashes = nullptr, *dump_path = nullptr;
	Derive d;
	d.quality = 0;
	for (int i = 3; i < argc; i++)
	{
		if (!strcmp(argv[i], "--spv") && i + 1 < argc) spv = argv[++i];
		else if (!strcmp(argv[i], "--modules-only")) modules_only = true;
		else if (!strcmp(argv[i], "--hashes")) want_hashes = true;
		else if (!strcmp(argv[i], "--set") && i + 1 < argc) set_path = argv[++i];
		else if (!strcmp(argv[i], "--families") && i + 1 < argc) families_path = argv[++i];
		else if (!strcmp(argv[i], "--quality") && i + 1 < argc)
		{
			if (!parse_id(argv[++i], d.quality)) { fprintf(stderr, "fozsynth derive: --quality wants a whole number >= 0, not '%s'\n", argv[i]); return 2; }
		}
		else if (!strcmp(argv[i], "--tier") && i + 1 < argc) tier_path = argv[++i];
		else if (!strcmp(argv[i], "--tier-dump") && i + 1 < argc) tier_dump = argv[++i];
		else if (!strcmp(argv[i], "--module-hashes") && i + 1 < argc) module_hashes = argv[++i];
		else if (!strcmp(argv[i], "--dump-text") && i + 1 < argc) dump_path = argv[++i];
		else { fprintf(stderr, "fozsynth derive: unknown option %s\n", argv[i]); return 2; }
	}
	if (module_hashes && !spv) { fprintf(stderr, "fozsynth derive: --module-hashes needs --spv (the Fossilize hash is of the SPIR-V)\n"); return 2; }
	std::vector<Section> sections;
	if (!read_export(export_path, sections)) return 1;
	if (!d.load(sections)) return 1;
	sections.clear(); sections.shrink_to_fit();
	if (!d.load_conventions(conv_path)) return 1;
	fprintf(stderr, "invoker: export read in %.1f s: %zu bindings, %zu statics, %zu modules, %zu materials, %zu draw calls, %zu particle renderers\n",
	        seconds_since(t0), d.bindings.size(), d.stat.size(), modules.size(), d.matprog.size(), d.draws.size(), d.particles.size());
	d.dc2_triples();
	size_t n_dc = d.triples.size();
	d.skin_triples();
	fprintf(stderr, "invoker: draw-call triples %zu, with skinned materials %zu (%.1f s)\n", n_dc, d.triples.size(), seconds_since(t0));
	d.all_layouts();
	d.particle_pairs();
	d.other_pairs();
	d.build();
	fprintf(stderr, "invoker: rules done in %.1f s\n", seconds_since(t0));

	// modules the set uses, with the file each is in (for VCS_MODULES)
	std::set<int> used;
	for (auto &c : d.cand) { used.insert(c.v); if (c.p != Derive::VONLY) used.insert(c.p); }
	for (int c : d.compute) used.insert(c);
	{
		std::string text;
		for (int sha : used) text += T(sha) + "\t" + T(modules[sha].file) + "\n";
		write_lines(out_dir + "/modules.txt", text);
	}
	if (families_path) // the staleness baseline and check (docs/incremental-rebuild.md, "The staleness signal")
	{
		size_t with_ps = 0;
		for (auto &mp : d.matprog) if (mp.second.count(S("ps"))) with_ps++;
		std::string text = "# families without engine rows; materials " + std::to_string(with_ps) + "\n";
		for (auto &x : d.missing_families) text += x.first + "\t" + std::to_string(x.second) + "\n";
		write_lines(families_path, text);
	}
	if (tier_dump) // relearning the tier table (experiments/invoker/tier-table.py learn): every configuration of every used module, and the pairs
	{
		std::set<std::string> lines;
		for (auto &dm : d.dmods)
		{
			std::vector<std::string> sv;
			auto st = d.stat.find(dm.first);
			if (st != d.stat.end()) for (int k : st->second.all) sv.push_back(T(k));
			std::sort(sv.begin(), sv.end());
			std::string stext;
			for (auto &x : sv) stext += (stext.empty() ? "" : ",") + x;
			for (auto &e : dm.second)
			{
				if (!used.count(e.second)) continue;
				std::vector<std::string> dv;
				for (auto &kv2 : *e.first) dv.push_back(T(kv2.first) + "=" + T(kv2.second));
				std::sort(dv.begin(), dv.end());
				std::string dtext;
				for (auto &x : dv) dtext += (dtext.empty() ? "" : ",") + x;
				lines.insert(T(e.second) + "\t" + basename_of(T(dm.first.first)) + "\t" + (stext.empty() ? "-" : stext) + "\t" + (dtext.empty() ? "-" : dtext) + "\n");
			}
		}
		std::string text;
		for (auto &l : lines) text += l;
		write_lines(std::string(tier_dump) + ".modules", text);
		std::map<std::pair<int, int>, int> cnt;
		for (auto &c : d.cand) cnt[{ c.v, c.p }]++;
		text.clear();
		for (auto &x : cnt) text += T(x.first.first) + "\t" + (x.first.second == Derive::VONLY ? std::string("-") : T(x.first.second)) + "\t" + std::to_string(x.second) + "\n";
		write_lines(std::string(tier_dump) + ".pairs", text);
	}
	// the first tier: decided before the database is written, written as hashes after them (tier.txt)
	Tier tier;
	std::vector<char> in_tier;
	if (tier_path && !modules_only)
	{
		auto tt = std::chrono::steady_clock::now();
		tier.describe(d, used);
		if (!tier.load(d, tier_path)) return 1;
		in_tier = tier.select(d);
		const auto &c = tier.counts;
		fprintf(stderr, "invoker: tier: %zu of %zu static rows and %zu of %zu flag rows resolved (%zu malformed lines); %zu of %zu pipelines in the first tier (%.1f%%)%s%s (%.1f s)\n",
		        c.static_rows - c.static_unresolved, c.static_rows, c.flag_rows - c.flag_unresolved, c.flag_rows, tier.malformed, c.kept, c.total,
		        100.0 * double(c.kept) / double(std::max<size_t>(c.total, 1)), tier.stale.empty() ? "" : "; not used: ", tier.stale.c_str(), seconds_since(tt));
		remove((out_dir + "/tier.txt").c_str());
	}
	if (modules_only) { printf("%zu pipelines, %zu modules (modules.txt)\n", d.cand.size(), used.size()); return 0; }

	d.base_records();
	std::vector<uint64_t> cand_layouts(d.cand.size()); // each candidate's pipeline layout hash
	for (size_t i = 0; i < d.cand.size(); i++) cand_layouts[i] = d.layout(d.cand[i].v, d.cand[i].p);
	for (int c : d.compute) d.layout(c, c); // their layout records go out with the others below

	// pipeline texts and hashes (and, with --spv, compressed records), in parallel batches
	std::unique_ptr<DatabaseInterface> db;
	std::unordered_map<std::string, std::string> hash_of; // sha256 text -> Fossilize module hash
	std::set<int> push_constants;                         // modules that declare push constants
	if (spv)
	{
		db = open_db((out_dir + "/invoker.foz").c_str(), DatabaseMode::OverWrite);
		if (!db) return 1;
		StateRecorder recorder;
		recorder.set_database_enable_application_feature_links(false);
		recorder.set_database_enable_compression(true);
		recorder.init_recording_synchronized(db.get());
		size_t handle = 1;
		for (int sha : used)
		{
			std::string path = std::string(spv) + "/" + T(sha) + ".spv";
			FILE *f = fopen(path.c_str(), "rb");
			if (!f) { fprintf(stderr, "fozsynth derive: cannot read %s (%s)\n", path.c_str(), strerror(errno)); return 1; }
			long size = fseek(f, 0, SEEK_END) == 0 ? ftell(f) : -1;
			if (size < 0 || fseek(f, 0, SEEK_SET) != 0) { fprintf(stderr, "fozsynth derive: cannot read %s (%s)\n", path.c_str(), strerror(errno)); fclose(f); return 1; }
			// a SPIR-V module: a whole number of words, the 5-word header, the magic number first
			if (size < 20 || size % 4 != 0) { fprintf(stderr, "fozsynth derive: %s is not SPIR-V (%ld bytes)\n", path.c_str(), size); fclose(f); return 1; }
			std::vector<uint32_t> code(size_t(size) / 4);
			bool ok = fread(code.data(), 1, size_t(size), f) == size_t(size);
			fclose(f);
			if (!ok) { fprintf(stderr, "fozsynth derive: short read of %s\n", path.c_str()); return 1; }
			if (code[0] != 0x07230203u) { fprintf(stderr, "fozsynth derive: %s is not SPIR-V (magic %08x)\n", path.c_str(), code[0]); return 1; }
			VkShaderModuleCreateInfo info = {};
			info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
			info.codeSize = size_t(size);
			info.pCode = code.data();
			Hash h = 0;
			if (!Hashing::compute_hash_shader_module(info, &h) || !recorder.record_shader_module((VkShaderModule)(uintptr_t)handle++, info, h))
			{ fprintf(stderr, "fozsynth derive: cannot record %s\n", path.c_str()); return 1; }
			hash_of[T(sha)] = hex16(h);
			// a module with push constants needs a push-constant range the derived layout does not declare
			for (size_t w = 5; w < code.size();)
			{
				uint32_t op = code[w] & 0xffff, len = code[w] >> 16;
				if (len == 0 || w + len > code.size()) break;
				if (op == 59 && len >= 4 && code[w + 3] == 9) { push_constants.insert(sha); break; } // OpVariable, StorageClass PushConstant
				w += len;
			}
		}
		for (auto &r : d.records)
			if (!db->write_entry(ResourceTag(r.tag), r.hash, r.json.data(), r.json.size(), PAYLOAD_WRITE_COMPRESS_BIT)) return 1;
		if (module_hashes) // relearning the tier table: Steam's list names modules by this hash, the export by SHA-256
		{
			std::string text;
			for (int sha : used) text += T(sha) + "\t" + hash_of[T(sha)] + "\n";
			write_lines(module_hashes, text);
		}
	}
	std::vector<uint64_t> hashes(d.cand.size());
	const size_t batch = 65536;
	unsigned threads = std::max(1u, std::min(12u, std::thread::hardware_concurrency()));
	std::vector<std::vector<uint8_t>> blobs;
	// --dump-text <file or -> (coverage checks): "hash <tab> pipeline JSON" per pipeline,
	// modules as "@<SPIR-V sha256>", streamed so a checker can read it from a pipe.
	FILE *dump = dump_path ? (strcmp(dump_path, "-") ? fopen(dump_path, "w") : stdout) : nullptr;
	std::vector<std::string> texts;
	for (size_t start = 0; start < d.cand.size(); start += batch)
	{
		size_t end = std::min(d.cand.size(), start + batch);
		if (db) blobs.assign(end - start, {});
		if (dump) texts.assign(end - start, {});
		std::atomic<size_t> next(start);
		auto work = [&]() {
			for (size_t i; (i = next++) < end;)
			{
				std::string text = d.pipeline_text(d.cand[i], cand_layouts[i]);
				uint64_t h = Derive::fnv("gp", text);
				hashes[i] = h;
				if (dump) texts[i - start] = text;
				if (!db) continue;
				std::string j;
				j.reserve(text.size() + 64);
				j += "{\"version\":6,\"graphicsPipelines\":{\"" + hex16(h) + "\":";
				for (size_t k = 0; k < text.size();)
				{
					if (text.compare(k, 2, "\"@") == 0) { j += "\"" + hash_of.at(text.substr(k + 2, 64)); k += 66; }
					else j += text[k++];
				}
				j += "}}";
				// the stream archive's raw entry: 16-byte header + deflate payload (as write_entry with
				// PAYLOAD_WRITE_COMPRESS_BIT would store it), compressed here on several threads
				mz_ulong bound = mz_compressBound(mz_ulong(j.size()));
				std::vector<uint8_t> &blob = blobs[i - start];
				blob.resize(16 + bound);
				mz_ulong zsize = bound;
				if (mz_compress2(blob.data() + 16, &zsize, (const unsigned char *)j.data(), mz_ulong(j.size()), MZ_BEST_SPEED) != MZ_OK) { blob.clear(); continue; }
				blob.resize(16 + zsize);
				uint32_t hdr[4] = { uint32_t(zsize), 2, 0, uint32_t(j.size()) }; // little-endian host
				memcpy(blob.data(), hdr, 16);
			}
		};
		std::vector<std::thread> pool_threads;
		for (unsigned t = 0; t < threads; t++) pool_threads.emplace_back(work);
		for (auto &t : pool_threads) t.join();
		if (dump)
			for (size_t i = start; i < end; i++) fprintf(dump, "%s\t%s\n", hex16(hashes[i]).c_str(), texts[i - start].c_str());
		if (db)
			for (size_t i = start; i < end; i++)
			{
				auto &blob = blobs[i - start];
				if (blob.empty() || !db->write_entry(RESOURCE_GRAPHICS_PIPELINE, hashes[i], blob.data(), blob.size(), PAYLOAD_WRITE_RAW_FOSSILIZE_DB_BIT))
				{ fprintf(stderr, "fozsynth derive: cannot write pipeline %zu\n", i); return 1; }
			}
	}
	if (!in_tier.empty() && tier.stale.empty()) // the first tier's graphics hashes (sorted); the compute pipelines go with it
	{
		std::vector<uint64_t> th;
		for (size_t i = 0; i < d.cand.size(); i++) if (in_tier[i]) th.push_back(hashes[i]);
		std::sort(th.begin(), th.end()); th.erase(std::unique(th.begin(), th.end()), th.end());
		const auto &c = tier.counts;
		std::string text = "# dota-2-launcher tier 1\n# pipelines=" + std::to_string(th.size()) + " of=" + std::to_string(c.total) +
		                   " static_rows=" + std::to_string(c.static_rows) + " static_unresolved=" + std::to_string(c.static_unresolved) +
		                   " flag_rows=" + std::to_string(c.flag_rows) + " flag_unresolved=" + std::to_string(c.flag_unresolved) + "\n";
		text.reserve(text.size() + th.size() * 17);
		for (uint64_t h : th) { text += hex16(h); text += '\n'; }
		write_lines(out_dir + "/tier.txt", text);
	}
	// compute pipelines (tag 7): the module and its layout, nothing else
	size_t compute_written = 0;
	if (db)
		for (int c : d.compute)
		{
			if (push_constants.count(c)) continue;
			compute_written++;
			std::string text = "{\"basePipelineHandle\":\"0000000000000000\",\"basePipelineIndex\":-1,\"flags\":0,\"layout\":\"" + hex16(d.layout(c, c)) +
			                   "\",\"stage\":{\"flags\":0,\"module\":\"" + hash_of.at(T(c)) + "\",\"name\":\"" + T(modules[c].entry) + "\",\"stage\":32}}";
			uint64_t h = Derive::fnv("cp", text);
			std::string j = "{\"version\":6,\"computePipelines\":{\"" + hex16(h) + "\":" + text + "}}";
			if (!db->write_entry(RESOURCE_COMPUTE_PIPELINE, h, j.data(), j.size(), PAYLOAD_WRITE_COMPRESS_BIT)) { fprintf(stderr, "fozsynth derive: cannot write compute pipeline\n"); return 1; }
		}
	if (db) fprintf(stderr, "invoker: compute pipelines in the database %zu (%zu with push constants left out)\n", compute_written, d.compute.size() - compute_written);
	if (db) db->flush();
	db.reset();
	if (dump && dump != stdout) fclose(dump);
	if (dump == stdout) fflush(stdout);

	// sibling groups for the spread passes: place of each pipeline in its group, groups in hash order
	{
		// place[i][col]: the pipeline's place in its group; gid[i][col]: which group (numbered in key order), so a
		// delta can count places among the new members of each group (docs/incremental-rebuild.md, "Spread passes
		// for the delta"); gid[i][4] numbers the shader pair (vertex, pixel module) for splitting a failing delta
		std::vector<std::array<int, 4>> place(d.cand.size());
		std::vector<std::array<int, 5>> gid(d.cand.size());
		auto rank = [&](int col, auto key) {
			std::map<decltype(key(d.cand[0])), std::vector<size_t>> g;
			for (size_t i = 0; i < d.cand.size(); i++) g[key(d.cand[i])].push_back(i);
			size_t largest = 0;
			int id = 0;
			for (auto &e : g)
			{
				std::sort(e.second.begin(), e.second.end(), [&](size_t a, size_t b) { return hashes[a] < hashes[b]; });
				for (size_t k = 0; k < e.second.size(); k++) { place[e.second[k]][col] = int(k + 1); gid[e.second[k]][col] = id; }
				largest = std::max(largest, e.second.size());
				id++;
			}
			return std::make_pair(g.size(), largest);
		};
		{
			std::map<std::pair<int, int>, int> pairs;
			for (size_t i = 0; i < d.cand.size(); i++)
				gid[i][4] = pairs.emplace(std::make_pair(d.cand[i].v, d.cand[i].p), int(pairs.size())).first->second;
			if (set_path) // the shader pairs by id, for a quarantine (vertex sha256, pixel sha256 or "-")
			{
				std::vector<std::string> lines(pairs.size());
				for (auto &x : pairs) lines[x.second] = std::to_string(x.second) + "\t" + T(x.first.first) + "\t" + (x.first.second == Derive::VONLY ? std::string("-") : T(x.first.second)) + "\n";
				std::string text;
				for (auto &l : lines) text += l;
				write_lines(out_dir + "/pairs.tsv", text);
			}
		}
		auto m = rank(0, [&](const Derive::Cand &c) { return std::make_tuple(c.v, c.p, c.o); });
		auto f = rank(1, [&](const Derive::Cand &c) {
			const Out &o = outs_[c.o];
			std::vector<int> k = { c.v, c.p, c.vi };
			for (int x : o.fmts) k.push_back(x != 0);
			k.push_back(-1);
			for (auto &b : o.blends) { k.insert(k.end(), b.begin(), b.end()); k.push_back(-2); }
			k.push_back(S(o.topo));
			return k;
		});
		auto b = rank(2, [&](const Derive::Cand &c) { return std::make_tuple(c.v, c.p, c.vi, S(outs_[c.o].topo), int(outs_[c.o].fmts.size())); });
		auto v = rank(3, [&](const Derive::Cand &c) { return std::make_tuple(c.v, c.p, S(outs_[c.o].topo), int(outs_[c.o].fmts.size())); });
		std::string text, htext;
		text.reserve(d.cand.size() * 28);
		for (size_t i = 0; i < d.cand.size(); i++)
		{
			text += hex16(hashes[i]);
			for (int k = 0; k < 4; k++) { text += '\t'; text += std::to_string(place[i][k]); }
			for (int k = 0; k < 5; k++) { text += '\t'; text += std::to_string(gid[i][k]); }
			text += '\n';
			if (want_hashes) { htext += hex16(hashes[i]); htext += '\n'; }
		}
		write_lines(out_dir + "/groups.tsv", text);
		if (want_hashes) write_lines(out_dir + "/hashes.txt", htext);
		if (set_path) // the installed-list format (docs/incremental-rebuild.md, "Installed list"): sorted g and c lines
		{
			std::vector<uint64_t> g(hashes), c;
			for (int m : d.compute)
			{
				// the list's compute hash names the module by its SHA-256 like the graphics hash (the database's
				// compute hash uses Fossilize's module hash, which needs the SPIR-V)
				std::string ctext = "{\"basePipelineHandle\":\"0000000000000000\",\"basePipelineIndex\":-1,\"flags\":0,\"layout\":\"" + hex16(d.layout(m, m)) +
				                    "\",\"stage\":{\"flags\":0,\"module\":\"@" + T(m) + "\",\"name\":\"" + T(modules[m].entry) + "\",\"stage\":32}}";
				c.push_back(Derive::fnv("cp", ctext));
			}
			std::sort(g.begin(), g.end()); g.erase(std::unique(g.begin(), g.end()), g.end());
			std::sort(c.begin(), c.end()); c.erase(std::unique(c.begin(), c.end()), c.end());
			std::string st;
			st.reserve((g.size() + c.size()) * 19 + 256);
			st += "# dota-2-launcher installed set 1\n# pipelines=" + std::to_string(g.size() + c.size()) + " modules=" + std::to_string(used.size()) + "\n";
			for (uint64_t h : g) { st += "g "; st += hex16(h); st += '\n'; }
			for (uint64_t h : c) { st += "c "; st += hex16(h); st += '\n'; }
			write_lines(set_path, st);
		}
		fprintf(stderr, "invoker: sibling groups m %zu (largest %zu), f %zu (%zu), b %zu (%zu), v %zu (%zu)\n",
		        m.first, m.second, f.first, f.second, b.first, b.second, v.first, v.second);
	}
	size_t set_layouts = 0, pipeline_layouts = 0;
	for (auto &r : d.records) (r.tag == 2 ? set_layouts : pipeline_layouts)++;
	printf("%zu pipelines written, %zu modules, %zu set layouts, %zu pipeline layouts in %.1f s%s\n", d.cand.size() + (spv ? compute_written : d.compute.size()), used.size(),
	       set_layouts, pipeline_layouts, seconds_since(t0), spv ? "" : " (no database: --spv not given)");
	return 0;
}

} // namespace inv

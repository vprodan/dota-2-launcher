// The shader-quality rules of Invoker's derivation (src/invoker.cpp), as small functions of plain facts so that
// `make -C src test` can check them on fixture shader descriptions (src/tests/rules.cpp) without an export.
// docs/FINDINGS.md 2026-11-25, "Why fozsynth derive --quality 1 loses coverage", and docs/shader-cache.md,
// "Shader quality levels". Also the first tier's table reader, matching rule and stale check (src/invoker-tier.txt;
// docs/FINDINGS.md 2026-11-26, "The first tier in the app").
#pragma once
#include <algorithm>
#include <set>
#include <string>
#include <tuple>
#include <utility>
#include <vector>

namespace invoker_rules {

// other_pairs (engine-drawn families: panorama, ui, fsr_upscale, blur, ...): a fixed setting such as
// S_SHADER_QUALITY = the user's level is required of a static combo when the combo sets the key, or when the wanted
// value is not the default and the shader FILE has the key at all. A file without the key has one variant for every
// level and is never filtered by it (before 2026-11-25 such files were dropped at quality 1).
inline bool fixed_ok(bool combo_has_key, bool file_has_key, bool want_is_default, bool value_is_want)
{
	if ((combo_has_key || (!want_is_default && file_has_key)) && !value_is_want) return false;
	return true;
}

// What rt_ok knows about one static combo's run-time keys (the mesh path: hero, global_lit_simple, ...).
struct Combo
{
	bool tools = false;            // S_TOOLS_ENABLED set
	bool file_has_quality = false; // the file has S_SHADER_QUALITY
	bool quality_is_want = true;   // the combo's S_SHADER_QUALITY (0 when absent) is the user's level
	bool quality_is_zero = true;   // the combo's S_SHADER_QUALITY is 0 (or absent)
	bool file_has_fwd = false, file_has_depth = false;
	bool fwd = false, depth = false, deferred = false; // S_MODE_FORWARD / S_MODE_DEPTH / S_MODE_DEFERRED set
};

// The pass rule. At quality 0 (want_zero) it is the rule of 2026-11-24: the combo's quality is the user's, and a
// file with forward or depth pass keys is drawn with one of them set. At a higher level the game also draws
// - the quality-0 combo of a depth pass, which has no quality-1 variant (shadow maps, the depth pre-pass), and
// - the deferred path: S_MODE_DEFERRED combos (global_lit_simple) and combos with no pass key set (hero).
// The narrowest rule that keeps the measured coverage (docs/FINDINGS.md 2026-11-25, "Narrowing the quality-1 pass
// rule") is what this function accepts at quality 1.
inline bool pass_ok(const Combo &c, bool want_zero)
{
	if (c.tools) return false;
	bool any_mode = c.file_has_fwd || c.file_has_depth;
	bool set_mode = (c.file_has_fwd && c.fwd) || (c.file_has_depth && c.depth);
	if (want_zero)
	{
		if (c.file_has_quality && !c.quality_is_want) return false;
		return !any_mode || set_mode;
	}
	if (c.file_has_quality && !c.quality_is_want)
	{
		// a quality-0 combo is drawn at quality 1 only as a depth pass (accepting every non-forward one instead adds
		// 268,558 pipelines and no hit; accepting none loses 1,406 of 19,689 key pipelines)
		if (!(c.quality_is_zero && c.depth && !c.fwd)) return false;
	}
	// forward, depth, deferred and no pass key are all drawn at quality 1 (without the no-pass-key combos 4,517 key
	// pipelines are lost; allowing them only in files without S_MODE_DEFERRED still loses 19)
	return true;
}
// The vertex and pixel combos of one pair still agree on S_SHADER_QUALITY at quality 1 (dropping that agreement, as
// the research scratch rule did, gives the identical set).

// multiblend's pixel shaders go through the material path only at quality 1 (other_pairs would pair all 3,276 of
// its quality-1 static combos: 26,153 modules for no measured coverage); at quality 0 it stays in other_pairs.
inline bool skip_multiblend_in_other_pairs(bool want_zero) { return !want_zero; }

// ---- The first tier (src/invoker-tier.txt; docs/shader-cache.md, "The first tier") ----
// The tier table decides the build order only: the pipelines it selects are built and installed first, the rest after
// them in the same rebuild. It never drops a pipeline, and it is not part of the cache stamp.

// One list of value names as the table and the matcher compare it: sorted, a value that is 0 left out (absent is 0),
// "=1" left out for statics (the export writes a static that is 1 without its value), "-" for none.
inline std::string tier_canon(const std::string &list, bool statics)
{
	std::vector<std::string> out;
	size_t a = 0;
	while (a <= list.size())
	{
		size_t b = list.find(',', a);
		if (b == std::string::npos) b = list.size();
		std::string t = list.substr(a, b - a);
		a = b + 1;
		while (!t.empty() && t.back() == ' ') t.pop_back();
		while (!t.empty() && t.front() == ' ') t.erase(0, 1);
		if (t.empty() || t == "-") continue;
		size_t eq = t.find('=');
		std::string k = eq == std::string::npos ? t : t.substr(0, eq), v = eq == std::string::npos ? "1" : t.substr(eq + 1);
		if (v.empty()) v = "1";
		if (v == "0") continue;
		out.push_back(statics && v == "1" ? k : k + "=" + v);
	}
	std::sort(out.begin(), out.end());
	out.erase(std::unique(out.begin(), out.end()), out.end());
	std::string s;
	for (auto &t : out) s += (s.empty() ? "" : ",") + t;
	return s.empty() ? "-" : s;
}

// The names of a canonical list without their values ("S_DETAIL=2,S_FOW" -> S_DETAIL, S_FOW), for resolving a row.
inline std::vector<std::string> tier_keys(const std::string &canon)
{
	std::vector<std::string> out;
	if (canon == "-") return out;
	size_t a = 0;
	while (a <= canon.size())
	{
		size_t b = canon.find(',', a);
		if (b == std::string::npos) b = canon.size();
		std::string t = canon.substr(a, b - a);
		a = b + 1;
		if (!t.empty()) out.push_back(t.substr(0, t.find('=')));
	}
	return out;
}

// One row of the table. `static`: vs_shader / ps_shader are "family stage" ("hero vs"), vs / ps their statics.
// `flags`: family is the vertex shader's family, vs / ps the dynamic flags of the two stages.
struct TierRow
{
	bool is_static = false;
	std::string family, vs_shader, ps_shader, vs, ps;
};

// Reads one line into `row`; false for a comment, a blank line or a malformed line (`malformed` set for the last).
inline bool tier_parse_line(const std::string &raw, TierRow &row, bool &malformed)
{
	malformed = false;
	std::string line = raw;
	while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) line.pop_back();
	if (line.empty() || line[0] == '#') return false;
	std::vector<std::string> f;
	size_t a = 0;
	while (true)
	{
		size_t b = line.find('\t', a);
		f.push_back(line.substr(a, b == std::string::npos ? std::string::npos : b - a));
		if (b == std::string::npos) break;
		a = b + 1;
	}
	auto stage_ok = [](const std::string &s, const char *stage) {
		size_t sp = s.rfind(' ');
		return sp != std::string::npos && sp > 0 && s.substr(sp + 1) == stage;
	};
	row = TierRow();
	if (f.size() == 5 && f[0] == "static" && stage_ok(f[1], "vs") && stage_ok(f[3], "ps"))
	{
		row.is_static = true;
		row.vs_shader = f[1]; row.ps_shader = f[3];
		row.family = f[1].substr(0, f[1].rfind(' '));
		row.vs = tier_canon(f[2], true); row.ps = tier_canon(f[4], true);
		return true;
	}
	if (f.size() == 4 && f[0] == "flags" && !f[1].empty() && f[1].find(' ') == std::string::npos)
	{
		row.family = f[1];
		row.vs = tier_canon(f[2], false); row.ps = tier_canon(f[3], false);
		return true;
	}
	malformed = true;
	return false;
}

// What the matcher knows of one shader module: every configuration it is used in (a module is shared by several
// (static, dynamic) configurations), as ids: `statics` the (shader, statics) keys, `flags` the (vertex family, flags)
// keys (for a pixel module only the flags part counts). `described` is false for a module without a configuration.
struct TierModule
{
	bool described = false;
	std::vector<int> statics;
	std::vector<std::pair<int, int>> flags;
};

// Rule 7 of the 2026-11-26 hand-over: a pipeline is in the first tier when ANY configuration of its vertex module and
// ANY of its pixel module give a `static` row, and any give a `flags` row (under the vertex configuration's family).
// Vertex-only pipelines and modules without a description are always in the first tier.
inline bool tier_keep(bool vertex_only, const TierModule &v, const TierModule &p, const std::set<std::pair<int, int>> &static_rows,
                      const std::set<std::tuple<int, int, int>> &flag_rows)
{
	if (vertex_only || !v.described || !p.described) return true;
	bool st = false;
	for (int a : v.statics)
	{
		for (int b : p.statics) if (static_rows.count({ a, b })) { st = true; break; }
		if (st) break;
	}
	if (!st) return false;
	for (auto &a : v.flags)
		for (auto &b : p.flags)
			if (flag_rows.count(std::make_tuple(a.first, a.second, b.second))) return true;
	return false;
}

// The stale-table check (point 6 of the hand-over): a table whose rows mostly no longer resolve (more than a fifth of
// a kind), or a tier that comes out empty or larger than half the set, is not used: the rebuild then builds the full
// set in one step, in today's order. nullptr when the tier can be used, else why not.
struct TierCounts
{
	size_t static_rows = 0, static_unresolved = 0, flag_rows = 0, flag_unresolved = 0, kept = 0, total = 0;
};
inline const char *tier_stale(const TierCounts &c)
{
	if (c.static_rows == 0 || c.flag_rows == 0) return "the table has no rows of a kind";
	if (c.static_unresolved * 5 > c.static_rows) return "more than a fifth of the static rows name shaders or statics this game does not have";
	if (c.flag_unresolved * 5 > c.flag_rows) return "more than a fifth of the flag rows name shaders or flags this game does not have";
	if (c.kept == 0) return "the first tier is empty";
	if (c.kept * 2 > c.total) return "the first tier is larger than half the set";
	return nullptr;
}

} // namespace invoker_rules

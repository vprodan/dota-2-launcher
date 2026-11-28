// Tests of Invoker's shader-quality rules and tier table rules (src/invoker-rules.h) on fixtures: a few static combos
// of made-up files with the keys the real ones have, and tier table rows. `make -C src test` (or `make -C src
// bin/tests/rules-tests` alone). No export, no game.
#include "../invoker-rules.h"
#include <cstdio>
#include <cstring>
#include <map>
#include <set>
#include <string>

using namespace invoker_rules;
static int failures = 0, checks = 0;
static void check(bool ok, const char *what, int line)
{
	checks++;
	if (!ok) { failures++; printf("FAIL %s (tests/rules.cpp:%d)\n", what, line); }
}
#define CHECK(x, what) check((x), what, __LINE__)

// A fixture shader file: the static keys it has; a combo: the values it sets (absent = 0).
struct File { std::set<std::string> keys; };
using ComboValues = std::map<std::string, int>;
static int value(const ComboValues &c, const char *k) { auto it = c.find(k); return it == c.end() ? 0 : it->second; }

// other_pairs' filter for S_SHADER_QUALITY at `want`, as invoker.cpp calls it.
static bool other_ok(const File &f, const ComboValues &c, int want)
{
	return fixed_ok(c.count("S_SHADER_QUALITY") > 0, f.keys.count("S_SHADER_QUALITY") > 0, want == 0, value(c, "S_SHADER_QUALITY") == want);
}

// rt_ok's facts for a combo of `f` at `want`.
static bool mesh_ok(const File &f, const ComboValues &c, int want)
{
	Combo x;
	x.tools = value(c, "S_TOOLS_ENABLED") != 0;
	x.file_has_quality = f.keys.count("S_SHADER_QUALITY") > 0;
	x.quality_is_want = value(c, "S_SHADER_QUALITY") == want;
	x.quality_is_zero = value(c, "S_SHADER_QUALITY") == 0;
	x.file_has_fwd = f.keys.count("S_MODE_FORWARD") > 0;
	x.file_has_depth = f.keys.count("S_MODE_DEPTH") > 0;
	x.fwd = value(c, "S_MODE_FORWARD") != 0;
	x.depth = value(c, "S_MODE_DEPTH") != 0;
	x.deferred = value(c, "S_MODE_DEFERRED") != 0;
	return pass_ok(x, want == 0);
}

int main()
{
	// other_pairs: panorama has no quality setting; blur has one
	File panorama{ { "S_MODE_FORWARD" } }, blur{ { "S_SHADER_QUALITY" } };
	CHECK(other_ok(panorama, {}, 0), "a file without the quality key passes at quality 0");
	CHECK(other_ok(panorama, {}, 1), "a file without the quality key passes at quality 1 (the 2026-11-25 bug dropped it)");
	CHECK(other_ok(blur, {}, 0), "the quality-0 combo of a file with the key passes at quality 0");
	CHECK(!other_ok(blur, {}, 1), "the quality-0 combo of a file with the key is dropped at quality 1");
	CHECK(other_ok(blur, { { "S_SHADER_QUALITY", 1 } }, 1), "the quality-1 combo passes at quality 1");
	CHECK(!other_ok(blur, { { "S_SHADER_QUALITY", 1 } }, 0), "the quality-1 combo is dropped at quality 0");
	// the same rule for S_TOOLS_ENABLED (want 0): only a combo that sets it is dropped
	CHECK(fixed_ok(false, true, true, true), "a tools key not set passes");
	CHECK(!fixed_ok(true, true, true, false), "a tools key set is dropped");

	// the mesh path: hero and global_lit_simple have quality and pass keys
	File hero{ { "S_SHADER_QUALITY", "S_MODE_FORWARD", "S_MODE_DEPTH" } };
	File gls{ { "S_SHADER_QUALITY", "S_MODE_FORWARD", "S_MODE_DEPTH", "S_MODE_DEFERRED" } };
	File unlit{ { "S_MODE_FORWARD" } };
	// quality 0: the rule of 2026-11-24, unchanged
	CHECK(mesh_ok(hero, { { "S_MODE_FORWARD", 1 } }, 0), "q0: forward combo");
	CHECK(mesh_ok(hero, { { "S_MODE_DEPTH", 1 } }, 0), "q0: depth combo");
	CHECK(!mesh_ok(hero, {}, 0), "q0: no pass key is not drawn");
	CHECK(!mesh_ok(gls, { { "S_MODE_DEFERRED", 1 } }, 0), "q0: deferred is not drawn");
	CHECK(!mesh_ok(hero, { { "S_MODE_FORWARD", 1 }, { "S_SHADER_QUALITY", 1 } }, 0), "q0: a quality-1 combo is not drawn");
	CHECK(!mesh_ok(hero, { { "S_MODE_FORWARD", 1 }, { "S_TOOLS_ENABLED", 1 } }, 0), "q0: tools combos never");
	CHECK(mesh_ok(unlit, { { "S_MODE_FORWARD", 1 } }, 0), "q0: a file without quality");
	// quality 1
	CHECK(mesh_ok(hero, { { "S_MODE_FORWARD", 1 }, { "S_SHADER_QUALITY", 1 } }, 1), "q1: forward quality-1 combo");
	CHECK(!mesh_ok(hero, { { "S_MODE_FORWARD", 1 } }, 1), "q1: the forward quality-0 combo is not drawn");
	CHECK(mesh_ok(hero, { { "S_MODE_DEPTH", 1 } }, 1), "q1: the quality-0 depth combo is drawn (no quality-1 variant)");
	CHECK(mesh_ok(gls, { { "S_MODE_DEFERRED", 1 }, { "S_SHADER_QUALITY", 1 } }, 1), "q1: deferred quality-1 combo");
	CHECK(!mesh_ok(gls, { { "S_MODE_DEFERRED", 1 } }, 1), "q1: a deferred quality-0 combo is not drawn (only depth passes keep quality 0)");
	CHECK(!mesh_ok(hero, {}, 1), "q1: a quality-0 combo with no pass key is not drawn");
	CHECK(mesh_ok(hero, { { "S_SHADER_QUALITY", 1 } }, 1), "q1: hero with no pass key (the deferred path)");
	CHECK(!mesh_ok(hero, { { "S_MODE_DEPTH", 1 }, { "S_TOOLS_ENABLED", 1 } }, 1), "q1: tools combos never");
	CHECK(mesh_ok(unlit, { { "S_MODE_FORWARD", 1 } }, 1), "q1: a file without quality");

	CHECK(!skip_multiblend_in_other_pairs(true) && skip_multiblend_in_other_pairs(false), "multiblend leaves other_pairs at quality 1 only");

	// ---- the first tier: the table reader ----
	CHECK(tier_canon("S_B,S_A=1,S_C=2,S_D=0,", true) == "S_A,S_B,S_C=2", "statics: sorted, =1 and zeros dropped");
	CHECK(tier_canon("D_X=1,D_Y=0", false) == "D_X=1", "flags keep =1, drop zeros");
	CHECK(tier_canon("", true) == "-" && tier_canon("-", false) == "-" && tier_canon("S_Z=0", true) == "-", "none is -");
	{
		std::vector<std::string> k = tier_keys("S_DETAIL=2,S_FOW");
		CHECK(k.size() == 2 && k[0] == "S_DETAIL" && k[1] == "S_FOW", "row names without values");
	}
	TierRow row;
	bool bad = false;
	CHECK(tier_parse_line("static\thero vs\tS_ALPHA_TEST,S_ENABLE_WIND\thero ps\tS_DETAIL=2,S_MASKS_1\n", row, bad) && row.is_static &&
	      row.vs_shader == "hero vs" && row.ps_shader == "hero ps" && row.family == "hero" && row.vs == "S_ALPHA_TEST,S_ENABLE_WIND" && row.ps == "S_DETAIL=2,S_MASKS_1",
	      "a static row");
	CHECK(tier_parse_line("static\tbloom_dota vs\t-\tfxaa ps\t-", row, bad) && row.vs == "-" && row.ps_shader == "fxaa ps", "a static row with other families and no statics");
	CHECK(tier_parse_line("flags\thero\tD_BLEND_WEIGHT_COUNT=4\tD_COLOR_WARP=1", row, bad) && !row.is_static && row.family == "hero" &&
	      row.vs == "D_BLEND_WEIGHT_COUNT=4" && row.ps == "D_COLOR_WARP=1", "a flags row");
	CHECK(!tier_parse_line("# dota-2-launcher tier tables 1", row, bad) && !bad, "a comment is no row");
	CHECK(!tier_parse_line("", row, bad) && !bad, "a blank line is no row");
	CHECK(!tier_parse_line("static\thero_vulkan_50_vs.vcs\t-\thero_vulkan_50_ps.vcs\t-", row, bad) && bad, "file names instead of family + stage: malformed");
	CHECK(!tier_parse_line("flags\thero\t-", row, bad) && bad, "a short row: malformed");
	{
		// the shipped table: every line is a comment or a row, sorted, and the header's counts hold
		FILE *f = fopen("invoker-tier.txt", "r");
		CHECK(f != nullptr, "src/invoker-tier.txt can be read (make -C src test runs in src/)");
		size_t st = 0, fl = 0, malformed = 0, want_st = 0, want_fl = 0;
		bool magic = false, sorted = true, placeholder = false;
		std::string prev[2]; // per kind: the static rows first, then the flag rows, each sorted
		char line[16384];
		while (f && fgets(line, sizeof line, f))
		{
			std::string l(line);
			if (l.rfind("# dota-2-launcher tier tables 1", 0) == 0) magic = true;
			if (l.find("<manifest id>") != std::string::npos) placeholder = true;
			if (l.rfind("# rows: ", 0) == 0) sscanf(l.c_str(), "# rows: static %zu, flags %zu", &want_st, &want_fl);
			bool b = false;
			if (!tier_parse_line(l, row, b)) { if (b) malformed++; continue; }
			(row.is_static ? st : fl)++;
			if (!row.is_static && st != want_st) sorted = false; // a flag row before the last static row
			std::string &p = prev[row.is_static ? 0 : 1];
			if (!p.empty() && l < p) sorted = false;
			p = l;
		}
		if (f) fclose(f);
		CHECK(magic && placeholder, "the table names its format and a <manifest id> placeholder, not a real id");
		CHECK(malformed == 0, "no malformed line in the shipped table");
		CHECK(st == want_st && fl == want_fl && st > 1000 && fl > 500, "the header's row counts are the file's");
		CHECK(sorted, "the rows are sorted");
	}

	// ---- the first tier: the matching rule (rule 7) on ids ----
	// static keys: 1 = hero vs A, 2 = hero vs B, 11 = hero ps P, 12 = hero ps Q; families: 100 = hero; flags: 201 vs, 301 ps
	std::set<std::pair<int, int>> A = { { 1, 11 } };
	std::set<std::tuple<int, int, int>> B = { std::make_tuple(100, 201, 301) };
	TierModule vA{ true, { 1 }, { { 100, 201 } } }, vB{ true, { 2 }, { { 100, 201 } } }, pP{ true, { 11 }, { { 100, 301 } } };
	TierModule pPotherFlags{ true, { 11 }, { { 100, 302 } } }, none;
	TierModule vShared{ true, { 2, 1 }, { { 100, 200 }, { 100, 201 } } }; // a module shared by two configurations
	CHECK(tier_keep(false, vA, pP, A, B), "static row and flags row: first tier");
	CHECK(!tier_keep(false, vB, pP, A, B), "no static row: second tier");
	CHECK(!tier_keep(false, vA, pPotherFlags, A, B), "no flags row: second tier");
	CHECK(tier_keep(false, vShared, pP, A, B), "a shared module: any configuration gives the rows");
	CHECK(tier_keep(true, vB, none, A, B), "vertex-only pipelines are always in the first tier");
	CHECK(tier_keep(false, none, pP, A, B) && tier_keep(false, vB, none, A, B), "a module without a description: first tier");
	{
		// the static row and the flags row may come from different configurations of the same modules
		TierModule v2{ true, { 1, 2 }, { { 100, 201 } } };
		std::set<std::pair<int, int>> A2 = { { 2, 11 } };
		CHECK(tier_keep(false, v2, pP, A2, B), "rows from different configurations still match (rule 7 is per kind)");
		CHECK(!tier_keep(false, v2, pP, A2, {}), "no flags row at all: second tier");
	}

	// ---- the first tier: the stale-table fallback ----
	TierCounts c;
	c.static_rows = 100; c.flag_rows = 50; c.kept = 200; c.total = 1000;
	CHECK(tier_stale(c) == nullptr, "a table that resolves and a fifth of the set: used");
	c.static_unresolved = 20; CHECK(tier_stale(c) == nullptr, "a fifth of the static rows unresolved: still used");
	c.static_unresolved = 21; CHECK(tier_stale(c) != nullptr, "more than a fifth of the static rows unresolved: stale");
	c.static_unresolved = 0; c.flag_unresolved = 11; CHECK(tier_stale(c) != nullptr, "more than a fifth of the flag rows unresolved: stale");
	c.flag_unresolved = 0; c.kept = 0; CHECK(tier_stale(c) != nullptr, "an empty tier: stale");
	c.kept = 501; CHECK(tier_stale(c) != nullptr, "a tier over half the set: stale");
	c.kept = 500; CHECK(tier_stale(c) == nullptr, "exactly half: used");
	c.static_rows = 0; CHECK(tier_stale(c) != nullptr, "a table without static rows: stale");

	printf("%s  invoker rules: %d checks, %d failed\n", failures ? "FAIL" : "ok  ", checks, failures);
	return failures ? 1 : 0;
}

// fozmodules: list every shader module in a Fossilize database (.foz) with the SHA-256 of its
// SPIR-V code, so captured modules can be matched against SPIR-V files extracted elsewhere.
//
// Output (tab-separated, one line per module, in database order):
//   sha256_hex  code_size_bytes  fossilize_hash_hex  pipeline_stages_using_it
// followed by one "#" totals line (modules, modules used, graphics pipelines, compute pipelines).
// Stage counts cover every graphics and compute pipeline in the file (0 = unused).
//
// Build (x86_64, against vendor/Fossilize/build-x86_64): make -C src bin/fozmodules
//   xcrun --sdk macosx clang++ -arch x86_64 -mmacosx-version-min=12.0 -std=gnu++14 -O2
//     -fno-exceptions -pthread -Ivendor/Fossilize -Ivendor/Fossilize/khronos
//     -Ivendor/Fossilize/rapidjson/include src/fozmodules.cpp
//     vendor/Fossilize/build-x86_64/libfossilize.a vendor/Fossilize/build-x86_64/libminiz.a
//     -o src/bin/fozmodules
// Usage: fozmodules <capture.foz>

#include "fossilize.hpp"
#include "fossilize_db.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <inttypes.h>
#include <stdio.h>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

using namespace Fossilize;

struct Module
{
	std::string sha;
	size_t size = 0;
	unsigned uses = 0;
};

template <typename T>
static T fake(Hash h) { return (T)(uintptr_t)h; }

struct Lister : StateCreatorInterface
{
	std::vector<Hash> order;
	std::unordered_map<Hash, Module> modules;
	unsigned graphics = 0, compute = 0, unknown_refs = 0;

	void use(VkShaderModule m)
	{
		auto it = modules.find((Hash)(uintptr_t)m);
		if (it != modules.end())
			it->second.uses++;
		else
			unknown_refs++;
	}

	bool enqueue_create_sampler(Hash h, const VkSamplerCreateInfo *, VkSampler *s) override
	{ *s = fake<VkSampler>(h); return true; }
	bool enqueue_create_descriptor_set_layout(Hash h, const VkDescriptorSetLayoutCreateInfo *, VkDescriptorSetLayout *l) override
	{ *l = fake<VkDescriptorSetLayout>(h); return true; }
	bool enqueue_create_pipeline_layout(Hash h, const VkPipelineLayoutCreateInfo *, VkPipelineLayout *l) override
	{ *l = fake<VkPipelineLayout>(h); return true; }
	bool enqueue_create_render_pass(Hash h, const VkRenderPassCreateInfo *, VkRenderPass *r) override
	{ *r = fake<VkRenderPass>(h); return true; }
	bool enqueue_create_render_pass2(Hash h, const VkRenderPassCreateInfo2 *, VkRenderPass *r) override
	{ *r = fake<VkRenderPass>(h); return true; }
	bool enqueue_create_raytracing_pipeline(Hash h, const VkRayTracingPipelineCreateInfoKHR *, VkPipeline *p) override
	{ *p = fake<VkPipeline>(h); return true; }

	bool enqueue_create_shader_module(Hash h, const VkShaderModuleCreateInfo *ci, VkShaderModule *m) override
	{
		*m = fake<VkShaderModule>(h);
		if (modules.count(h))
			return true;
		unsigned char d[CC_SHA256_DIGEST_LENGTH];
		CC_SHA256(ci->pCode, (CC_LONG)ci->codeSize, d);
		char hex[2 * CC_SHA256_DIGEST_LENGTH + 1];
		for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++)
			snprintf(hex + 2 * i, 3, "%02x", d[i]);
		Module &mod = modules[h];
		mod.sha = hex;
		mod.size = ci->codeSize;
		order.push_back(h);
		return true;
	}

	bool enqueue_create_graphics_pipeline(Hash h, const VkGraphicsPipelineCreateInfo *ci, VkPipeline *p) override
	{
		*p = fake<VkPipeline>(h);
		graphics++;
		for (uint32_t i = 0; i < ci->stageCount; i++)
			use(ci->pStages[i].module);
		return true;
	}

	bool enqueue_create_compute_pipeline(Hash h, const VkComputePipelineCreateInfo *ci, VkPipeline *p) override
	{
		*p = fake<VkPipeline>(h);
		compute++;
		use(ci->stage.module);
		return true;
	}
};

static bool parse_tag(DatabaseInterface *db, StateReplayer &rep, Lister &l, ResourceTag tag)
{
	size_t n = 0;
	if (!db->get_hash_list_for_resource_tag(tag, &n, nullptr))
		return false;
	std::vector<Hash> hashes(n);
	if (!db->get_hash_list_for_resource_tag(tag, &n, hashes.data()))
		return false;
	std::vector<uint8_t> blob;
	for (Hash h : hashes)
	{
		size_t size = 0;
		if (!db->read_entry(tag, h, &size, nullptr, 0))
			return false;
		blob.resize(size);
		if (!db->read_entry(tag, h, &size, blob.data(), 0))
			return false;
		if (!rep.parse(l, db, blob.data(), blob.size()))
			fprintf(stderr, "fozmodules: failed to parse tag %d hash %016" PRIx64 "\n", tag, h);
	}
	return true;
}

int main(int argc, char **argv)
{
	if (argc != 2)
	{
		fprintf(stderr, "usage: fozmodules <capture.foz>\n");
		return 2;
	}
	std::unique_ptr<DatabaseInterface> db(create_database(argv[1], DatabaseMode::ReadOnly));
	if (!db || !db->prepare())
	{
		fprintf(stderr, "fozmodules: cannot open %s\n", argv[1]);
		return 1;
	}

	Lister l;
	StateReplayer rep;
	static const ResourceTag tags[] = {
		RESOURCE_SAMPLER, RESOURCE_DESCRIPTOR_SET_LAYOUT, RESOURCE_PIPELINE_LAYOUT,
		RESOURCE_SHADER_MODULE, RESOURCE_RENDER_PASS, RESOURCE_GRAPHICS_PIPELINE, RESOURCE_COMPUTE_PIPELINE,
	};
	for (ResourceTag t : tags)
		if (!parse_tag(db.get(), rep, l, t))
		{
			fprintf(stderr, "fozmodules: failed reading tag %d\n", t);
			return 1;
		}

	unsigned used = 0;
	for (Hash h : l.order)
	{
		const Module &m = l.modules[h];
		if (m.uses)
			used++;
		printf("%s\t%zu\t%016" PRIx64 "\t%u\n", m.sha.c_str(), m.size, h, m.uses);
	}
	printf("# modules=%zu used=%u graphics_pipelines=%u compute_pipelines=%u\n",
	       l.order.size(), used, l.graphics, l.compute);
	if (l.unknown_refs)
		fprintf(stderr, "fozmodules: %u pipeline stages reference modules not in the file\n", l.unknown_refs);
	return 0;
}

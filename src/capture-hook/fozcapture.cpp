// fozcapture: record the Vulkan objects Dota 2 creates (samplers, layouts, shader modules, render
// passes, pipelines) into a Fossilize database: the answer keys that `fozsynth learn` builds the
// built-in engine table from (src/invoker-engine.txt) and that the coverage scorer checks a derived set against.
//
// The game has no Vulkan loader, so Fossilize's own layer cannot be used; this library feeds
// Fossilize's StateRecorder from interposed Vulkan entry points.
//
// EXPERIMENTS ONLY (not part of the app): loaded by
// experiments/bench.sh (INJECT=...), i.e. Steam offline, network blocked, -insecure. It only observes; every call is passed to MoltenVK unchanged.
// Output: $HOOK_OUT/capture.foz and $HOOK_OUT/fozcapture.log. Inactive if HOOK_OUT is not set.
// Build: make experiments   (or make -C src/capture-hook; needs vendor/Fossilize built for x86_64)
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vulkan/vulkan.h>

#include "fossilize.hpp"
#include "fossilize_db.hpp"

extern "C" {
VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vk_icdGetInstanceProcAddr(VkInstance instance, const char* name);
// MoltenVK's runtime configuration call (the game uses it; the struct is logged as raw bytes
// and decoded offline against MoltenVK's mvk_config.h).
VKAPI_ATTR VkResult VKAPI_CALL vkSetMoltenVKConfigurationMVK(VkInstance instance, const void* config, size_t* size);
}

namespace {
std::mutex lock;
FILE* logFile;
char outDir[1024]; // plain buffer: start() runs before C++ static constructors
Fossilize::StateRecorder* recorder;
Fossilize::DatabaseInterface* database;
VkApplicationInfo appInfo;
bool haveAppInfo;
std::string appName, engineName;
unsigned long counts[8], failures;
enum { Sampler, SetLayout, PipelineLayout, ShaderModule, RenderPass, Graphics, Compute };

void note(const char* format, ...) __attribute__((format(printf, 1, 2)));
void note(const char* format, ...) {
    if (!logFile) return;
    va_list args;
    va_start(args, format);
    vfprintf(logFile, format, args);
    va_end(args);
    fputc('\n', logFile);
    fflush(logFile);
}

void finish() {
    std::lock_guard<std::mutex> guard(lock);
    if (!recorder) return;
    delete recorder; // joins the writer thread
    recorder = nullptr;
    delete database;
    database = nullptr;
    note("closed: samplers=%lu set_layouts=%lu pipeline_layouts=%lu shader_modules=%lu render_passes=%lu "
         "graphics_pipelines=%lu compute_pipelines=%lu record_failures=%lu",
         counts[Sampler], counts[SetLayout], counts[PipelineLayout], counts[ShaderModule], counts[RenderPass],
         counts[Graphics], counts[Compute], failures);
}

__attribute__((constructor)) void start() {
    const char* dir = getenv("HOOK_OUT");
    if (!dir || !*dir) return;
    snprintf(outDir, sizeof outDir, "%s", dir);
    char logPath[1100];
    snprintf(logPath, sizeof logPath, "%s/fozcapture.log", outDir);
    logFile = fopen(logPath, "a");
    note("fozcapture loaded"); // the database is closed in hookDestroyDevice (no atexit: statics are gone by then)
}

VkResult hookCreateInstance(const VkInstanceCreateInfo* info, const VkAllocationCallbacks* alloc, VkInstance* instance) {
    VkResult result = vkCreateInstance(info, alloc, instance);
    if (logFile && result == VK_SUCCESS) {
        std::lock_guard<std::mutex> guard(lock);
        if (info->pApplicationInfo) {
            appInfo = *info->pApplicationInfo;
            appInfo.pNext = nullptr;
            appName = appInfo.pApplicationName ? appInfo.pApplicationName : "";
            engineName = appInfo.pEngineName ? appInfo.pEngineName : "";
            appInfo.pApplicationName = appName.c_str();
            appInfo.pEngineName = engineName.c_str();
            haveAppInfo = true;
            note("instance: app='%s' v%u engine='%s' v%u api=%#x flags=%#x", appName.c_str(), appInfo.applicationVersion,
                 engineName.c_str(), appInfo.engineVersion, appInfo.apiVersion, info->flags);
        }
        for (uint32_t i = 0; i < info->enabledExtensionCount; i++) note("instance extension: %s", info->ppEnabledExtensionNames[i]);
    }
    return result;
}

VkResult hookCreateDevice(VkPhysicalDevice gpu, const VkDeviceCreateInfo* info, const VkAllocationCallbacks* alloc, VkDevice* device) {
    VkResult result = vkCreateDevice(gpu, info, alloc, device);
    if (logFile && result == VK_SUCCESS) {
        std::lock_guard<std::mutex> guard(lock);
        for (uint32_t i = 0; i < info->enabledExtensionCount; i++) note("device extension: %s", info->ppEnabledExtensionNames[i]);
        for (const VkBaseInStructure* p = (const VkBaseInStructure*)info->pNext; p; p = p->pNext) note("device pNext sType: %d", p->sType);
        note("device pEnabledFeatures: %s", info->pEnabledFeatures ? "present" : "null");
        if (!recorder) {
            std::string path = std::string(outDir) + "/capture.foz";
            database = Fossilize::create_database(path.c_str(), Fossilize::DatabaseMode::OverWrite);
            recorder = new Fossilize::StateRecorder;
            recorder->set_database_enable_compression(true);
            recorder->set_database_enable_checksum(true);
            if (haveAppInfo && !recorder->record_application_info(appInfo)) note("record_application_info failed");
            bool featuresOk = true;
            if (info->pEnabledFeatures) featuresOk = recorder->record_physical_device_features(*info->pEnabledFeatures);
            else if (info->pNext) featuresOk = recorder->record_physical_device_features(info->pNext);
            if (!featuresOk) note("record_physical_device_features failed");
            recorder->init_recording_thread(database);
            note("recording to %s", path.c_str());
        } else {
            note("second device created; still recording into the first database");
        }
    }
    return result;
}

void hookDestroyDevice(VkDevice device, const VkAllocationCallbacks* alloc) {
    if (logFile) finish();
    vkDestroyDevice(device, alloc);
}

VkResult hookSetMvkConfig(VkInstance instance, const void* config, size_t* size) {
    if (logFile && config && size) {
        std::lock_guard<std::mutex> guard(lock);
        fprintf(logFile, "mvk_config_set size=%zu bytes=", *size);
        for (size_t i = 0; i < *size; i++) fprintf(logFile, "%02x", ((const unsigned char*)config)[i]);
        fputc('\n', logFile);
        fflush(logFile);
    }
    return vkSetMoltenVKConfigurationMVK(instance, config, size);
}

// Under the lock: finish() (another thread's vkDestroyDevice) deletes the recorder. The recorder holds its
// own lock for most of each record call anyway, so this adds little contention.
#define RECORD(kind, call) do { \
        std::lock_guard<std::mutex> guard(lock); \
        if (recorder) { bool ok = recorder->call; counts[kind]++; if (!ok) failures++; } \
    } while (0)

VkResult hookCreateSampler(VkDevice d, const VkSamplerCreateInfo* i, const VkAllocationCallbacks* a, VkSampler* o) {
    VkResult r = vkCreateSampler(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(Sampler, record_sampler(*o, *i));
    return r;
}
VkResult hookCreateSetLayout(VkDevice d, const VkDescriptorSetLayoutCreateInfo* i, const VkAllocationCallbacks* a, VkDescriptorSetLayout* o) {
    VkResult r = vkCreateDescriptorSetLayout(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(SetLayout, record_descriptor_set_layout(*o, *i));
    return r;
}
VkResult hookCreatePipelineLayout(VkDevice d, const VkPipelineLayoutCreateInfo* i, const VkAllocationCallbacks* a, VkPipelineLayout* o) {
    VkResult r = vkCreatePipelineLayout(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(PipelineLayout, record_pipeline_layout(*o, *i));
    return r;
}
VkResult hookCreateShaderModule(VkDevice d, const VkShaderModuleCreateInfo* i, const VkAllocationCallbacks* a, VkShaderModule* o) {
    VkResult r = vkCreateShaderModule(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(ShaderModule, record_shader_module(*o, *i));
    return r;
}
VkResult hookCreateRenderPass(VkDevice d, const VkRenderPassCreateInfo* i, const VkAllocationCallbacks* a, VkRenderPass* o) {
    VkResult r = vkCreateRenderPass(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(RenderPass, record_render_pass(*o, *i));
    return r;
}
VkResult hookCreateRenderPass2(VkDevice d, const VkRenderPassCreateInfo2* i, const VkAllocationCallbacks* a, VkRenderPass* o) {
    VkResult r = vkCreateRenderPass2(d, i, a, o);
    if (r == VK_SUCCESS) RECORD(RenderPass, record_render_pass2(*o, *i));
    return r;
}
VkResult hookCreateGraphics(VkDevice d, VkPipelineCache c, uint32_t n, const VkGraphicsPipelineCreateInfo* i, const VkAllocationCallbacks* a, VkPipeline* o) {
    VkResult r = vkCreateGraphicsPipelines(d, c, n, i, a, o);
    if (r == VK_SUCCESS)
        for (uint32_t k = 0; k < n; k++) RECORD(Graphics, record_graphics_pipeline(o[k], i[k], nullptr, 0, 0, d, nullptr));
    return r;
}
VkResult hookCreateCompute(VkDevice d, VkPipelineCache c, uint32_t n, const VkComputePipelineCreateInfo* i, const VkAllocationCallbacks* a, VkPipeline* o) {
    VkResult r = vkCreateComputePipelines(d, c, n, i, a, o);
    if (r == VK_SUCCESS)
        for (uint32_t k = 0; k < n; k++) RECORD(Compute, record_compute_pipeline(o[k], i[k], nullptr, 0, 0, d, nullptr));
    return r;
}

PFN_vkVoidFunction hookInstanceProcAddr(VkInstance instance, const char* name);
PFN_vkVoidFunction hookDeviceProcAddr(VkDevice device, const char* name);

// The game fetches every Vulkan function by name, so hand out the hooks by name.
PFN_vkVoidFunction replace(const char* name, PFN_vkVoidFunction original) {
    if (!logFile || !name || !original) return original;
    static const struct { const char* name; PFN_vkVoidFunction hook; } table[] = {
        { "vkGetInstanceProcAddr", (PFN_vkVoidFunction)hookInstanceProcAddr },
        { "vkGetDeviceProcAddr", (PFN_vkVoidFunction)hookDeviceProcAddr },
        { "vkSetMoltenVKConfigurationMVK", (PFN_vkVoidFunction)hookSetMvkConfig },
        { "vkCreateInstance", (PFN_vkVoidFunction)hookCreateInstance },
        { "vkCreateDevice", (PFN_vkVoidFunction)hookCreateDevice },
        { "vkDestroyDevice", (PFN_vkVoidFunction)hookDestroyDevice },
        { "vkCreateSampler", (PFN_vkVoidFunction)hookCreateSampler },
        { "vkCreateDescriptorSetLayout", (PFN_vkVoidFunction)hookCreateSetLayout },
        { "vkCreatePipelineLayout", (PFN_vkVoidFunction)hookCreatePipelineLayout },
        { "vkCreateShaderModule", (PFN_vkVoidFunction)hookCreateShaderModule },
        { "vkCreateRenderPass", (PFN_vkVoidFunction)hookCreateRenderPass },
        { "vkCreateRenderPass2", (PFN_vkVoidFunction)hookCreateRenderPass2 },
        { "vkCreateRenderPass2KHR", (PFN_vkVoidFunction)hookCreateRenderPass2 },
        { "vkCreateGraphicsPipelines", (PFN_vkVoidFunction)hookCreateGraphics },
        { "vkCreateComputePipelines", (PFN_vkVoidFunction)hookCreateCompute },
    };
    for (const auto& entry : table)
        if (!strcmp(name, entry.name)) return entry.hook;
    return original;
}
PFN_vkVoidFunction hookInstanceProcAddr(VkInstance instance, const char* name) { return replace(name, vkGetInstanceProcAddr(instance, name)); }
PFN_vkVoidFunction hookDeviceProcAddr(VkDevice device, const char* name) { return replace(name, vkGetDeviceProcAddr(device, name)); }
PFN_vkVoidFunction hookIcdInstanceProcAddr(VkInstance instance, const char* name) { return replace(name, vk_icdGetInstanceProcAddr(instance, name)); }

struct Interpose { const void* hook; const void* original; };
#define INTERPOSE(hookFn, original) \
    __attribute__((used, section("__DATA,__interpose"))) const Interpose interpose_##original = { (const void*)hookFn, (const void*)original }
INTERPOSE(hookInstanceProcAddr, vkGetInstanceProcAddr);
INTERPOSE(hookDeviceProcAddr, vkGetDeviceProcAddr);
INTERPOSE(hookIcdInstanceProcAddr, vk_icdGetInstanceProcAddr);
INTERPOSE(hookSetMvkConfig, vkSetMoltenVKConfigurationMVK);
} // namespace

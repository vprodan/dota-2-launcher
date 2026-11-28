// misslog: EXPERIMENTS ONLY, never part of the app. A copy of src/capture-hook/fozcapture.cpp that also
// times every vkCreateGraphicsPipelines / vkCreateComputePipelines call the game makes and logs the
// Fossilize hash of each pipeline, so a first-sight run names the pipelines MoltenVK still had to
// build (slow calls) instead of only counting them (MoltenVK's activity log).
// Output in $HOOK_OUT: capture.foz (every object, as fozcapture), fozcapture.log, and misslog.tsv:
//   kind  fossilize_hash  call_ms  epoch_s  thread  pipelines_in_call
// The time covers MoltenVK's work only (taken before recording); recording runs synchronized
// (inline) so the hash is known at once, which makes the game slower than a plain run: use it in
// diagnostic runs only, never in timed ones.
// Loaded through experiments/bench.sh INJECT=experiments/misslog/bin/libmisslog.dylib (Steam in
// Offline Mode). Build: make -C experiments/misslog
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vulkan/vulkan.h>
#include <pthread.h>
#include <sys/time.h>
#include <time.h>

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
std::mutex recLock; // recording and hash lookups: the recorder's handle maps are not thread-safe
FILE* logFile;
char outDir[1024]; // plain buffer: start() runs before C++ static constructors
Fossilize::StateRecorder* recorder;
Fossilize::DatabaseInterface* database;
FILE* missFile;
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

void recorded(int kind, bool ok) {
    std::lock_guard<std::mutex> guard(lock);
    counts[kind]++;
    if (!ok) failures++;
}

__attribute__((constructor)) void start() {
    const char* dir = getenv("HOOK_OUT");
    if (!dir || !*dir) return;
    snprintf(outDir, sizeof outDir, "%s", dir);
    char logPath[1100];
    snprintf(logPath, sizeof logPath, "%s/fozcapture.log", outDir);
    logFile = fopen(logPath, "a");
    char missPath[1100];
    snprintf(missPath, sizeof missPath, "%s/misslog.tsv", outDir);
    missFile = fopen(missPath, "a");
    note("fozcapture loaded (misslog)"); // the database is closed in hookDestroyDevice (no atexit: statics are gone by then)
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
            recorder->init_recording_synchronized(database);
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

#define RECORD(kind, call) do { if (recorder) { bool ok_; { std::lock_guard<std::mutex> g_(recLock); ok_ = recorder->call; } recorded(kind, ok_); } } while (0)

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
double nowMs() { timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
double epoch() { timeval t; gettimeofday(&t, nullptr); return t.tv_sec + t.tv_usec / 1e6; }
void logPipelines(const char* kind, const VkPipeline* o, uint32_t n, double ms, double when, bool compute) {
    if (!missFile || !recorder) return;
    uint64_t tid = 0;
    pthread_threadid_np(nullptr, &tid);
    std::lock_guard<std::mutex> guard(recLock);
    for (uint32_t k = 0; k < n; k++) {
        Fossilize::Hash h = 0;
        bool ok = compute ? recorder->get_hash_for_compute_pipeline_handle(o[k], &h) : recorder->get_hash_for_graphics_pipeline_handle(o[k], &h);
        fprintf(missFile, "%s\t%016llx\t%.3f\t%.6f\t%llu\t%u\n", kind, ok ? (unsigned long long)h : 0ull, ms, when, (unsigned long long)tid, n);
    }
    fflush(missFile);
}
VkResult hookCreateGraphics(VkDevice d, VkPipelineCache c, uint32_t n, const VkGraphicsPipelineCreateInfo* i, const VkAllocationCallbacks* a, VkPipeline* o) {
    double when = epoch(), t0 = nowMs();
    VkResult r = vkCreateGraphicsPipelines(d, c, n, i, a, o);
    double ms = nowMs() - t0;
    if (r == VK_SUCCESS) {
        for (uint32_t k = 0; k < n; k++) RECORD(Graphics, record_graphics_pipeline(o[k], i[k], nullptr, 0, 0, d, nullptr));
        logPipelines("g", o, n, ms, when, false);
    }
    return r;
}
VkResult hookCreateCompute(VkDevice d, VkPipelineCache c, uint32_t n, const VkComputePipelineCreateInfo* i, const VkAllocationCallbacks* a, VkPipeline* o) {
    double when = epoch(), t0 = nowMs();
    VkResult r = vkCreateComputePipelines(d, c, n, i, a, o);
    double ms = nowMs() - t0;
    if (r == VK_SUCCESS) {
        for (uint32_t k = 0; k < n; k++) RECORD(Compute, record_compute_pipeline(o[k], i[k], nullptr, 0, 0, d, nullptr));
        logPipelines("c", o, n, ms, when, true);
    }
    return r;
}

// Images and copies (the driver compiles a blit kernel per copy variant at first use; FINDINGS 2026-11-24):
// imagelog.tsv lines
//   img  handle format type w h d mips layers samples tiling usage flags
//   b2i  image layout bufferOffset rowLength imageHeight aspect mip baseLayer layers x y z w h d
//   i2i  src dst  srcAspect srcMip srcLayer layers  dstMip dstLayer  w h d
//   blt  src dst  filter srcMip dstMip srcW srcH dstW dstH
FILE* imageFile;
std::mutex imageLock;
PFN_vkCreateImage realCreateImage;
PFN_vkCmdCopyBufferToImage realCopyBufferToImage;
PFN_vkCmdCopyImage realCopyImage;
PFN_vkCmdBlitImage realBlitImage;
void openImageLog() {
    if (imageFile || !outDir[0]) return;
    char path[1100];
    snprintf(path, sizeof path, "%s/imagelog.tsv", outDir);
    imageFile = fopen(path, "a");
}
VkResult hookCreateImage(VkDevice d, const VkImageCreateInfo* i, const VkAllocationCallbacks* a, VkImage* o) {
    VkResult r = realCreateImage(d, i, a, o);
    if (r == VK_SUCCESS && imageFile) {
        std::lock_guard<std::mutex> g(imageLock);
        fprintf(imageFile, "img\t%llx\t%d\t%d\t%u\t%u\t%u\t%u\t%u\t%d\t%d\t%#x\t%#x\n", (unsigned long long)(uintptr_t)*o, i->format, i->imageType,
                i->extent.width, i->extent.height, i->extent.depth, i->mipLevels, i->arrayLayers, i->samples, i->tiling, i->usage, i->flags);
    }
    return r;
}
void hookCopyBufferToImage(VkCommandBuffer cb, VkBuffer b, VkImage img, VkImageLayout layout, uint32_t n, const VkBufferImageCopy* rg) {
    if (imageFile) {
        std::lock_guard<std::mutex> g(imageLock);
        for (uint32_t k = 0; k < n; k++) {
            const VkBufferImageCopy& c = rg[k];
            fprintf(imageFile, "b2i\t%llx\t%d\t%llu\t%u\t%u\t%#x\t%u\t%u\t%u\t%d\t%d\t%d\t%u\t%u\t%u\n", (unsigned long long)(uintptr_t)img, layout,
                    (unsigned long long)c.bufferOffset, c.bufferRowLength, c.bufferImageHeight, c.imageSubresource.aspectMask, c.imageSubresource.mipLevel,
                    c.imageSubresource.baseArrayLayer, c.imageSubresource.layerCount, c.imageOffset.x, c.imageOffset.y, c.imageOffset.z,
                    c.imageExtent.width, c.imageExtent.height, c.imageExtent.depth);
        }
    }
    realCopyBufferToImage(cb, b, img, layout, n, rg);
}
void hookCopyImage(VkCommandBuffer cb, VkImage src, VkImageLayout sl, VkImage dst, VkImageLayout dl, uint32_t n, const VkImageCopy* rg) {
    if (imageFile) {
        std::lock_guard<std::mutex> g(imageLock);
        for (uint32_t k = 0; k < n; k++) {
            const VkImageCopy& c = rg[k];
            fprintf(imageFile, "i2i\t%llx\t%llx\t%#x\t%u\t%u\t%u\t%u\t%u\t%u\t%u\t%u\n", (unsigned long long)(uintptr_t)src, (unsigned long long)(uintptr_t)dst,
                    c.srcSubresource.aspectMask, c.srcSubresource.mipLevel, c.srcSubresource.baseArrayLayer, c.srcSubresource.layerCount,
                    c.dstSubresource.mipLevel, c.dstSubresource.baseArrayLayer, c.extent.width, c.extent.height, c.extent.depth);
        }
    }
    realCopyImage(cb, src, sl, dst, dl, n, rg);
}
void hookBlitImage(VkCommandBuffer cb, VkImage src, VkImageLayout sl, VkImage dst, VkImageLayout dl, uint32_t n, const VkImageBlit* rg, VkFilter f) {
    if (imageFile) {
        std::lock_guard<std::mutex> g(imageLock);
        for (uint32_t k = 0; k < n; k++) {
            const VkImageBlit& c = rg[k];
            fprintf(imageFile, "blt\t%llx\t%llx\t%d\t%u\t%u\t%d\t%d\t%d\t%d\n", (unsigned long long)(uintptr_t)src, (unsigned long long)(uintptr_t)dst, f,
                    c.srcSubresource.mipLevel, c.dstSubresource.mipLevel, c.srcOffsets[1].x - c.srcOffsets[0].x, c.srcOffsets[1].y - c.srcOffsets[0].y,
                    c.dstOffsets[1].x - c.dstOffsets[0].x, c.dstOffsets[1].y - c.dstOffsets[0].y);
        }
    }
    realBlitImage(cb, src, sl, dst, dl, n, rg, f);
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
    openImageLog();
    if (!strcmp(name, "vkCreateImage")) { realCreateImage = (PFN_vkCreateImage)original; return (PFN_vkVoidFunction)hookCreateImage; }
    if (!strcmp(name, "vkCmdCopyBufferToImage")) { realCopyBufferToImage = (PFN_vkCmdCopyBufferToImage)original; return (PFN_vkVoidFunction)hookCopyBufferToImage; }
    if (!strcmp(name, "vkCmdCopyImage")) { realCopyImage = (PFN_vkCmdCopyImage)original; return (PFN_vkVoidFunction)hookCopyImage; }
    if (!strcmp(name, "vkCmdBlitImage")) { realBlitImage = (PFN_vkCmdBlitImage)original; return (PFN_vkVoidFunction)hookBlitImage; }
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

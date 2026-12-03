// The experimental KosmicKrisp option (docs/MAINTAINING.md, "KosmicKrisp (experimental)"): a stand-in named
// "libMoltenVK.dylib" that the game loads instead of Valve's MoltenVK when the app starts it with this library's folder
// first in DYLD_LIBRARY_PATH (src/launch/game-launch.c). The game's renderer dlopen()s "libMoltenVK.dylib", dlsym()s only
// vkGetInstanceProcAddr and asks it for everything else, including MoltenVK's private functions. This library sets
// the driver's variables, loads the Khronos Vulkan loader with Mesa's KosmicKrisp driver (both bundled in the app's
// Contents/Helpers/kosmickrisp/) and answers the MoltenVK-only parts itself.
//
// What the game must see to create the same pipelines as on MoltenVK, and so hit the cache the app built with Dota
// closed (FINDINGS 2026-11-29): MoltenVK's device ID (without it the game resets the user's video settings), Vulkan
// 1.2 and MoltenVK 1.2.5's device extension list (both reported in every measured run; whether each is needed was
// not tested).
//
// Configuration: kosmickrisp.conf next to this library (the app copies the library into its data folder,
// caches/kosmickrisp/run/, and writes the file there before each start; KosmicKrisp.swift), one "key=value" per line:
//   loader=<libvulkan.1.dylib>  icd=<kosmickrisp_icd.json>  cache=<Mesa cache folder>  device=<hex device ID>
//   log=<file, appended>  fallback=<Valve's libMoltenVK.dylib>
// Without a usable loader the library forwards everything to `fallback` unchanged, so the game runs on MoltenVK.
// No environment variable is read as a switch; the ones set here are for the loader and the driver.
#include <vulkan/vulkan.h>
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))
#define MVK_EXT "VK_MVK_moltenvk"

// MoltenVK 1.2.5's device extensions as the game's own copy reports them on Apple silicon (vkEnumerateDevice-
// ExtensionProperties, dumped 2026-11-28). Others the driver has are hidden.
static const char *const mvk_device_extensions[] = {
    "VK_KHR_16bit_storage", "VK_KHR_8bit_storage", "VK_KHR_bind_memory2", "VK_KHR_buffer_device_address",
    "VK_KHR_copy_commands2", "VK_KHR_create_renderpass2", "VK_KHR_dedicated_allocation", "VK_KHR_deferred_host_operations",
    "VK_KHR_depth_stencil_resolve", "VK_KHR_descriptor_update_template", "VK_KHR_device_group", "VK_KHR_driver_properties",
    "VK_KHR_dynamic_rendering", "VK_KHR_external_fence", "VK_KHR_external_memory", "VK_KHR_external_semaphore",
    "VK_KHR_fragment_shader_barycentric", "VK_KHR_get_memory_requirements2", "VK_KHR_imageless_framebuffer",
    "VK_KHR_image_format_list", "VK_KHR_incremental_present", "VK_KHR_maintenance1", "VK_KHR_maintenance2",
    "VK_KHR_maintenance3", "VK_KHR_map_memory2", "VK_KHR_multiview", "VK_KHR_portability_subset", "VK_KHR_push_descriptor",
    "VK_KHR_relaxed_block_layout", "VK_KHR_sampler_mirror_clamp_to_edge", "VK_KHR_sampler_ycbcr_conversion",
    "VK_KHR_separate_depth_stencil_layouts", "VK_KHR_shader_draw_parameters", "VK_KHR_shader_float_controls",
    "VK_KHR_shader_float16_int8", "VK_KHR_shader_non_semantic_info", "VK_KHR_shader_subgroup_extended_types",
    "VK_KHR_spirv_1_4", "VK_KHR_storage_buffer_storage_class", "VK_KHR_swapchain", "VK_KHR_swapchain_mutable_format",
    "VK_KHR_timeline_semaphore", "VK_KHR_uniform_buffer_standard_layout", "VK_KHR_variable_pointers", "VK_EXT_4444_formats",
    "VK_EXT_buffer_device_address", "VK_EXT_calibrated_timestamps", "VK_EXT_debug_marker", "VK_EXT_descriptor_indexing",
    "VK_EXT_external_memory_host", "VK_EXT_fragment_shader_interlock", "VK_EXT_hdr_metadata", "VK_EXT_host_query_reset",
    "VK_EXT_image_robustness", "VK_EXT_inline_uniform_block", "VK_EXT_memory_budget", "VK_EXT_metal_objects",
    "VK_EXT_pipeline_creation_cache_control", "VK_EXT_pipeline_creation_feedback", "VK_EXT_post_depth_coverage",
    "VK_EXT_private_data", "VK_EXT_robustness2", "VK_EXT_sample_locations", "VK_EXT_scalar_block_layout",
    "VK_EXT_separate_stencil_usage", "VK_EXT_shader_atomic_float", "VK_EXT_shader_demote_to_helper_invocation",
    "VK_EXT_shader_stencil_export", "VK_EXT_shader_subgroup_ballot", "VK_EXT_shader_subgroup_vote",
    "VK_EXT_shader_viewport_index_layer", "VK_EXT_subgroup_size_control", "VK_EXT_swapchain_maintenance1",
    "VK_EXT_texel_buffer_alignment", "VK_EXT_texture_compression_astc_hdr", "VK_EXT_vertex_attribute_divisor",
    "VK_AMD_gpu_shader_half_float", "VK_AMD_negative_viewport_height", "VK_AMD_shader_image_load_store_lod",
    "VK_AMD_shader_trinary_minmax", "VK_IMG_format_pvrtc", "VK_INTEL_shader_integer_functions2", "VK_GOOGLE_display_timing",
    "VK_NV_fragment_shader_barycentric", "VK_NV_glsl_shader",
};

static FILE *logf_;
static PFN_vkGetInstanceProcAddr real_gipa;
static int forwarding; // 1: everything goes to Valve's MoltenVK unchanged (no usable loader)
static PFN_vkCreateInstance real_create_instance;
static PFN_vkEnumerateInstanceExtensionProperties real_enum_inst_ext;
static PFN_vkEnumerateDeviceExtensionProperties real_enum_dev_ext;
static PFN_vkCreateDevice real_create_device;
static PFN_vkGetPhysicalDeviceProperties real_pdp;
static PFN_vkGetPhysicalDeviceProperties2 real_pdp2;
static uint32_t device_id; static int have_device_id;

static void slog(const char *fmt, ...) {
    if (!logf_) return;
    va_list ap; va_start(ap, fmt); vfprintf(logf_, fmt, ap); va_end(ap);
    fflush(logf_);
}

// ---- configuration ----------------------------------------------------------------------------------------------
static char conf_loader[PATH_MAX], conf_icd[PATH_MAX], conf_cache[PATH_MAX], conf_log[PATH_MAX], conf_fallback[PATH_MAX];

static void read_conf(void) {
    Dl_info info;
    if (!dladdr((const void *)read_conf, &info) || !info.dli_fname) return;
    char self[PATH_MAX], path[PATH_MAX];
    snprintf(self, sizeof self, "%s", info.dli_fname);
    snprintf(path, sizeof path, "%s/kosmickrisp.conf", dirname(self));
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[PATH_MAX + 32];
    while (fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = 0;
        const char *k = line, *v = eq + 1;
        if (!strcmp(k, "loader")) snprintf(conf_loader, sizeof conf_loader, "%s", v);
        else if (!strcmp(k, "icd")) snprintf(conf_icd, sizeof conf_icd, "%s", v);
        else if (!strcmp(k, "cache")) snprintf(conf_cache, sizeof conf_cache, "%s", v);
        else if (!strcmp(k, "log")) snprintf(conf_log, sizeof conf_log, "%s", v);
        else if (!strcmp(k, "fallback")) snprintf(conf_fallback, sizeof conf_fallback, "%s", v);
        else if (!strcmp(k, "device") && *v) { device_id = (uint32_t)strtoul(v, NULL, 16); have_device_id = 1; }
    }
    fclose(f);
}

__attribute__((constructor)) static void init(void) {
    read_conf();
    if (*conf_log) logf_ = fopen(conf_log, "a");
    char when[32]; time_t now = time(NULL); strftime(when, sizeof when, "%Y-%m-%d %H:%M:%S", localtime(&now));
    char exe[PATH_MAX] = ""; uint32_t n = sizeof exe; extern int _NSGetExecutablePath(char *, uint32_t *); _NSGetExecutablePath(exe, &n);
    slog("%s kkshim: loaded into pid %d (%s)\n", when, getpid(), basename(exe));
    void *h = NULL;
    if (*conf_loader && *conf_icd) {
        // the driver's settings (FINDINGS 2026-11-30, "The best configuration"): its manifest, the swapchain that
        // renders straight into the drawable, one cache file per folder, large enough for the first tier (6.5 GB)
        setenv("VK_DRIVER_FILES", conf_icd, 1);
        setenv("VK_LOADER_LAYERS_DISABLE", "~implicit~", 1); // no layer installed on this Mac enters the game
        setenv("MESA_KK_WSI", "direct", 1);
        setenv("MESA_DISK_CACHE_SINGLE_FILE", "1", 1);
        setenv("MESA_SHADER_CACHE_MAX_SIZE", "32G", 1);
        if (*conf_cache) setenv("MESA_SHADER_CACHE_DIR", conf_cache, 1);
        // primary command buffers only store their commands and are encoded into Metal at submit, off the game's job
        // workers and main thread (FINDINGS 2026-12-03, "Where KosmicKrisp's game threads wait..."): lower worst frames
        // and higher lows in 6 of 6 pairs, the average the same; owner's decision 2026-12-03
        setenv("MESA_KK_DEFER_RECORD", "1", 1);
        h = dlopen(conf_loader, RTLD_NOW | RTLD_LOCAL);
        if (!h) slog("kkshim: cannot load %s: %s\n", conf_loader, dlerror());
    } else slog("kkshim: no kosmickrisp.conf next to this library (or no loader in it)\n");
    if (h) real_gipa = (PFN_vkGetInstanceProcAddr)dlsym(h, "vkGetInstanceProcAddr");
    if (real_gipa) {
        slog("kkshim: KosmicKrisp through %s, driver %s, cache %s, device ID %s%08x\n", conf_loader, conf_icd,
             *conf_cache ? conf_cache : "(Mesa's default)", have_device_id ? "" : "not set, the driver's own; ", device_id);
        return;
    }
    // MoltenVK as without this library
    if (*conf_fallback && (h = dlopen(conf_fallback, RTLD_NOW | RTLD_LOCAL)))
        real_gipa = (PFN_vkGetInstanceProcAddr)dlsym(h, "vkGetInstanceProcAddr");
    // with this library's folder first in DYLD_LIBRARY_PATH, dyld finds this library again for that path's file name;
    // forwarding to itself would never return (game-launch does not use the folder when the loader cannot be read)
    if (real_gipa == (PFN_vkGetInstanceProcAddr)vkGetInstanceProcAddr) { real_gipa = NULL; slog("kkshim: the fallback is this library itself\n"); }
    forwarding = real_gipa != NULL;
    slog("kkshim: %s\n", forwarding ? "forwarding to MoltenVK unchanged" : "no Vulkan library could be loaded");
}

// ---- MoltenVK's private API: what the game asks for, answered as the measured runs did -------------------------------
static VkResult mvk_get_config(VkInstance i, void *cfg, size_t *size) {
    if (cfg && size && *size) memset(cfg, 0, *size);
    return VK_SUCCESS;
}
static VkResult mvk_set_config(VkInstance i, const void *cfg, size_t *size) { return VK_SUCCESS; } // ignored
static VkResult mvk_get_metal_features(VkPhysicalDevice pd, void *feat, size_t *size) {
    if (feat && size && *size) memset(feat, 0, *size);
    return VK_SUCCESS;
}
static VkResult mvk_get_perf(VkDevice d, void *perf, size_t *size) {
    if (perf && size && *size) memset(perf, 0, *size);
    return VK_SUCCESS;
}
static void mvk_get_versions(char *mvk, uint32_t mvkLen, char *vk, uint32_t vkLen) {
    if (mvk && mvkLen) snprintf(mvk, mvkLen, "1.4.0");
    if (vk && vkLen) snprintf(vk, vkLen, "1.4.0");
}

// ---- extension lists --------------------------------------------------------------------------------------------
static void mvk_ext(VkExtensionProperties *p) { memset(p, 0, sizeof *p); strcpy(p->extensionName, MVK_EXT); p->specVersion = 37; }

static VkResult my_enum_inst_ext(const char *layer, uint32_t *pCount, VkExtensionProperties *props) {
    if (layer) return real_enum_inst_ext(layer, pCount, props);
    uint32_t n = 0;
    VkResult r = real_enum_inst_ext(NULL, &n, NULL); if (r) return r;
    if (!props) { *pCount = n + 1; return VK_SUCCESS; }
    uint32_t cap = *pCount;
    r = real_enum_inst_ext(NULL, pCount, props);
    if (r != VK_SUCCESS && r != VK_INCOMPLETE) return r;
    if (*pCount < cap) { mvk_ext(&props[*pCount]); (*pCount)++; return r; }
    return VK_INCOMPLETE;
}

static int allowed(const char *name) {
    for (size_t k = 0; k < sizeof mvk_device_extensions / sizeof *mvk_device_extensions; k++)
        if (!strcmp(mvk_device_extensions[k], name)) return 1;
    return 0;
}
static VkResult my_enum_dev_ext(VkPhysicalDevice pd, const char *layer, uint32_t *pCount, VkExtensionProperties *props) {
    if (layer) return real_enum_dev_ext(pd, layer, pCount, props);
    uint32_t n = 0;
    VkResult r = real_enum_dev_ext(pd, NULL, &n, NULL); if (r) return r;
    VkExtensionProperties *all = calloc(n + 1, sizeof *all);
    if (!all) return VK_ERROR_OUT_OF_HOST_MEMORY;
    r = real_enum_dev_ext(pd, NULL, &n, all); if (r) { free(all); return r; }
    uint32_t m = 0;
    for (uint32_t k = 0; k < n; k++) if (allowed(all[k].extensionName)) all[m++] = all[k];
    mvk_ext(&all[m++]);
    if (!props) { *pCount = m; free(all); return VK_SUCCESS; }
    uint32_t c = *pCount < m ? *pCount : m;
    memcpy(props, all, c * sizeof *all); *pCount = c; free(all);
    return c < m ? VK_INCOMPLETE : VK_SUCCESS;
}

// VK_MVK_moltenvk is this library's, not the driver's: taken out of what the game enables.
static const char **strip(const char *const *names, uint32_t count, uint32_t *outCount) {
    const char **out = calloc(count + 1, sizeof *out);
    uint32_t n = 0;
    for (uint32_t k = 0; out && k < count; k++) if (strcmp(names[k], MVK_EXT)) out[n++] = names[k];
    *outCount = n;
    return out;
}
static VkResult my_create_instance(const VkInstanceCreateInfo *ci, const VkAllocationCallbacks *a, VkInstance *out) {
    VkInstanceCreateInfo c = *ci;
    const char **names = strip(ci->ppEnabledExtensionNames, ci->enabledExtensionCount, &c.enabledExtensionCount);
    if (!names) return VK_ERROR_OUT_OF_HOST_MEMORY;
    c.ppEnabledExtensionNames = names;
    VkResult r = real_create_instance(&c, a, out);
    slog("kkshim: vkCreateInstance -> %d\n", r);
    free(names);
    return r;
}
static VkResult my_create_device(VkPhysicalDevice pd, const VkDeviceCreateInfo *ci, const VkAllocationCallbacks *a, VkDevice *out) {
    VkDeviceCreateInfo c = *ci;
    const char **names = strip(ci->ppEnabledExtensionNames, ci->enabledExtensionCount, &c.enabledExtensionCount);
    if (!names) return VK_ERROR_OUT_OF_HOST_MEMORY;
    c.ppEnabledExtensionNames = names;
    VkResult r = real_create_device(pd, &c, a, out);
    slog("kkshim: vkCreateDevice -> %d\n", r);
    free(names);
    return r;
}

// ---- device properties: MoltenVK's device ID and Vulkan 1.2 ------------------------------------------------------
static void edit_props(VkPhysicalDeviceProperties *p) {
    static int logged;
    if (!logged) { logged = 1; slog("kkshim: device \"%s\", driver's device ID %08x, reported %08x, Vulkan 1.2\n", p->deviceName, p->deviceID,
                                    have_device_id ? device_id : p->deviceID); }
    if (have_device_id) p->deviceID = device_id;
    if (p->apiVersion > VK_MAKE_API_VERSION(0, 1, 2, 261)) p->apiVersion = VK_MAKE_API_VERSION(0, 1, 2, 261);
}
static void my_pdp(VkPhysicalDevice pd, VkPhysicalDeviceProperties *p) { real_pdp(pd, p); edit_props(p); }
static void my_pdp2(VkPhysicalDevice pd, VkPhysicalDeviceProperties2 *p) { real_pdp2(pd, p); edit_props(&p->properties); }

EXPORT PFN_vkVoidFunction vkGetInstanceProcAddr(VkInstance instance, const char *name) {
    if (!real_gipa) return NULL;
    if (!strcmp(name, "vkGetInstanceProcAddr")) return (PFN_vkVoidFunction)vkGetInstanceProcAddr;
    if (forwarding) return real_gipa(instance, name);
    if (!strcmp(name, "vkGetMoltenVKConfigurationMVK")) return (PFN_vkVoidFunction)mvk_get_config;
    if (!strcmp(name, "vkSetMoltenVKConfigurationMVK")) return (PFN_vkVoidFunction)mvk_set_config;
    if (!strcmp(name, "vkGetPhysicalDeviceMetalFeaturesMVK")) return (PFN_vkVoidFunction)mvk_get_metal_features;
    if (!strcmp(name, "vkGetPerformanceStatisticsMVK")) return (PFN_vkVoidFunction)mvk_get_perf;
    if (!strcmp(name, "vkGetVersionStringsMVK")) return (PFN_vkVoidFunction)mvk_get_versions;
    PFN_vkVoidFunction f = real_gipa(instance, name);
    if (!f) return NULL;
#define WRAP(n, var, fn) if (!strcmp(name, #n)) { var = (PFN_##n)f; return (PFN_vkVoidFunction)fn; }
    WRAP(vkCreateInstance, real_create_instance, my_create_instance)
    WRAP(vkEnumerateInstanceExtensionProperties, real_enum_inst_ext, my_enum_inst_ext)
    WRAP(vkEnumerateDeviceExtensionProperties, real_enum_dev_ext, my_enum_dev_ext)
    WRAP(vkCreateDevice, real_create_device, my_create_device)
    WRAP(vkGetPhysicalDeviceProperties, real_pdp, my_pdp)
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2") || !strcmp(name, "vkGetPhysicalDeviceProperties2KHR")) {
        real_pdp2 = (PFN_vkGetPhysicalDeviceProperties2)f; return (PFN_vkVoidFunction)my_pdp2;
    }
    return f;
}
// The replay helper (Fossilize, through volk) asks for vkGetInstanceProcAddr only; the loader's ICD entry point too.
EXPORT PFN_vkVoidFunction vk_icdGetInstanceProcAddr(VkInstance i, const char *name) { return vkGetInstanceProcAddr(i, name); }

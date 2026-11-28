// prewarm [-s <fonts-seen file>] <font folder>: the first use of fonts against a warm layout, for the font pre-warm of
// the rebuilt PangoFT2 (patches/textlibs/pango-0007-font-prewarm.patch). The game's UI fonts are added as textbench
// adds them, a PangoFT2 font map at 96 dpi lays out 32 (family, size) pairs (8 families, 4 sizes; Latin, digits,
// Cyrillic and Greek text), each first once (its first use in the process: layout, extents and rendering, timed as
// "first") and then 5 more times ("warm", the mean). Before the pairs one fontset is loaded ("trigger": the first
// request to the font map, where the pre-warm runs when the file exists). Prints one line:
//   prewarm trigger_ms <ms> first_ms <sum of the 32 first uses> warm_ms <sum of the 32 warm means> worst_first_ms <ms>
// -s gives the pre-warm a file of its own (object data on the font map; Valve's library ignores it): run once without
// the file (cold: the libraries learn into it) and again with it (pre-warmed). Without -s the pre-warm is off.
// Like textbench it links against nothing of the game: it dlopen()s libpangoft2-1.0.dylib by its leaf name, so
// DYLD_LIBRARY_PATH decides which libraries load. Needs FONTCONFIG_PATH=<game>/core/panorama/fonts.
// Build (x86_64): clang -arch x86_64 -O2 -I<freetype>/include prewarm.c -o prewarm
#include <dirent.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ft2build.h>
#include FT_FREETYPE_H

typedef void *P;
typedef struct { int x, y, width, height; } PangoRect;

static int (*FcInit_)(void);
static int (*FcConfigAppFontAddFile_)(P, const char *);
static P (*pango_ft2_font_map_new_)(void);
static void (*pango_ft2_font_map_set_resolution_)(P, double, double);
static P (*pango_font_map_create_context_)(P);
static P (*pango_font_map_load_fontset_)(P, P, P, P);
static P (*pango_context_get_language_)(P);
static P (*pango_layout_new_)(P);
static void (*pango_layout_set_text_)(P, const char *, int);
static P (*pango_font_description_from_string_)(const char *);
static void (*pango_layout_set_font_description_)(P, P);
static void (*pango_font_description_free_)(P);
static void (*pango_layout_set_width_)(P, int);
static void (*pango_layout_set_wrap_)(P, int);
static void (*pango_layout_get_extents_)(P, PangoRect *, PangoRect *);
static void (*g_object_unref_)(P);
static void (*g_object_set_data_)(P, const char *, P);
static void (*pango_ft2_render_layout_)(FT_Bitmap *, P, int, int);

static void *need(const char *name) {
    void *f = dlsym(RTLD_DEFAULT, name);
    if (!f) { fprintf(stderr, "prewarm: %s not found\n", name); exit(2); }
    return f;
}
static double ms(uint64_t a, uint64_t b) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (b - a) * (double)tb.numer / tb.denom / 1e6;
}

static const char *TEXT[] = {
    "Radiant Victory  12:34  Kills 27 - 19",
    "Shadow Fiend  Lv 25  2,345 gold  +1,200 XP",
    "\xd0\x9f\xd0\xbe\xd0\xb1\xd0\xb5\xd0\xb4\xd0\xb0 \xd1\x81\xd0\xb8\xd0\xbb \xd0\xa1\xd0\xb2\xd0\xb5\xd1\x82\xd0\xb0  \xce\x94\xce\xb9\xce\xb1  98%",
    "The quick brown fox jumps over the lazy dog 0123456789"};
static const char *FAMILY[] = {"Radiance", "Radiance Bold", "Radiance Semi-Bold Italic", "Reaver", "Reaver Bold",
                               "Radiance Light", "Bangers", "Grenze Bold"};
static const int SIZE[] = {11, 14, 18, 24};

static double one(P ctx, P fd, const char *text, FT_Bitmap *b) {
    uint64_t a = mach_absolute_time();
    P l = pango_layout_new_(ctx);
    pango_layout_set_font_description_(l, fd);
    pango_layout_set_width_(l, 400 * 1024);
    pango_layout_set_wrap_(l, 2);
    pango_layout_set_text_(l, text, -1);
    PangoRect ink, logical;
    pango_layout_get_extents_(l, &ink, &logical);
    memset(b->buffer, 0, (size_t)b->rows * b->pitch);
    pango_ft2_render_layout_(b, l, 4, 4);
    g_object_unref_(l);
    return ms(a, mach_absolute_time());
}

int main(int argc, char **argv) {
    const char *seen = NULL;
    if (argc > 2 && !strcmp(argv[1], "-s")) { seen = argv[2]; argv += 2; argc -= 2; }
    if (argc != 2) { fprintf(stderr, "usage: prewarm [-s <fonts-seen file>] <font folder>\n"); return 2; }
    if (!dlopen("libpangoft2-1.0.dylib", RTLD_NOW | RTLD_GLOBAL)) { fprintf(stderr, "prewarm: %s\n", dlerror()); return 2; }
    FcInit_ = need("FcInit");
    FcConfigAppFontAddFile_ = need("FcConfigAppFontAddFile");
    pango_ft2_font_map_new_ = need("pango_ft2_font_map_new");
    pango_ft2_font_map_set_resolution_ = need("pango_ft2_font_map_set_resolution");
    pango_font_map_create_context_ = need("pango_font_map_create_context");
    pango_font_map_load_fontset_ = need("pango_font_map_load_fontset");
    pango_context_get_language_ = need("pango_context_get_language");
    pango_layout_new_ = need("pango_layout_new");
    pango_layout_set_text_ = need("pango_layout_set_text");
    pango_font_description_from_string_ = need("pango_font_description_from_string");
    pango_layout_set_font_description_ = need("pango_layout_set_font_description");
    pango_font_description_free_ = need("pango_font_description_free");
    pango_layout_set_width_ = need("pango_layout_set_width");
    pango_layout_set_wrap_ = need("pango_layout_set_wrap");
    pango_layout_get_extents_ = need("pango_layout_get_extents");
    g_object_unref_ = need("g_object_unref");
    g_object_set_data_ = need("g_object_set_data");
    pango_ft2_render_layout_ = need("pango_ft2_render_layout");

    FcInit_();
    struct dirent **names;
    int n = scandir(argv[1], &names, NULL, alphasort);
    if (n < 0) { perror(argv[1]); return 2; }
    char path[4096];
    for (int i = 0; i < n; i++) {
        size_t k = strlen(names[i]->d_name);
        if (k > 4 && (!strcmp(names[i]->d_name + k - 4, ".otf") || !strcmp(names[i]->d_name + k - 4, ".ttf"))) {
            snprintf(path, sizeof path, "%s/%s", argv[1], names[i]->d_name);
            FcConfigAppFontAddFile_(NULL, path);
        }
        free(names[i]);
    }
    free(names);
    P map = pango_ft2_font_map_new_();
    if (seen) g_object_set_data_(map, "dota2launcher-textlibs-fonts-seen", (P)seen);
    pango_ft2_font_map_set_resolution_(map, 96, 96);
    P ctx = pango_font_map_create_context_(map);

    FT_Bitmap b;
    memset(&b, 0, sizeof b);
    b.rows = 120; b.width = 440; b.pitch = 440; b.num_grays = 256; b.pixel_mode = FT_PIXEL_MODE_GRAY;
    b.buffer = calloc((size_t)b.rows * b.pitch, 1);

    char desc[128];
    snprintf(desc, sizeof desc, "%s %d", FAMILY[0], SIZE[0]);
    P fd0 = pango_font_description_from_string_(desc);
    uint64_t t0 = mach_absolute_time();
    P fs = pango_font_map_load_fontset_(map, ctx, fd0, pango_context_get_language_(ctx));
    double trigger = ms(t0, mach_absolute_time());
    g_object_unref_(fs);
    pango_font_description_free_(fd0);

    double first = 0, warm = 0, worst = 0;
    for (int f = 0; f < 8; f++)
        for (int s = 0; s < 4; s++) {
            snprintf(desc, sizeof desc, "%s %d", FAMILY[f], SIZE[s]);
            P fd = pango_font_description_from_string_(desc);
            const char *text = TEXT[(f + s) % 4];
            double c = one(ctx, fd, text, &b);
            first += c;
            if (c > worst) worst = c;
            double w = 0;
            for (int r = 0; r < 5; r++) w += one(ctx, fd, text, &b);
            warm += w / 5;
            pango_font_description_free_(fd);
        }
    printf("prewarm trigger_ms %.3f first_ms %.3f warm_ms %.3f worst_first_ms %.3f\n", trigger, first, warm, worst);
    return 0;
}

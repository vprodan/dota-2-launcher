// textbench [-s <fonts-seen file>] <font folder> <out.pgm> [<extra font folder>]: drives the game's text libraries the way Panorama does (app fonts added with
// FcConfigAppFontAddFile, a PangoFT2 font map at 96 dpi, layout + extents + PangoFT2 rendering) for 16 (family, size)
// pairs, and prints for each pair the ink and logical extents and a hash of its rendered bitmap. The first layout of a
// pair is a font's first use in the process (timed as "cold"); five more are warm. The whole page is written to
// <out.pgm>.
//
// It links against nothing of the game: it dlopen()s libpangoft2-1.0.dylib by its leaf name, so DYLD_LIBRARY_PATH
// decides which libraries load, as in the game (dota.sh puts game/bin/osx64 there), and it prints where HarfBuzz,
// Fontconfig, FreeType, Pango and GLib came from ("lib" lines). It also installs a counting FT_New_Face substitute
// with fontconfig_ft2_new_face_substitute (the game's hook; Panorama uses it for its encrypted fonts) and prints how
// often Fontconfig called it. After the pairs, each .otf/.ttf of <extra font folder> is added on its own and then the
// folder as a whole ("extra" lines, the application font count): the game's fonts.conf limits by <fontpattern> which
// font files Fontconfig takes, so a folder with fonts the patterns do and do not name shows that the filter is the
// same (core/tools/fonts of the install has both).
//
// Used by src/textlibs/verify.sh (the identity gate of `make textlibs`): run once with the game's libraries and once
// with the rebuilt ones first in DYLD_LIBRARY_PATH; the "pair", "fonts_added" and "hook_calls" lines and the page
// must be identical, and so must the "extra" and "app_fonts" lines. -s gives the rebuilt PangoFT2's font pre-warm a file
// of its own (patches/textlibs/pango-0007-font-prewarm.patch: it learns into the file and, when the file exists at the
// start, loads the fonts it names before the first layout; object data on the font map, which Valve's library ignores);
// without it the pre-warm is off in this program. verify.sh runs the rebuilt libraries once cold and once pre-warmed. Needs FONTCONFIG_PATH=<game>/core/panorama/fonts (the game's own Fontconfig rules).
// Build (x86_64, any FreeType 2.5 headers): clang -arch x86_64 -O2 -I<freetype>/include textbench.c -o textbench
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <ft2build.h>
#include FT_FREETYPE_H

typedef void *P;
typedef struct { int x, y, width, height; } PangoRect;
typedef FT_Error (*NewFaceFn)(FT_Library, const char *, FT_Long, FT_Face *);

static int (*FcInit_)(void);
static int (*FcConfigAppFontAddFile_)(P, const char *);
static int (*FcConfigAppFontAddDir_)(P, const char *);
static P (*FcConfigGetFonts_)(P, int);
static void (*fontconfig_ft2_new_face_substitute_)(NewFaceFn);
static FT_Error (*FT_New_Face_)(FT_Library, const char *, FT_Long, FT_Face *);
static P (*pango_ft2_font_map_new_)(void);
static void (*pango_ft2_font_map_set_resolution_)(P, double, double);
static P (*pango_font_map_create_context_)(P);
static P (*pango_layout_new_)(P);
static void (*pango_layout_set_text_)(P, const char *, int);
static P (*pango_font_description_from_string_)(const char *);
static void (*pango_layout_set_font_description_)(P, P);
static void (*pango_font_description_free_)(P);
static void (*pango_layout_set_width_)(P, int);
static void (*pango_layout_set_wrap_)(P, int);
static void (*pango_layout_get_extents_)(P, PangoRect *, PangoRect *);
static void (*g_object_unref_)(P);
static void (*pango_ft2_render_layout_)(FT_Bitmap *, P, int, int);
static void (*g_object_set_data_)(P, const char *, P);

static void *need(const char *name) {
    void *f = dlsym(RTLD_DEFAULT, name);
    if (!f) { fprintf(stderr, "textbench: %s not found\n", name); exit(2); }
    return f;
}
static void where(const char *name) {
    Dl_info info;
    if (!dladdr(need(name), &info) || !info.dli_fname) { fprintf(stderr, "textbench: no image for %s\n", name); exit(2); }
    printf("lib %s %s\n", name, info.dli_fname);
}
static double ms(uint64_t a, uint64_t b) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (b - a) * (double)tb.numer / tb.denom / 1e6;
}
static int hook_calls;
static FT_Error counting_new_face(FT_Library lib, const char *path, FT_Long index, FT_Face *face) {
    hook_calls++;
    return FT_New_Face_(lib, path, index, face);
}
static uint64_t fnv(const unsigned char *p, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    return h;
}

static const char *TEXT[] = {
    "Radiant Victory  12:34  Kills 27 - 19",
    "Shadow Fiend  Lv 25  2,345 gold  +1,200 XP",
    "\xd0\x92\xd0\x9e\xd0\x9b\xd0\x9d\xd0\x90 \xc2\xb7 \xce\x94 \xc2\xb7 \xc3\x89\xc3\x88\xc3\x8a  \xef\xac\x81 \xef\xac\x82  AV To Wa",
    "The quick brown fox jumps over the lazy dog 0123456789"};
static const char *FAMILY[] = {"Radiance", "Radiance Bold", "Radiance Semi-Bold Italic", "Reaver", "Reaver Bold",
                               "Radiance Light", "Bangers", "Grenze Bold"};

int main(int argc, char **argv) {
    const char *seen = NULL;
    if (argc > 2 && !strcmp(argv[1], "-s")) { seen = argv[2]; argv += 2; argc -= 2; }
    if (argc != 3 && argc != 4) { fprintf(stderr, "usage: textbench [-s <fonts-seen file>] <font folder> <out.pgm> [<extra font folder>]\n"); return 2; }
    if (!dlopen("libpangoft2-1.0.dylib", RTLD_NOW | RTLD_GLOBAL)) { fprintf(stderr, "textbench: %s\n", dlerror()); return 2; }
    FcInit_ = need("FcInit");
    FcConfigAppFontAddFile_ = need("FcConfigAppFontAddFile");
    FcConfigAppFontAddDir_ = need("FcConfigAppFontAddDir");
    FcConfigGetFonts_ = need("FcConfigGetFonts");
    fontconfig_ft2_new_face_substitute_ = need("fontconfig_ft2_new_face_substitute");
    FT_New_Face_ = need("FT_New_Face");
    pango_ft2_font_map_new_ = need("pango_ft2_font_map_new");
    pango_ft2_font_map_set_resolution_ = need("pango_ft2_font_map_set_resolution");
    pango_font_map_create_context_ = need("pango_font_map_create_context");
    pango_layout_new_ = need("pango_layout_new");
    pango_layout_set_text_ = need("pango_layout_set_text");
    pango_font_description_from_string_ = need("pango_font_description_from_string");
    pango_layout_set_font_description_ = need("pango_layout_set_font_description");
    pango_font_description_free_ = need("pango_font_description_free");
    pango_layout_set_width_ = need("pango_layout_set_width");
    pango_layout_set_wrap_ = need("pango_layout_set_wrap");
    pango_layout_get_extents_ = need("pango_layout_get_extents");
    g_object_unref_ = need("g_object_unref");
    pango_ft2_render_layout_ = need("pango_ft2_render_layout");
    g_object_set_data_ = need("g_object_set_data");
    where("hb_buffer_create");
    where("FcInit");
    where("FT_Init_FreeType");
    where("pango_layout_new");
    where("pango_ft2_font_map_new");
    where("g_free");
    where("g_object_unref");

    uint64_t t0 = mach_absolute_time();
    fontconfig_ft2_new_face_substitute_(counting_new_face);
    FcInit_();
    DIR *d = opendir(argv[1]);
    if (!d) { perror(argv[1]); return 2; }
    struct dirent *e;
    char path[4096];
    int added = 0;
    while ((e = readdir(d))) {
        size_t n = strlen(e->d_name);
        if (n > 4 && (!strcmp(e->d_name + n - 4, ".otf") || !strcmp(e->d_name + n - 4, ".ttf"))) {
            snprintf(path, sizeof path, "%s/%s", argv[1], e->d_name);
            added += FcConfigAppFontAddFile_(NULL, path) ? 1 : 0;
        }
    }
    closedir(d);
    uint64_t t1 = mach_absolute_time();
    printf("fonts_added %d\nhook_calls %d\ninit_ms %.2f\n", added, hook_calls, ms(t0, t1));

    P map = pango_ft2_font_map_new_();
    if (seen) g_object_set_data_(map, "dota2launcher-textlibs-fonts-seen", (P)seen); // before the map's first use
    pango_ft2_font_map_set_resolution_(map, 96, 96);
    P ctx = pango_font_map_create_context_(map);
    enum { PW = 900, PH = 1200, BW = 440, BH = 160 };
    FT_Bitmap page;
    memset(&page, 0, sizeof page);
    page.rows = PH; page.width = PW; page.pitch = PW; page.num_grays = 256; page.pixel_mode = FT_PIXEL_MODE_GRAY;
    page.buffer = calloc(PW * PH, 1);
    double cold = 0, warm = 0;
    int y = 0, pairs = 0;
    for (int f = 0; f < 8; f++)
        for (int s = 0; s < 2; s++) {
            char desc[128];
            snprintf(desc, sizeof desc, "%s %d", FAMILY[f], s ? 22 : 14);
            P fd = pango_font_description_from_string_(desc);
            for (int rep = 0; rep < 6; rep++) {
                uint64_t a = mach_absolute_time();
                P l = pango_layout_new_(ctx);
                pango_layout_set_font_description_(l, fd);
                pango_layout_set_width_(l, 400 * 1024);
                pango_layout_set_wrap_(l, 2);
                pango_layout_set_text_(l, TEXT[(f + s) % 4], -1);
                PangoRect ink, logical;
                pango_layout_get_extents_(l, &ink, &logical);
                if (rep == 0) {
                    FT_Bitmap b;
                    memset(&b, 0, sizeof b);
                    b.rows = BH; b.width = BW; b.pitch = BW; b.num_grays = 256; b.pixel_mode = FT_PIXEL_MODE_GRAY;
                    b.buffer = calloc(BW * BH, 1);
                    pango_ft2_render_layout_(&b, l, 4, 4);
                    printf("pair %-28s ink %d,%d %dx%d log %d,%d %dx%d bmp %016llx\n", desc, ink.x, ink.y, ink.width,
                           ink.height, logical.x, logical.y, logical.width, logical.height,
                           (unsigned long long)fnv(b.buffer, BW * BH));
                    free(b.buffer);
                    pairs++;
                    if (y < PH - 50) { pango_ft2_render_layout_(&page, l, (f % 2) * 450, y); y += logical.height / 1024 + 2; }
                }
                uint64_t b = mach_absolute_time();
                if (rep == 0) {
                    cold += ms(a, b);
                    printf("cold %-30s %7.3f ms\n", desc, ms(a, b));
                } else
                    warm += ms(a, b);
                g_object_unref_(l);
            }
            pango_font_description_free_(fd);
        }
    printf("pairs %d\nTOTAL cold_ms %.3f warm_ms_per_layout %.4f\n", pairs, cold, warm / (pairs * 5));
    if (argc == 4) {
        struct dirent **names;
        int n = scandir(argv[3], &names, NULL, alphasort);
        if (n < 0) { perror(argv[3]); return 2; }
        for (int i = 0; i < n; i++) {
            size_t len = strlen(names[i]->d_name);
            if (len > 4 && (!strcmp(names[i]->d_name + len - 4, ".otf") || !strcmp(names[i]->d_name + len - 4, ".ttf"))) {
                snprintf(path, sizeof path, "%s/%s", argv[3], names[i]->d_name);
                printf("extra file %s %d\n", names[i]->d_name, FcConfigAppFontAddFile_(NULL, path) ? 1 : 0);
            }
            free(names[i]);
        }
        free(names);
        printf("extra folder %d\n", FcConfigAppFontAddDir_(NULL, argv[3]) ? 1 : 0);
        int *app = FcConfigGetFonts_(NULL, 1); /* FcSetApplication; FcFontSet starts with int nfont */
        printf("app_fonts %d\n", app ? *app : -1);
    }
    FILE *o = fopen(argv[2], "wb");
    if (!o) { perror(argv[2]); return 2; }
    fprintf(o, "P5\n%d %d\n255\n", PW, PH);
    fwrite(page.buffer, 1, PW * PH, o);
    fclose(o);
    return 0;
}

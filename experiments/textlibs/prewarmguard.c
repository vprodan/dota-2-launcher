// prewarmguard <mode> <fonts-seen file> <font folder>: the font pre-warm's rules for font maps and threads
// (patches/textlibs/pango-0007-font-prewarm.patch). The pre-warm binds itself to the first PangoFcFontMap that asks for
// a fontset and to the thread that asks, and switches itself off for good (nothing more recorded, written or
// pre-warmed) when a hook runs for another font map or on another thread. The game's UI fonts are added as textbench
// adds them, a PangoFT2 font map at 96 dpi gets the file as object data (as textbench's -s), and layouts of a few
// (family, size) pairs are made; each prints its ink and logical extents ("layout" lines), so the output can be
// compared with Valve's libraries, which ignore the file. Modes:
//   one      the pairs on the one font map and thread, then the font map is released (its shutdown on its own thread:
//            recording ends, what was learned is still saved): the file must be written
//   twomaps  the pairs on the first font map, one on a second font map, the pairs again on the first: switched off at
//            the second map, so the file must not be written (and a stale <file>.tmp is removed at the load)
//   thread   the pairs on the main thread, two of them on a second thread with the same font map (one after the other,
//            joined), the pairs again on the main thread: switched off on the second thread; the file must not change
// src/textlibs/verify.sh runs it in the identity gate (check 5) with the game's libraries and the rebuilt ones; it
// also uses mode "one" with a full table it wrote itself to check that a new fontset takes the place of the least
// recently used entry. Like textbench it links against nothing of the game: it dlopen()s libpangoft2-1.0.dylib by its
// leaf name, so DYLD_LIBRARY_PATH decides which libraries load. Needs FONTCONFIG_PATH=<game>/core/panorama/fonts.
// Build (x86_64): clang -arch x86_64 -O2 prewarmguard.c -o prewarmguard
#include <dirent.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *P;
typedef struct { int x, y, width, height; } PangoRect;

static int (*FcInit_)(void);
static int (*FcConfigAppFontAddFile_)(P, const char *);
static P (*pango_ft2_font_map_new_)(void);
static void (*pango_ft2_font_map_set_resolution_)(P, double, double);
static P (*pango_font_map_create_context_)(P);
static P (*pango_layout_new_)(P);
static void (*pango_layout_set_text_)(P, const char *, int);
static P (*pango_font_description_from_string_)(const char *);
static void (*pango_layout_set_font_description_)(P, P);
static void (*pango_font_description_free_)(P);
static void (*pango_layout_get_extents_)(P, PangoRect *, PangoRect *);
static void (*g_object_unref_)(P);
static void (*g_object_set_data_)(P, const char *, P);

static void *need(const char *name) {
    void *f = dlsym(RTLD_DEFAULT, name);
    if (!f) { fprintf(stderr, "prewarmguard: %s not found\n", name); exit(2); }
    return f;
}
static void where(const char *name) {
    Dl_info info;
    if (!dladdr(need(name), &info) || !info.dli_fname) { fprintf(stderr, "prewarmguard: no image for %s\n", name); exit(2); }
    printf("lib %s %s\n", name, info.dli_fname);
}

static const char *PAIRS[] = {"Radiance 14", "Radiance Bold 22", "Reaver 14", "Reaver Bold 18", "Radiance Light 12"};
enum { NPAIRS = sizeof PAIRS / sizeof *PAIRS };
static const char *TEXT = "Radiant Victory 12:34 \xd0\x9f\xd0\xbe\xd0\xb1\xd0\xb5\xd0\xb4\xd0\xb0 \xce\x94\xce\xb9\xce\xb1";

static void layout(P map, const char *step, const char *desc) {
    P ctx = pango_font_map_create_context_(map);
    P fd = pango_font_description_from_string_(desc);
    P l = pango_layout_new_(ctx);
    PangoRect ink, logical;
    pango_layout_set_font_description_(l, fd);
    pango_layout_set_text_(l, TEXT, -1);
    pango_layout_get_extents_(l, &ink, &logical);
    printf("layout %s %-20s ink %d,%d %dx%d log %d,%d %dx%d\n", step, desc, ink.x, ink.y, ink.width, ink.height,
           logical.x, logical.y, logical.width, logical.height);
    g_object_unref_(l);
    pango_font_description_free_(fd);
    g_object_unref_(ctx);
}
static P new_map(void) {
    P map = pango_ft2_font_map_new_();
    pango_ft2_font_map_set_resolution_(map, 96, 96);
    return map;
}

static P thread_map;
static void *second_thread(void *unused) {
    (void)unused;
    layout(thread_map, "thread", PAIRS[0]);
    layout(thread_map, "thread", PAIRS[3]);
    return NULL;
}

int main(int argc, char **argv) {
    if (argc != 4 || (strcmp(argv[1], "one") && strcmp(argv[1], "twomaps") && strcmp(argv[1], "thread"))) {
        fprintf(stderr, "usage: prewarmguard one|twomaps|thread <fonts-seen file> <font folder>\n");
        return 2;
    }
    const char *mode = argv[1], *seen = argv[2];
    if (!dlopen("libpangoft2-1.0.dylib", RTLD_NOW | RTLD_GLOBAL)) { fprintf(stderr, "prewarmguard: %s\n", dlerror()); return 2; }
    FcInit_ = need("FcInit");
    FcConfigAppFontAddFile_ = need("FcConfigAppFontAddFile");
    pango_ft2_font_map_new_ = need("pango_ft2_font_map_new");
    pango_ft2_font_map_set_resolution_ = need("pango_ft2_font_map_set_resolution");
    pango_font_map_create_context_ = need("pango_font_map_create_context");
    pango_layout_new_ = need("pango_layout_new");
    pango_layout_set_text_ = need("pango_layout_set_text");
    pango_font_description_from_string_ = need("pango_font_description_from_string");
    pango_layout_set_font_description_ = need("pango_layout_set_font_description");
    pango_font_description_free_ = need("pango_font_description_free");
    pango_layout_get_extents_ = need("pango_layout_get_extents");
    g_object_unref_ = need("g_object_unref");
    g_object_set_data_ = need("g_object_set_data");
    where("pango_ft2_font_map_new");
    where("pango_layout_new");

    FcInit_();
    struct dirent **names;
    int n = scandir(argv[3], &names, NULL, alphasort), added = 0;
    if (n < 0) { perror(argv[3]); return 2; }
    char path[4096];
    for (int i = 0; i < n; i++) {
        size_t len = strlen(names[i]->d_name);
        if (len > 4 && (!strcmp(names[i]->d_name + len - 4, ".otf") || !strcmp(names[i]->d_name + len - 4, ".ttf"))) {
            snprintf(path, sizeof path, "%s/%s", argv[3], names[i]->d_name);
            added += FcConfigAppFontAddFile_(NULL, path) ? 1 : 0;
        }
        free(names[i]);
    }
    free(names);
    printf("fonts_added %d\n", added);

    P map = new_map();
    g_object_set_data_(map, "dota2launcher-textlibs-fonts-seen", (P)seen); // before the map's first use
    for (int i = 0; i < NPAIRS; i++) layout(map, "first", PAIRS[i]);
    if (!strcmp(mode, "twomaps")) {
        P map2 = new_map();
        layout(map2, "map2", PAIRS[1]);
        g_object_unref_(map2);
    } else if (!strcmp(mode, "thread")) {
        pthread_t t;
        thread_map = map;
        if (pthread_create(&t, NULL, second_thread, NULL) != 0 || pthread_join(t, NULL) != 0) {
            fprintf(stderr, "prewarmguard: no second thread\n");
            return 2;
        }
    }
    for (int i = 0; i < NPAIRS; i++) layout(map, "again", PAIRS[i]);
    if (!strcmp(mode, "one")) g_object_unref_(map);
    printf("done %s\n", mode);
    return 0;
}

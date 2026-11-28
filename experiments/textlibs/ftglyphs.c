// ftglyphs <font files...>: FreeType alone, compared glyph by glyph. For each font it prints the face's metrics
// (units per em, ascender, descender, height, bounding box) and, at 7 pixel sizes (10-28 px), the size metrics and,
// in 4 load modes (default, light, forced autohint, no hinting), one hash over every rendered glyph of the
// characters 32-382: its bitmap, advance, metrics and bitmap position.
//
// It links against nothing of the game: it dlopen()s libfreetype.dylib by its leaf name, so DYLD_LIBRARY_PATH decides
// which FreeType loads, and prints where it came from (the "lib" line). Used by src/textlibs/verify.sh: run once
// with the game's library and once with the rebuilt one; every line but "lib" must be identical.
// Build (x86_64, FreeType 2.5 headers): clang -arch x86_64 -O2 -I<freetype>/include ftglyphs.c -o ftglyphs
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ft2build.h>
#include FT_FREETYPE_H

static FT_Error (*Init)(FT_Library *);
static FT_Error (*NewFace)(FT_Library, const char *, FT_Long, FT_Face *);
static FT_Error (*SetPixelSizes)(FT_Face, FT_UInt, FT_UInt);
static FT_UInt (*CharIndex)(FT_Face, FT_ULong);
static FT_Error (*LoadGlyph)(FT_Face, FT_UInt, FT_Int32);
static FT_Error (*DoneFace)(FT_Face);

static void *need(void *lib, const char *name) {
    void *f = dlsym(lib, name);
    if (!f) { fprintf(stderr, "ftglyphs: %s not found\n", name); exit(2); }
    return f;
}
static void mix(uint64_t *h, uint64_t v) { *h ^= v; *h *= 1099511628211ULL; }

int main(int argc, char **argv) {
    void *lib = dlopen("libfreetype.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!lib) { fprintf(stderr, "ftglyphs: %s\n", dlerror()); return 2; }
    Init = need(lib, "FT_Init_FreeType");
    NewFace = need(lib, "FT_New_Face");
    SetPixelSizes = need(lib, "FT_Set_Pixel_Sizes");
    CharIndex = need(lib, "FT_Get_Char_Index");
    LoadGlyph = need(lib, "FT_Load_Glyph");
    DoneFace = need(lib, "FT_Done_Face");
    Dl_info info;
    if (dladdr((void *)Init, &info) && info.dli_fname) printf("lib FT_Init_FreeType %s\n", info.dli_fname);

    FT_Library L;
    if (Init(&L)) { fprintf(stderr, "ftglyphs: FT_Init_FreeType failed\n"); return 2; }
    static const int sizes[] = {10, 12, 14, 16, 18, 22, 28};
    static const FT_Int32 modes[] = {FT_LOAD_DEFAULT, FT_LOAD_TARGET_LIGHT, FT_LOAD_FORCE_AUTOHINT, FT_LOAD_NO_HINTING};
    int failed = 0;
    for (int i = 1; i < argc; i++) {
        const char *name = strrchr(argv[i], '/') ? strrchr(argv[i], '/') + 1 : argv[i];
        FT_Face f;
        if (NewFace(L, argv[i], 0, &f)) { printf("%s cannot be opened\n", name); failed = 1; continue; }
        printf("%s face upem %d asc %d desc %d height %d bbox %ld %ld %ld %ld\n", name, f->units_per_EM, f->ascender,
               f->descender, f->height, f->bbox.xMin, f->bbox.yMin, f->bbox.xMax, f->bbox.yMax);
        for (int s = 0; s < 7; s++) {
            SetPixelSizes(f, 0, sizes[s]);
            FT_Size_Metrics *m = &f->size->metrics;
            printf("%s %d size asc %ld desc %ld height %ld maxadv %ld\n", name, sizes[s], m->ascender, m->descender,
                   m->height, m->max_advance);
            for (int k = 0; k < 4; k++) {
                uint64_t h = 1469598103934665603ULL;
                int n = 0;
                for (unsigned ch = 32; ch < 383; ch++) {
                    FT_UInt g = CharIndex(f, ch);
                    if (!g || LoadGlyph(f, g, modes[k] | FT_LOAD_RENDER)) continue;
                    FT_GlyphSlot sl = f->glyph;
                    n++;
                    long mt[8] = {sl->advance.x, sl->advance.y, sl->metrics.width, sl->metrics.height,
                                  sl->metrics.horiBearingX, sl->metrics.horiBearingY, sl->bitmap_left, sl->bitmap_top};
                    for (int q = 0; q < 8; q++) mix(&h, (uint64_t)mt[q]);
                    for (int r = 0; r < (int)sl->bitmap.rows; r++)
                        for (int x = 0; x < (int)sl->bitmap.width; x++) mix(&h, sl->bitmap.buffer[r * sl->bitmap.pitch + x]);
                }
                printf("%s %d m%d n%d %016llx\n", name, sizes[s], k, n, (unsigned long long)h);
            }
        }
        DoneFace(f);
    }
    return failed;
}

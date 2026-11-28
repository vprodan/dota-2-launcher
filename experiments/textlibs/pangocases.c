// pangocases [-s <fonts-seen file>] <font folder> <out.pgm>: Pango itself, more widely than textbench's 16 pairs. The game's fonts are added
// as textbench adds them (FcConfigAppFontAddFile, the game's Fontconfig rules) and a PangoFT2 font map at 96 dpi lays
// out about 90 cases: Latin, Cyrillic, Greek, Vietnamese, Polish, Turkish and Czech text, combining marks, scripts the
// game's fonts on disk do not cover (Arabic, Hebrew, Thai, Japanese, Korean, Chinese, Devanagari, symbols: Pango's
// missing-glyph path), mixed directions, tabs, empty lines and line separators; widths from 60 to 400 px and no width,
// the three wrap modes, the three ellipsize modes with one line, a line count and a height, line spacing, alignment,
// justification, indents, single-paragraph mode, a right-to-left base direction, a rotated context; Pango markup
// (weights, styles, sizes, colours, underlines, strikethrough, letter spacing, rise, fonts, languages, gravity,
// fallback, entities) and a markup error; an attribute list built as Panorama builds one (weight, style, absolute
// size, letter spacing, underline, strikethrough, family, stretch, a shape attribute, pango_attr_list_change) with
// an attribute iterator walk. For each case it prints the layout's extents, line count, wrap, ellipsis and
// missing-glyph state; per line its extents, baseline, start, length, direction and x ranges; per run the item, the
// font Pango chose and a hash of the glyphs (ids, widths, offsets, clusters); hashes of the log attributes, of
// index_to_pos for every character and of xy_to_index over a grid; the cursor positions and visual cursor moves; and a
// hash of the bitmap that PangoFT2 renders, also with pango_ft2_render_transformed per run as Panorama draws. Before
// the cases: the font map's families and, for 15 fonts, the context's metrics; after them how often PangoFT2 called
// the counting FT_New_Face it was given with pango_ft2_new_face_substitute (Valve's hook, which Panorama imports).
// The case bitmaps are written as one page to <out.pgm>.
//
// Like textbench it links against nothing of the game: it dlopen()s libpangoft2-1.0.dylib by its leaf name, so
// DYLD_LIBRARY_PATH decides which libraries load, and prints where Pango, PangoFT2, HarfBuzz, Fontconfig, FreeType,
// GLib and GObject came from ("lib" lines). Used by src/textlibs/verify.sh: run once with the game's libraries and
// once with the rebuilt ones first in DYLD_LIBRARY_PATH; every line but "lib" and "time" and the page must be
// identical. Needs FONTCONFIG_PATH=<game>/core/panorama/fonts. -s gives the rebuilt PangoFT2's font pre-warm a file of
// its own, as in textbench (verify.sh runs the rebuilt libraries once cold and once pre-warmed).
// Build (x86_64; Pango 1.36, GLib 2.42, Fontconfig and FreeType headers; calls go through dlsym, nothing is linked):
//   clang -arch x86_64 -O2 -I<pango> -I<glib-2.0> -I<fontconfig> -I<freetype>/include pangocases.c -o pangocases
#include <dlfcn.h>
#include <dirent.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pango/pangoft2.h>

// every library function is called through a pointer from dlsym: P(name)(...)
#define FUNCS(X) \
    X(FcInit) X(FcConfigAppFontAddFile) X(g_free) X(g_object_unref) X(g_error_free) \
    X(pango_ft2_font_map_new) X(pango_ft2_font_map_set_resolution) X(pango_font_map_create_context) \
    X(pango_font_map_list_families) X(pango_font_family_get_name) X(pango_font_family_is_monospace) \
    X(pango_context_get_metrics) X(pango_context_set_language) X(pango_context_set_base_dir) \
    X(pango_context_set_matrix) X(pango_context_get_font_description) X(pango_context_load_font) \
    X(pango_font_metrics_get_ascent) X(pango_font_metrics_get_descent) X(pango_font_metrics_get_approximate_char_width) \
    X(pango_font_metrics_get_approximate_digit_width) X(pango_font_metrics_get_underline_position) \
    X(pango_font_metrics_get_underline_thickness) X(pango_font_metrics_get_strikethrough_position) \
    X(pango_font_metrics_get_strikethrough_thickness) X(pango_font_metrics_unref) X(pango_font_get_metrics) \
    X(pango_font_describe) X(pango_font_describe_with_absolute_size) X(pango_font_description_to_string) \
    X(pango_font_description_from_string) X(pango_font_description_free) X(pango_language_from_string) \
    X(pango_layout_new) X(pango_layout_set_text) X(pango_layout_set_markup) X(pango_layout_set_font_description) \
    X(pango_layout_set_width) X(pango_layout_set_height) X(pango_layout_set_wrap) X(pango_layout_set_ellipsize) \
    X(pango_layout_set_spacing) X(pango_layout_set_alignment) X(pango_layout_set_justify) X(pango_layout_set_indent) \
    X(pango_layout_set_single_paragraph_mode) X(pango_layout_set_auto_dir) X(pango_layout_set_attributes) \
    X(pango_layout_get_extents) X(pango_layout_get_line_count) X(pango_layout_is_wrapped) \
    X(pango_layout_is_ellipsized) X(pango_layout_get_unknown_glyphs_count) X(pango_layout_get_iter) \
    X(pango_layout_get_log_attrs_readonly) X(pango_layout_index_to_pos) X(pango_layout_xy_to_index) \
    X(pango_layout_get_cursor_pos) X(pango_layout_move_cursor_visually) X(pango_layout_get_line_readonly) \
    X(pango_layout_index_to_line_x) X(pango_layout_get_baseline) X(pango_layout_context_changed) \
    X(pango_layout_line_get_x_ranges) X(pango_layout_line_get_extents) X(pango_layout_iter_free) \
    X(pango_layout_iter_next_line) X(pango_layout_iter_next_run) X(pango_layout_iter_get_line_readonly) \
    X(pango_layout_iter_get_run_readonly) X(pango_layout_iter_get_line_extents) X(pango_layout_iter_get_run_extents) \
    X(pango_layout_iter_get_baseline) X(pango_layout_iter_get_index) X(pango_extents_to_pixels) \
    X(pango_parse_markup) X(pango_attr_list_new) X(pango_attr_list_insert) X(pango_attr_list_change) \
    X(pango_attr_list_unref) X(pango_attr_list_get_iterator) X(pango_attr_iterator_next) \
    X(pango_attr_iterator_range) X(pango_attr_iterator_get_font) X(pango_attr_iterator_destroy) \
    X(pango_attr_weight_new) X(pango_attr_style_new) X(pango_attr_size_new) X(pango_attr_size_new_absolute) \
    X(pango_attr_letter_spacing_new) X(pango_attr_underline_new) X(pango_attr_strikethrough_new) \
    X(pango_attr_family_new) X(pango_attr_stretch_new) X(pango_attr_shape_new) X(pango_attr_type_register) \
    X(pango_ft2_render_layout) X(pango_ft2_render_transformed) X(pango_ft2_new_face_substitute) X(FT_New_Face) \
    X(g_object_set_data)
#define DECL(n) static __typeof__(n) *p_##n;
FUNCS(DECL)
#define P(n) (*p_##n)

static void *need(const char *name) {
    void *f = dlsym(RTLD_DEFAULT, name);
    if (!f) { fprintf(stderr, "pangocases: %s not found\n", name); exit(2); }
    return f;
}
static void where(const char *name) {
    Dl_info info;
    if (!dladdr(need(name), &info) || !info.dli_fname) { fprintf(stderr, "pangocases: no image for %s\n", name); exit(2); }
    printf("lib %s %s\n", name, info.dli_fname);
}
static double ms(uint64_t a, uint64_t b) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (b - a) * (double)tb.numer / tb.denom / 1e6;
}
static void mix(uint64_t *h, uint64_t v) {
    for (int i = 0; i < 8; i++) { *h ^= (v >> (8 * i)) & 0xff; *h *= 1099511628211ULL; }
}
static uint64_t fnv(const unsigned char *p, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ULL; }
    return h;
}
static int by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }
static const char *next_char(const char *c) { // UTF-8: past one character
    if (*c) c++;
    while ((*c & 0xc0) == 0x80) c++;
    return c;
}
static int hook_calls;
static FT_Error counting_new_face(FT_Library lib, const char *path, FT_Long index, FT_Face *face) {
    hook_calls++;
    return P(FT_New_Face)(lib, path, index, face);
}
static void rect(const char *what, PangoRectangle r) { printf(" %s %d,%d %dx%d", what, r.x, r.y, r.width, r.height); }

// the texts (UTF-8)
static const char *T_LATIN = "The quick brown fox jumps over the lazy dog. Radiant Victory 12:34 \xe2\x80\x94 Kills 27\xe2\x80\x93" "19, "
                             "+1,200 XP; \xe2\x80\x9cquotes\xe2\x80\x9d \xe2\x80\x98single\xe2\x80\x99 \xe2\x80\xa6 fi fl ffi AV To Wa 0123456789";
static const char *T_PARA = "Shadow Fiend gains 2 souls per hero kill.\nRequiem of Souls releases 18 lines of demonic energy, dealing "
                            "damage and slowing enemies.\n\nPassive: Necromastery stores up to 20 souls.\tTab\tstops\tend";
static const char *TEXTS[][2] = {
    {"latin", NULL},
    {"para", NULL},
    {"cyrillic", "\xd0\x9f\xd0\xbe\xd0\xb1\xd0\xb5\xd0\xb4\xd0\xb0 \xd1\x81\xd0\xb8\xd0\xbb \xd0\xa1\xd0\xb2\xd0\xb5\xd1\x82\xd0\xb0! "
                 "\xd0\x81\xd0\xb6\xd0\xb8\xd0\xba \xd0\xb2 \xd1\x82\xd1\x83\xd0\xbc\xd0\xb0\xd0\xbd\xd0\xb5 \xe2\x80\x94 "
                 "\xd0\x96\xd0\xa9\xd0\xae\xd0\xaf \xd0\xb6\xd1\x89\xd1\x8e\xd1\x8f \xd0\x81\xd1\x91 \xd0\x87\xd1\x97 \xd0\x84\xd1\x94"},
    {"greek", "\xce\x95\xce\xbb\xce\xbb\xce\xb7\xce\xbd\xce\xb9\xce\xba\xce\xac: \xce\x91\xce\x92\xce\x93\xce\x94\xce\x95\xce\x96\xce\x97\xce\x98 "
              "\xce\xb1\xce\xb2\xce\xb3\xce\xb4\xce\xb5\xce\xb6\xce\xb7\xce\xb8 \xcf\x89\xcf\x8e\xce\x86\xce\x88"},
    {"vietnamese", "Ti\xe1\xba\xbfng Vi\xe1\xbb\x87t: Chi\xe1\xba\xbfn th\xe1\xba\xafng c\xe1\xbb\xa7" "a phe \xc3\x81nh S\xc3\xa1ng \xe1\xbb\x9f \xe1\xba\xa2i \xc4\x90\xe1\xba\xa7u"},
    {"combining", "Combining: e\xcc\x81 a\xcc\x80 o\xcc\x82 n\xcc\x83 u\xcc\x88 A\xcc\x8a c\xcc\xa7 i\xcc\x87\xcc\x81 x\xcc\xb2\xcc\xb2"},
    {"european", "Za\xc5\xbc\xc3\xb3\xc5\x82\xc4\x87 g\xc4\x99\xc5\x9bl\xc4\x85 ja\xc5\xba\xc5\x84 \xc2\xb7 \xc4\xb0stanbul \xc4\xb1\xc4\x9f\xc3\xbc\xc5\x9f\xc3\xb6\xc3\xa7 "
                 "\xc2\xb7 P\xc5\x99\xc3\xadli\xc5\xa1 \xc5\xbelu\xc5\xa5ou\xc4\x8dk\xc3\xbd k\xc5\xaf\xc5\x88 \xc3\x9f \xc3\x86\xc3\x98\xc3\x85"},
    {"arabic", "\xd8\xa7\xd9\x84\xd9\x86\xd8\xb5\xd8\xb1 \xd9\x84\xd9\x84\xd9\x82\xd9\x88\xd9\x89 \xd9\xa1\xd9\xa2\xd9\xa3 123 abc"},
    {"hebrew", "\xd7\xa9\xd7\x9c\xd7\x95\xd7\x9d \xd7\xa2\xd7\x95\xd7\x9c\xd7\x9d abc 123 \xd7\x9e\xd7\xa0\xd7\xa6\xd7\x97"},
    {"thai", "\xe0\xb8\x8a\xe0\xb8\xb1\xe0\xb8\xa2\xe0\xb8\x8a\xe0\xb8\x99\xe0\xb8\xb0\xe0\xb8\x82\xe0\xb8\xad\xe0\xb8\x87 \xe0\xb8\xa0\xe0\xb8\xb2\xe0\xb8\xa9\xe0\xb8\xb2\xe0\xb9\x84\xe0\xb8\x97\xe0\xb8\xa2"},
    {"japanese", "\xe3\x83\xac\xe3\x83\x87\xe3\x82\xa3\xe3\x82\xa2\xe3\x83\xb3\xe3\x83\x88\xe3\x81\xae\xe5\x8b\x9d\xe5\x88\xa9 "
                 "\xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e\xe3\x80\x81\xe5\x8f\xa5\xe7\x82\xb9\xe3\x80\x82\xef\xbd\xb6\xef\xbe\x80\xef\xbd\xb6\xef\xbe\x85"},
    {"korean", "\xeb\x9e\x98\xeb\x94\x94\xec\x96\xb8\xed\x8a\xb8 \xec\x8a\xb9\xeb\xa6\xac \xed\x95\x9c\xea\xb5\xad\xec\x96\xb4"},
    {"chinese", "\xe5\xa4\xa9\xe8\xbe\x89\xe8\x8e\xb7\xe8\x83\x9c \xe7\xae\x80\xe4\xbd\x93\xe4\xb8\xad\xe6\x96\x87 \xe7\xb9\x81\xe9\xab\x94\xe4\xb8\xad\xe6\x96\x87"},
    {"devanagari", "\xe0\xa4\xb9\xe0\xa4\xbf\xe0\xa4\xa8\xe0\xa5\x8d\xe0\xa4\xa6\xe0\xa5\x80 \xe0\xa4\xb5\xe0\xa4\xbf\xe0\xa4\x9c\xe0\xa4\xaf"},
    {"mixed-bidi", "abc \xd7\x90\xd7\x91\xd7\x92 def 123 \xd8\xa7\xd8\xa8\xd8\xaa ghi (456)"},
    {"symbols", "GG \xf0\x9f\x98\x80\xf0\x9f\x91\x8d \xe2\x98\x85 \xe2\x99\xa5 \xe2\x9c\x93 \xe2\x82\xac \xc2\xa3 \xc2\xa5 \xc2\xa9 \xc2\xae \xe2\x84\xa2 \xc2\xbd \xe2\x88\x9e \xef\xbf\xbd"},
    {"longword", "Supercalifragilisticexpialidocious_with_no_breaks_at_all_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"},
    {"emptylines", "first\n\n\nlast\n"},
    {"empty", ""},
    {"separators", "one\r\ntwo\rthree\xe2\x80\xa8" "four\xe2\x80\xa9" "five\x0bsix"},
    {"spaces", "   leading and trailing   \xc2\xa0nbsp\xc2\xa0 \xe2\x80\x8bzwsp\xe2\x80\x8b \xe2\x80\x89thin "},
};
static const char *FONTS[] = {"Radiance 14", "Radiance Bold 22px", "Radiance Semi-Bold Italic 11", "Reaver 18", "Reaver Bold 9",
                              "Radiance Light Italic 30", "Radiance Black 40px", "Bangers 24", "Grenze Bold 13", "Creepster 20",
                              "UnifrakturCook Bold 15", "Ravenhook 17", "Radiance Ultra-Light 12", "sans 12", "Arial Bold 16"};
static const char *MARKUP[] = {
    "<b>Bold</b> <i>Italic</i> <span size=\"x-large\" foreground=\"#ff0000\">Big red</span> <u>under</u> <s>strike</s> "
    "<span underline=\"double\">double</span> <span underline=\"low\">low</span> <span underline=\"error\">error</span> "
    "<span letter_spacing=\"3072\">spaced</span> <sup>sup</sup> <sub>sub</sub> <span rise=\"4096\">rise</span> "
    "<small>small</small> <big>big</big> <tt>tt</tt>",
    "<span font_family=\"Reaver\" weight=\"bold\">Reaver Bold</span> <span font_desc=\"Radiance Light 20px\">Light 20px</span> "
    "<span stretch=\"condensed\">cond</span> <span variant=\"smallcaps\">Small Caps</span> <span style=\"oblique\">obl</span> "
    "<span weight=\"900\">w900</span> <span weight=\"200\">w200</span> &amp; &lt;tag&gt; &#x263A; &#169;",
    "<span lang=\"ja\">\xe6\x97\xa5\xe6\x9c\xac</span> <span lang=\"ar\">\xd8\xb9\xd8\xb1\xd8\xa8\xd9\x8a</span> "
    "<span gravity=\"east\">grav</span> <span fallback=\"false\">no fallback \xe2\x98\x83</span> "
    "<span strikethrough_color=\"blue\" strikethrough=\"true\">sc</span> <span underline_color=\"#00ff00\" underline=\"single\">uc</span> "
    "<span background=\"#202020\">bg</span> <span size=\"8000\">8pt</span> <span size=\"smaller\">smaller</span>",
};

enum { CW = 480, CH = 150, MAXCASES = 160 };
static FT_Bitmap page;
static int ncases;
static PangoContext *ctx;
static double cold_total;

static FT_Bitmap bitmap(int w, int h) {
    FT_Bitmap b;
    memset(&b, 0, sizeof b);
    b.rows = h; b.width = w; b.pitch = w; b.num_grays = 256; b.pixel_mode = FT_PIXEL_MODE_GRAY;
    b.buffer = calloc((size_t)w * h, 1);
    return b;
}

static const char *font_string(PangoFont *font) {
    static char s[256];
    if (!font) return "-";
    PangoFontDescription *d = P(pango_font_describe_with_absolute_size)(font);
    char *t = P(pango_font_description_to_string)(d);
    snprintf(s, sizeof s, "%s", t);
    for (char *c = s; *c; c++) if (*c == ' ') *c = '_';
    P(g_free)(t);
    P(pango_font_description_free)(d);
    return s;
}

// one layout, printed and rendered
static void dump(const char *name, PangoLayout *l, const char *text) {
    PangoRectangle ink, logical;
    uint64_t t0 = mach_absolute_time();
    P(pango_layout_get_extents)(l, &ink, &logical);
    cold_total += ms(t0, mach_absolute_time());
    printf("case %d %s", ncases, name);
    rect("ink", ink); rect("log", logical);
    printf(" lines %d wrapped %d ellipsized %d unknown %d baseline %d\n", P(pango_layout_get_line_count)(l),
           P(pango_layout_is_wrapped)(l), P(pango_layout_is_ellipsized)(l), P(pango_layout_get_unknown_glyphs_count)(l),
           P(pango_layout_get_baseline)(l));
    PangoLayoutIter *it = P(pango_layout_get_iter)(l);
    int line = 0;
    do {
        PangoLayoutLine *ln = P(pango_layout_iter_get_line_readonly)(it);
        PangoRectangle li, ll;
        P(pango_layout_iter_get_line_extents)(it, &li, &ll);
        printf("  line %d start %d len %d par %d dir %d base %d", line, ln->start_index, ln->length, ln->is_paragraph_start,
               ln->resolved_dir, P(pango_layout_iter_get_baseline)(it));
        rect("ink", li); rect("log", ll);
        int *ranges = NULL, n = 0;
        P(pango_layout_line_get_x_ranges)(ln, ln->start_index, ln->start_index + ln->length, &ranges, &n);
        printf(" ranges");
        for (int i = 0; i < n; i++) printf(" %d-%d", ranges[2 * i], ranges[2 * i + 1]);
        P(g_free)(ranges);
        printf("\n");
        line++;
    } while (P(pango_layout_iter_next_line)(it));
    P(pango_layout_iter_free)(it);
    it = P(pango_layout_get_iter)(l);
    do {
        PangoLayoutRun *run = P(pango_layout_iter_get_run_readonly)(it);
        if (!run) { printf("  run end-of-line index %d\n", P(pango_layout_iter_get_index)(it)); continue; }
        PangoRectangle ri, rl;
        P(pango_layout_iter_get_run_extents)(it, &ri, &rl);
        PangoItem *item = run->item;
        PangoGlyphString *g = run->glyphs;
        uint64_t h = 1469598103934665603ULL;
        for (int i = 0; i < g->num_glyphs; i++) {
            mix(&h, g->glyphs[i].glyph); mix(&h, (uint32_t)g->glyphs[i].geometry.width);
            mix(&h, (uint32_t)g->glyphs[i].geometry.x_offset); mix(&h, (uint32_t)g->glyphs[i].geometry.y_offset);
            mix(&h, g->glyphs[i].attr.is_cluster_start); mix(&h, (uint32_t)g->log_clusters[i]);
        }
        printf("  run off %d len %d chars %d level %d script %d gravity %d font %s glyphs %d hash %016llx", item->offset,
               item->length, item->num_chars, item->analysis.level, item->analysis.script, item->analysis.gravity,
               font_string(item->analysis.font), g->num_glyphs, (unsigned long long)h);
        rect("ink", ri); rect("log", rl);
        printf("\n");
    } while (P(pango_layout_iter_next_run)(it));
    P(pango_layout_iter_free)(it);

    int nattrs = 0;
    const PangoLogAttr *la = P(pango_layout_get_log_attrs_readonly)(l, &nattrs);
    uint64_t h = 1469598103934665603ULL;
    for (int i = 0; i < nattrs; i++) {
        uint32_t bits = la[i].is_line_break | la[i].is_mandatory_break << 1 | la[i].is_char_break << 2 | la[i].is_white << 3 |
                        la[i].is_cursor_position << 4 | la[i].is_word_start << 5 | la[i].is_word_end << 6 |
                        la[i].is_sentence_boundary << 7 | la[i].is_sentence_start << 8 | la[i].is_sentence_end << 9 |
                        la[i].backspace_deletes_character << 10 | la[i].is_expandable_space << 11 | la[i].is_word_boundary << 12;
        mix(&h, bits);
    }
    printf("  logattrs %d %016llx", nattrs, (unsigned long long)h);
    // every character's position and cursor; visual moves from each
    size_t len = strlen(text);
    uint64_t hp = 1469598103934665603ULL, hc = hp, hm = hp;
    for (const char *c = text;; c = next_char(c)) {
        int index = (int)(c - text);
        PangoRectangle pos, strong, weak;
        P(pango_layout_index_to_pos)(l, index, &pos);
        mix(&hp, (uint32_t)pos.x); mix(&hp, (uint32_t)pos.y); mix(&hp, (uint32_t)pos.width); mix(&hp, (uint32_t)pos.height);
        P(pango_layout_get_cursor_pos)(l, index, &strong, &weak);
        mix(&hc, (uint32_t)strong.x); mix(&hc, (uint32_t)strong.y); mix(&hc, (uint32_t)strong.height);
        mix(&hc, (uint32_t)weak.x); mix(&hc, (uint32_t)weak.y);
        for (int dir = -1; dir <= 1; dir += 2) {
            int ni = 0, nt = 0;
            P(pango_layout_move_cursor_visually)(l, TRUE, index, 0, dir, &ni, &nt);
            mix(&hm, (uint32_t)ni); mix(&hm, (uint32_t)nt);
        }
        int lx_line = 0, lx = 0;
        P(pango_layout_index_to_line_x)(l, index, FALSE, &lx_line, &lx);
        mix(&hp, (uint32_t)lx_line); mix(&hp, (uint32_t)lx);
        if ((size_t)index >= len) break;
    }
    // a grid of points over the layout and around it
    uint64_t hx = 1469598103934665603ULL;
    int gw = logical.width > 0 ? logical.width : 50 * PANGO_SCALE, gh = logical.height > 0 ? logical.height : 20 * PANGO_SCALE;
    for (int y = -gh / 8; y <= gh + gh / 8; y += gh / 12 + 1)
        for (int x = -gw / 16; x <= gw + gw / 16; x += gw / 24 + 1) {
            int index = 0, trailing = 0;
            int inside = P(pango_layout_xy_to_index)(l, x, y, &index, &trailing);
            mix(&hx, (uint32_t)inside); mix(&hx, (uint32_t)index); mix(&hx, (uint32_t)trailing);
        }
    printf(" pos %016llx cursor %016llx moves %016llx xy %016llx\n", (unsigned long long)hp, (unsigned long long)hc,
           (unsigned long long)hm, (unsigned long long)hx);

    // rendered: the layout, and each run with pango_ft2_render_transformed (Panorama's call) at a slant
    FT_Bitmap b = bitmap(CW, CH);
    P(pango_ft2_render_layout)(&b, l, 4, 4);
    uint64_t hb = fnv(b.buffer, (size_t)CW * CH);
    FT_Bitmap t = bitmap(CW, CH);
    PangoMatrix m = {1.0, 0.2, -0.1, 1.0, 0, 0};
    it = P(pango_layout_get_iter)(l);
    do {
        PangoLayoutRun *run = P(pango_layout_iter_get_run_readonly)(it);
        if (!run) continue;
        PangoRectangle rl;
        P(pango_layout_iter_get_run_extents)(it, NULL, &rl);
        P(pango_ft2_render_transformed)(&t, &m, run->item->analysis.font, run->glyphs, rl.x + 8 * PANGO_SCALE,
                                        P(pango_layout_iter_get_baseline)(it) + 4 * PANGO_SCALE);
    } while (P(pango_layout_iter_next_run)(it));
    P(pango_layout_iter_free)(it);
    printf("  bitmap %016llx transformed %016llx\n", (unsigned long long)hb, (unsigned long long)fnv(t.buffer, (size_t)CW * CH));
    if (ncases < MAXCASES) {
        int ox = (ncases % 2) * CW, oy = (ncases / 2) * CH;
        for (int y = 0; y < CH; y++) memcpy(page.buffer + (size_t)(oy + y) * page.pitch + ox, b.buffer + (size_t)y * CW, CW);
    }
    free(b.buffer); free(t.buffer);
    ncases++;
}

typedef struct {
    int width, height, wrap, ellipsize, spacing, align, justify, indent, single, rtl;
} Opts;
static const Opts PLAIN = {-1, -1, PANGO_WRAP_WORD, PANGO_ELLIPSIZE_NONE, 0, PANGO_ALIGN_LEFT, 0, 0, 0, 0};

static PangoLayout *layout(const char *font, const Opts *o) {
    PangoLayout *l = P(pango_layout_new)(ctx);
    PangoFontDescription *fd = P(pango_font_description_from_string)(font);
    P(pango_layout_set_font_description)(l, fd);
    P(pango_font_description_free)(fd);
    P(pango_layout_set_width)(l, o->width < 0 ? -1 : o->width * PANGO_SCALE);
    if (o->height != -1) P(pango_layout_set_height)(l, o->height < 0 ? o->height : o->height * PANGO_SCALE);
    P(pango_layout_set_wrap)(l, o->wrap);
    P(pango_layout_set_ellipsize)(l, o->ellipsize);
    P(pango_layout_set_spacing)(l, o->spacing * PANGO_SCALE);
    P(pango_layout_set_alignment)(l, o->align);
    P(pango_layout_set_justify)(l, o->justify);
    P(pango_layout_set_indent)(l, o->indent * PANGO_SCALE);
    P(pango_layout_set_single_paragraph_mode)(l, o->single);
    return l;
}

static void text_case(const char *name, const char *font, const char *text, const Opts *o, const char *lang) {
    char full[256];
    snprintf(full, sizeof full, "%s/%s/w%d/h%d/wrap%d/ell%d/sp%d/al%d/j%d/in%d/sg%d/rtl%d/%s", name, font, o->width, o->height,
             o->wrap, o->ellipsize, o->spacing, o->align, o->justify, o->indent, o->single, o->rtl, lang ? lang : "-");
    for (char *c = full; *c; c++) if (*c == ' ') *c = '_';
    if (lang) P(pango_context_set_language)(ctx, P(pango_language_from_string)(lang));
    P(pango_context_set_base_dir)(ctx, o->rtl ? PANGO_DIRECTION_RTL : PANGO_DIRECTION_LTR);
    PangoLayout *l = layout(font, o);
    if (o->rtl) P(pango_layout_set_auto_dir)(l, FALSE);
    P(pango_layout_set_text)(l, text, -1);
    dump(full, l, text);
    P(g_object_unref)(l);
    P(pango_context_set_base_dir)(ctx, PANGO_DIRECTION_LTR);
    P(pango_context_set_language)(ctx, P(pango_language_from_string)("en-us"));
}

int main(int argc, char **argv) {
    const char *seen = NULL;
    if (argc > 2 && !strcmp(argv[1], "-s")) { seen = argv[2]; argv += 2; argc -= 2; }
    if (argc != 3) { fprintf(stderr, "usage: pangocases [-s <fonts-seen file>] <font folder> <out.pgm>\n"); return 2; }
    if (!dlopen("libpangoft2-1.0.dylib", RTLD_NOW | RTLD_GLOBAL)) { fprintf(stderr, "pangocases: %s\n", dlerror()); return 2; }
#define LOAD(n) p_##n = need(#n);
    FUNCS(LOAD)
    where("pango_layout_new"); where("pango_ft2_font_map_new"); where("hb_buffer_create"); where("FcInit");
    where("FT_Init_FreeType"); where("g_free"); where("g_object_unref");

    P(FcInit)();
    DIR *d = opendir(argv[1]);
    if (!d) { perror(argv[1]); return 2; }
    struct dirent **names;
    closedir(d);
    int nfiles = scandir(argv[1], &names, NULL, alphasort), added = 0;
    char path[4096];
    for (int i = 0; i < nfiles; i++) {
        size_t n = strlen(names[i]->d_name);
        if (n > 4 && (!strcmp(names[i]->d_name + n - 4, ".otf") || !strcmp(names[i]->d_name + n - 4, ".ttf"))) {
            snprintf(path, sizeof path, "%s/%s", argv[1], names[i]->d_name);
            added += P(FcConfigAppFontAddFile)(NULL, (const FcChar8 *)path) ? 1 : 0;
        }
        free(names[i]);
    }
    free(names);
    printf("fonts_added %d\n", added);

    P(pango_ft2_new_face_substitute)(counting_new_face); // PangoFT2's FT_New_Face hook (Valve's), as Panorama sets it
    PangoFontMap *map = P(pango_ft2_font_map_new)();
    if (seen) P(g_object_set_data)((GObject *)map, "dota2launcher-textlibs-fonts-seen", (gpointer)seen); // before its first use
    P(pango_ft2_font_map_set_resolution)((PangoFT2FontMap *)map, 96, 96);
    ctx = P(pango_font_map_create_context)(map);
    P(pango_context_set_language)(ctx, P(pango_language_from_string)("en-us"));
    page = bitmap(2 * CW, CH * (MAXCASES / 2));

    PangoFontFamily **families = NULL;
    int nfam = 0;
    P(pango_font_map_list_families)(map, &families, &nfam);
    char **fam = calloc((size_t)nfam, sizeof *fam);
    for (int i = 0; i < nfam; i++) fam[i] = strdup(P(pango_font_family_get_name)(families[i]));
    qsort(fam, (size_t)nfam, sizeof *fam, by_name);
    printf("families %d", nfam);
    for (int i = 0; i < nfam; i++) printf(" [%s]", fam[i]);
    printf("\n");
    P(g_free)(families);

    for (size_t f = 0; f < sizeof FONTS / sizeof *FONTS; f++) {
        PangoFontDescription *fd = P(pango_font_description_from_string)(FONTS[f]);
        PangoFontMetrics *m = P(pango_context_get_metrics)(ctx, fd, NULL);
        PangoFont *font = P(pango_context_load_font)(ctx, fd);
        PangoFontMetrics *fm = font ? P(pango_font_get_metrics)(font, P(pango_language_from_string)("ru")) : NULL;
        printf("metrics %s: asc %d desc %d char %d digit %d ul %d/%d st %d/%d font %s ru-asc %d ru-char %d\n", FONTS[f],
               P(pango_font_metrics_get_ascent)(m), P(pango_font_metrics_get_descent)(m),
               P(pango_font_metrics_get_approximate_char_width)(m), P(pango_font_metrics_get_approximate_digit_width)(m),
               P(pango_font_metrics_get_underline_position)(m), P(pango_font_metrics_get_underline_thickness)(m),
               P(pango_font_metrics_get_strikethrough_position)(m), P(pango_font_metrics_get_strikethrough_thickness)(m),
               font_string(font), fm ? P(pango_font_metrics_get_ascent)(fm) : -1,
               fm ? P(pango_font_metrics_get_approximate_char_width)(fm) : -1);
        if (fm) P(pango_font_metrics_unref)(fm);
        if (font) P(g_object_unref)(font);
        P(pango_font_metrics_unref)(m);
        P(pango_font_description_free)(fd);
    }

    // every text in two fonts at 300 px, word wrap
    Opts o = PLAIN;
    o.width = 300;
    for (size_t t = 0; t < sizeof TEXTS / sizeof *TEXTS; t++) {
        const char *text = t == 0 ? T_LATIN : t == 1 ? T_PARA : TEXTS[t][1];
        text_case(TEXTS[t][0], "Radiance 15", text, &o, NULL);
        text_case(TEXTS[t][0], "Reaver Bold 12", text, &o, NULL);
    }
    // languages the context names (font choice and line breaking)
    text_case("arabic", "Radiance 15", TEXTS[7][1], &o, "ar");
    text_case("japanese", "Radiance 15", TEXTS[10][1], &o, "ja");
    text_case("thai", "Radiance 15", TEXTS[9][1], &o, "th");
    text_case("cyrillic", "Radiance 15", TEXTS[2][1], &o, "ru");
    // the fonts on one text, no width
    for (size_t f = 0; f < sizeof FONTS / sizeof *FONTS; f++) text_case("latin", FONTS[f], T_LATIN, &PLAIN, NULL);
    // widths and wrap modes
    int widths[] = {60, 120, 200, 400};
    for (int w = 0; w < 4; w++)
        for (int wrap = PANGO_WRAP_WORD; wrap <= PANGO_WRAP_WORD_CHAR; wrap++) {
            o = PLAIN; o.width = widths[w]; o.wrap = wrap;
            text_case("para", "Radiance 13", T_PARA, &o, NULL);
        }
    o = PLAIN; o.width = 120; o.wrap = PANGO_WRAP_WORD_CHAR;
    text_case("longword", "Radiance 13", TEXTS[16][1], &o, NULL);
    // ellipsizing: one line, a line count, a height (the height is where Valve's line-height change acts), spacing
    int heights[] = {-1, -2, -3, 40, 60, 100};
    for (int e = PANGO_ELLIPSIZE_START; e <= PANGO_ELLIPSIZE_END; e++)
        for (int hgt = 0; hgt < 6; hgt++) {
            o = PLAIN; o.width = 160; o.ellipsize = e; o.height = heights[hgt];
            text_case("para", "Radiance 13", T_PARA, &o, NULL);
        }
    for (int sp = 0; sp <= 6; sp += 3)
        for (int hgt = 3; hgt < 6; hgt++) {
            o = PLAIN; o.width = 160; o.ellipsize = PANGO_ELLIPSIZE_END; o.height = heights[hgt]; o.spacing = sp;
            text_case("para-spaced", "Radiance 13", T_PARA, &o, NULL);
        }
    o = PLAIN; o.width = 200; o.spacing = 5;
    text_case("para-spaced", "Reaver 14", T_PARA, &o, NULL);
    o = PLAIN; o.width = 140; o.ellipsize = PANGO_ELLIPSIZE_MIDDLE;
    text_case("mixed-bidi", "Radiance 15", TEXTS[14][1], &o, NULL);
    // alignment, justification, indents, single paragraph, right-to-left base
    for (int al = PANGO_ALIGN_LEFT; al <= PANGO_ALIGN_RIGHT; al++) {
        o = PLAIN; o.width = 220; o.align = al;
        text_case("para", "Radiance 13", T_PARA, &o, NULL);
    }
    o = PLAIN; o.width = 220; o.justify = 1;
    text_case("para", "Radiance 13", T_PARA, &o, NULL);
    o = PLAIN; o.width = 220; o.indent = 24;
    text_case("para", "Radiance 13", T_PARA, &o, NULL);
    o = PLAIN; o.width = 220; o.indent = -24;
    text_case("para", "Radiance 13", T_PARA, &o, NULL);
    o = PLAIN; o.width = 220; o.single = 1;
    text_case("para", "Radiance 13", T_PARA, &o, NULL);
    o = PLAIN; o.width = 220; o.rtl = 1;
    text_case("mixed-bidi", "Radiance 15", TEXTS[14][1], &o, NULL);
    text_case("hebrew", "Radiance 15", TEXTS[8][1], &o, NULL);

    // markup
    for (size_t m = 0; m < sizeof MARKUP / sizeof *MARKUP; m++) {
        PangoLayout *l = layout("Radiance 15", &(Opts){320, -1, PANGO_WRAP_WORD, 0, 0, 0, 0, 0, 0, 0});
        P(pango_layout_set_markup)(l, MARKUP[m], -1);
        char *text = NULL;
        PangoAttrList *al = NULL;
        GError *err = NULL;
        P(pango_parse_markup)(MARKUP[m], -1, 0, &al, &text, NULL, &err);
        char name[32];
        snprintf(name, sizeof name, "markup%zu", m);
        dump(name, l, text ? text : "");
        P(g_free)(text);
        if (al) P(pango_attr_list_unref)(al);
        P(g_object_unref)(l);
    }
    {
        GError *err = NULL;
        char *text = NULL;
        gboolean ok = P(pango_parse_markup)("<b>unclosed <i>bad</b> &nope;", -1, 0, NULL, &text, NULL, &err);
        printf("markup-error ok %d domain-set %d code %d message %s\n", ok, err != NULL, err ? err->code : -1,
               err ? err->message : "-");
        if (err) P(g_error_free)(err);
        P(g_free)(text);
    }

    // an attribute list as Panorama builds one
    {
        const char *text = "Bold italic absolute spaced under strike Reaver condensed \xef\xbf\xbc shape end of the attribute text";
        PangoAttrList *al = P(pango_attr_list_new)();
        PangoAttribute *a;
#define SPAN(attr, s, e) a = (attr); a->start_index = (s); a->end_index = (e); P(pango_attr_list_insert)(al, a);
        SPAN(P(pango_attr_weight_new)(PANGO_WEIGHT_BOLD), 0, 4)
        SPAN(P(pango_attr_style_new)(PANGO_STYLE_ITALIC), 5, 11)
        SPAN(P(pango_attr_size_new_absolute)(20 * PANGO_SCALE), 12, 20)
        SPAN(P(pango_attr_letter_spacing_new)(2 * PANGO_SCALE), 21, 27)
        SPAN(P(pango_attr_underline_new)(PANGO_UNDERLINE_SINGLE), 28, 33)
        SPAN(P(pango_attr_strikethrough_new)(TRUE), 34, 40)
        SPAN(P(pango_attr_family_new)("Reaver"), 41, 47)
        SPAN(P(pango_attr_stretch_new)(PANGO_STRETCH_CONDENSED), 48, 57)
        PangoRectangle si = {0, -12 * PANGO_SCALE, 14 * PANGO_SCALE, 14 * PANGO_SCALE}, sl = {0, -14 * PANGO_SCALE, 16 * PANGO_SCALE, 18 * PANGO_SCALE};
        SPAN(P(pango_attr_shape_new)(&si, &sl), 58, 61)
        SPAN(P(pango_attr_size_new)(18 * PANGO_SCALE), 62, 67)
        a = P(pango_attr_weight_new)(PANGO_WEIGHT_LIGHT); a->start_index = 2; a->end_index = 8; P(pango_attr_list_change)(al, a);
        PangoLayout *l = layout("Radiance 14", &(Opts){300, -1, PANGO_WRAP_WORD, 0, 0, 0, 0, 0, 0, 0});
        P(pango_layout_set_text)(l, text, -1);
        P(pango_layout_set_attributes)(l, al);
        dump("attrs", l, text);
        PangoAttrIterator *ai = P(pango_attr_list_get_iterator)(al);
        printf("attr-ranges");
        do {
            int s = 0, e = 0;
            P(pango_attr_iterator_range)(ai, &s, &e);
            PangoFontDescription *fd = P(pango_font_description_from_string)("Radiance 14");
            PangoLanguage *lang = NULL;
            GSList *extra = NULL;
            P(pango_attr_iterator_get_font)(ai, fd, &lang, &extra);
            char *ds = P(pango_font_description_to_string)(fd);
            printf(" [%d-%d %s]", s, e < 1000 ? e : -1, ds);
            P(g_free)(ds);
            P(pango_font_description_free)(fd);
        } while (P(pango_attr_iterator_next)(ai));
        printf("\n");
        P(pango_attr_iterator_destroy)(ai);
        printf("attr-type %d\n", (int)P(pango_attr_type_register)("dota2launcher-test"));
        P(g_object_unref)(l);
        P(pango_attr_list_unref)(al);
    }

    // a rotated context (Pango's matrix path), then back
    {
        PangoMatrix m = {0.9659, -0.2588, 0.2588, 0.9659, 0, 0};
        P(pango_context_set_matrix)(ctx, &m);
        text_case("rotated", "Radiance 16", T_LATIN, &(Opts){260, -1, PANGO_WRAP_WORD, 0, 0, 0, 0, 0, 0, 0}, NULL);
        P(pango_context_set_matrix)(ctx, NULL);
    }
    // the same layout again: Pango's caches warm
    uint64_t w0 = mach_absolute_time();
    for (int rep = 0; rep < 20; rep++) {
        PangoLayout *l = layout("Radiance 13", &(Opts){200, -1, PANGO_WRAP_WORD, 0, 0, 0, 0, 0, 0, 0});
        P(pango_layout_set_text)(l, T_PARA, -1);
        PangoRectangle ink;
        P(pango_layout_get_extents)(l, &ink, NULL);
        P(g_object_unref)(l);
    }
    printf("cases %d\npango_hook_calls %d\n", ncases, hook_calls);
    printf("time first-extents-total %.3f ms warm-layout %.4f ms\n", cold_total, ms(w0, mach_absolute_time()) / 20);

    FILE *out = fopen(argv[2], "wb");
    if (!out) { perror(argv[2]); return 2; }
    int rows = ((ncases < MAXCASES ? ncases : MAXCASES) + 1) / 2 * CH;
    fprintf(out, "P5\n%d %d\n255\n", 2 * CW, rows);
    fwrite(page.buffer, 1, (size_t)2 * CW * rows, out);
    fclose(out);
    return 0;
}

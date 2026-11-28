# Patches for the experimental text libraries

Applied by `src/textlibs/build.sh` (`make textlibs`) to the releases Dota 2 for macOS ships: HarfBuzz 0.9.35,
Fontconfig 2.11.1, FreeType 2.5.3 with bohoomil's `infinality-2.5.3-2014.11.29.patch` (fontconfig-ultimate commit
`1186f7aef4fa37ff7947f809cf1242579bfc2671`) and Pango 1.36.8 (`libpango-1.0` and `libpangoft2-1.0`). The build fetches
all of them from upstream and checks their SHA-256.
Valve built its copies without optimisation; these patches make an `-O2` build behave as Valve's does (and one of ours,
`pango-0007`, fills Pango's font caches earlier without changing what Pango returns). Each change
that reproduces Valve's was written for this project from what the game's libraries do: their exported names,
strings, settings constants and behaviour. No code was copied from them. Each patch says what it does at its top
(comments marked `Dota 2 Launcher (textlibs)`; in Pango's files with the date of the change, as Pango's licence asks).
They are unified diffs applied with `patch -p1`, in name order per library. HarfBuzz is built unchanged.

| File | Library | Kind | What it does |
| --- | --- | --- | --- |
| `fontconfig-0001-configure-warnings.patch` | Fontconfig | build fix (ours) | Takes `-Wstrict-prototypes` and `-Wmissing-prototypes` out of `configure`'s warning flags. Current clang fails 2.11.1's `scandir` test with them (the test runs with `-Werror`), and the build then stops. Warnings only; no change to the code. |
| `fontconfig-0002-new-face-hook.patch` | Fontconfig | Valve's change | `fontconfig_ft2_new_face_substitute(fn)`: `FcFreeTypeQuery` opens fonts through a function pointer (default `FT_New_Face`) that the game replaces, so Panorama can open its encrypted `.uifont` files from memory. Valve's library exports this name. |
| `fontconfig-0003-fontpattern.patch` | Fontconfig | Valve's change | The `<fontpattern>` element of the game's `fonts.conf` (82 entries, font file names such as `Radiance`, `Reaver-Bold`, `dota.uifont`). Each one adds its text to a list in the config. While the list is not empty, `FcFileScanFontConfig` scans a font file only when one entry is part of its path, ignoring case, and refuses every other file. This applies to the application fonts the game adds and to the font folders in `fonts.conf` (`~/.fonts`, `/usr/local/share/fonts`, ...). Without it, Fontconfig warns about 81 unknown elements and takes every font file. An empty `<fontpattern/>` is warned about ("empty font pattern name ignored", the game's text) and still added, as in the game's library (checked 2026-12-01, build 6998, on a `fonts.conf` with only an empty one and with one next to a name: the same warning and the same files taken). The empty text matches no path, so alone it makes Fontconfig refuse every font file; the game's `fonts.conf` has none. |
| `freetype-0001-infinality-ftsynth.patch` | FreeType | Infinality fix (ours) | One hunk of the Infinality patch, in `FT_GlyphSlot_Embolden`, was written for an older text of `ftsynth.c` and does not apply to 2.5.3. This makes the same change by hand: with "various tweaks" on, the outline's vertical emboldening is rounded down to whole pixels. |
| `freetype-0002-valve-line-metrics.patch` | FreeType | Valve's change | Line metrics in `sfnt_load_face`, not from Infinality. With an OS/2 table and USE_TYPO_METRICS (fsSelection bit 7): the typo ascender and descender, and height = ascender - descender + usWinAscent + usWinDescent - unitsPerEm. With an OS/2 table without that bit: ascender = usWinAscent, descender = -usWinDescent, height = ascender - descender + the hhea line gap. Without OS/2: hhea, as upstream (upstream uses hhea throughout). |
| `freetype-0003-valve-settings-exports.patch` | FreeType | Valve's change | The three settings symbols Valve's library exports and nothing imports (`SETUP_INFINALITY_FT_Settings`, `INF_FT_Settings`, `s_pchFilterString`), filled with the same constants, so the rebuilt library exports the same 465 names. |
| `pango-0001-link-corefoundation.patch` | Pango | build fix (ours) | Links `libpango-1.0` against CoreFoundation. With CoreText in the SDK, `pango-language.c` takes the default languages from `CFLocaleCopyPreferredLanguages`, as Valve's library does, but upstream's makefile links CoreFoundation only into PangoCairo. Valve's library leaves those four names to be looked up at run time; this build links two-level throughout (`build.sh` also takes libtool's `-flat_namespace -undefined suppress` out). No change to the code. |
| `pango-0002-layout-line-height.patch` | Pango | Valve's change | Line spacing in layouts with a height (`pango-layout.c`): `add_line` also subtracts the layout's spacing from the remaining height (as upstream Pango does from 1.38), and its estimate of the next line's height is the height of an empty line in the layout's font (`pango_layout_get_empty_extents_at_index` at index 0) instead of the height of the line just added. `pango_layout_init` sets the spacing to 0. The estimate decides when an ellipsized layout with a height ends. Valve's file is 7 lines longer before the line numbers its messages print; the patch keeps them the same. |
| `pango-0003-ft2-new-face-hook.patch` | PangoFT2 | Valve's change | `pango_ft2_new_face_substitute(fn)`: PangoFT2 opens its fonts (the font's face and the fallback face) through a function pointer, default `FT_New_Face`, that the game replaces; a NULL pointer puts `FT_New_Face` back. Valve's library exports this name and `libpanorama_text_pango` imports it. Declared in `pangoft2.h`. Valve's `pangoft2.c` is 19 lines longer before `g_assert (ft2font->face)`, whose line number the library carries; the patch keeps it the same. |
| `pango-0004-ft2-size-request.patch` | PangoFT2 | Valve's change | `pango_ft2_font_get_face` sizes the face with `FT_Request_Size` (nominal size, 72 dpi) at the font's size in 26.6 minus 64, one pixel smaller than upstream's `FT_Set_Char_Size`, and without its floor of one pixel. The warning keeps upstream's text, as Valve's does. |
| `pango-0005-ft2-unknown-glyphs.patch` | PangoFT2 | Valve's change | A glyph the font does not have (`PANGO_GLYPH_UNKNOWN_FLAG`) has empty ink and logical extents, and `pango_ft2_font_render_glyph` returns nothing for it, so nothing is drawn (upstream: a box the size of the font's character width and height). |
| `pango-0006-fc-logical-height.patch` | PangoFT2 | Valve's change | `pango_fc_font_get_raw_extents`: a glyph's logical height is the font's line height (`size->metrics.height` when hinted, else `face->height` scaled), not ascender minus descender. Together with Valve's FreeType line metrics (`freetype-0002`) this is the line height the game's text gets. |
| `pango-0007-font-prewarm.patch` | PangoFT2 | ours (not a Valve change), 2026-12-01 | The font pre-warm, a new file `pango/pangofc-prewarm.c` included at the end of `pangofc-fontmap.c`, with one-line hooks appended to existing lines there (no line of Pango's code moves: `g_assert` messages carry line numbers), in `pangofc-font.c` (metrics), `pangoft2-render.c` (rendered glyphs), `modules/basic/basic-fc.c` (shaped characters) and at the end of `pangoft2.c`. While the game runs it learns what the font map was asked for: each fontset Pango created (description, language, the context's language and matrix, resolution, how many of its fonts were loaded) and, per font of a fontset, the characters shaped with it, the glyphs rendered with it and the languages of its metrics. A writer thread saves that a few seconds after a change and at exit, atomically (through `fonts-seen.txt.tmp`, one name for every write; a stale one is removed at the load), to `~/Library/Application Support/Dota2Launcher/textlibs/fonts-seen.txt` (home folder from the user database; only in the process `.../dota2.app/Contents/MacOS/dota2`; never under Steam's folders or a game install; bounded: 512 fontsets (when full, a new fontset takes the place of the least recently used entry not used in this session), 64 fonts each, 512 characters and 1,024 glyphs per font, 1 MB, entries unused for 30 sessions dropped; a missing, foreign or damaged file is ignored). At the next start, at the first fontset request once Fontconfig has as many application fonts as when the file was learned and the `FT_New_Face` hook is set as then, it repeats Pango's first-use work on the calling thread (the font map's): loads each fontset and its fonts to the same index with their coverage, the metrics, shapes the recorded characters (and the digits the font has) with the font that shaped them, renders the recorded glyphs into PangoFT2's glyph cache; at most 400 ms, most recently used first; the fontsets stay referenced until the font map is cleared. One font map, one thread: the feature binds itself once (`pthread_once`) to the first font map that asks for a fontset and to that thread, and switches itself off for good (nothing more recorded, written or pre-warmed; the file stays as last written) when any of its hooks runs for another font map or on another thread; when the bound map is shut down on its own thread, recording stops and what was learned is still saved. Only that thread changes the table (under the lock the writer reads it with). The game's use of one map on one thread is assumed, not measured: with a second one the pre-warm is simply off. No environment variable; a test program gives it another file as object data on the font map (`g_object_set_data (map, "dota2launcher-textlibs-fonts-seen", path)`, `""` off), which Valve's library ignores. Derived entries (2026-12-01): an entry followed by a line `d` was added by the app's Prepare fonts from the game's style files (`src/launcher/FontsDerive.swift`); it is pre-warmed after the learned ones (so the time limit skips it first), with the metrics asked for as the game's text layer asks (`pango_context_get_metrics` for the description) on top of the recorded ones, a full table evicts it before a learned one, and once the game itself asks for its fontset it is learned (the `d` goes; the others keep theirs when the game writes the file). No exported name changes (the new functions are `_pango_*`, not exported). Output is unchanged; the gate runs the 16 pairs and the 117 cases cold and pre-warmed, the 117 cases once more pre-warmed from derived entries, and checks these rules with `experiments/textlibs/prewarmguard`. |
| `freetype-valve-inf-settings.h` | FreeType | Valve's change | Force-included (`-include`) into every FreeType file. The Infinality patch reads about 25 `INFINALITY_FT_*` environment variables; Valve's library has fixed values instead. The header answers the patch's `getenv` calls with those constants. In `ftsmooth.c`: KNOWN_SETTINGS_ON_SELECTED_FONTS 1, VARIOUS_TWEAKS 1, AUTOHINT_MINIMUM_STEM_WIDTH 0, STEM_SNAPPING_SLIDING_SCALE 30, STEM_ALIGNMENT 0, STEM_FITTING 0, CHROMEOS_SHARPENING 0, BRIGHTNESS 0, CONTRAST 20, WINDOWS_SHARPENING 100, GAMMA_CORRECTION "1000 160", FRINGE_FILTER 100, GRAYSCALE_FILTER 0, AUTOHINT_HORIZONTAL_STEM_DARKEN 10, AUTOHINT_VERTICAL_STEM_DARKEN 25. In `ftlcdfil.c`: FILTER_PARAMS "20 25 38 25 05". Everywhere: VARIOUS_TWEAKS 1. In `aflatin.c`: AUTOHINT_SNAP_STEM_HEIGHT 100. Like Valve's library, it still reads the four EMBOLDEN values and AUTOHINT_INCREASE_GLYPH_HEIGHTS from the environment; the game sets none of them. Every other variable is unset. It also renames the patch's `infinality_cur_width` to `g_nCUR_WIDTH`, the name Valve's library exports. |

Two of the Infinality patch's hunks do not apply to 2.5.3. `build.sh` stops if any other hunk fails.

- The hunk in `ftsynth.c`: `freetype-0001` makes that change.
- The hunk in `aflatin.c`, in `af_latin_hints_apply`: it only declares locals and reads the environment into them,
  and nothing in that function reads them. It is left out.

Other files belong to the build, not to any library: `src/textlibs/glibconfig.h` and the stubs
`src/textlibs/lib{glib,gobject,gmodule,gthread}-2.0.tbd`. HarfBuzz and Pango are compiled against GLib 2.42.0's
headers, the GLib the game ships. The `glibconfig.h` is written for this project from GLib's template, because GLib's
configure is not run. The `.tbd` files are text stubs with the names of the GLib functions HarfBuzz and Pango call
(GThread's: the two names it exports; Pango links it and calls neither), under the install names Valve's libraries
record. At run time they use the game's own GLib libraries.

## How they were checked

- **Against Valve's libraries in the game**: `src/textlibs/verify.sh` runs in `make textlibs`, on build 6998, on
  2026-12-01. All checks passed.
  - Exported names: the same as Valve's (HarfBuzz 251, Fontconfig 372, FreeType 465, Pango 405, PangoFT2 85). Every
    name they import from GLib (144), GObject (38) and GModule (4) is exported by the game's library.
  - `experiments/textlibs/textbench`: Pango on the game's Fontconfig rules and its 34 UI fonts.
    - 16 (family, size) pairs: ink and logical extents and rendered bitmaps identical with Valve's libraries and with
      these five loaded first through `DYLD_LIBRARY_PATH`. The whole page is identical too.
    - The same 34 calls of the `FT_New_Face` hook.
    - The same 2 of 7 `core/tools/fonts` files taken and 5 refused by `<fontpattern>`.
    - The same Fontconfig messages.
  - `experiments/textlibs/pangocases`: Pango more widely, 117 layouts: Latin, Cyrillic, Greek, Vietnamese,
    Polish/Turkish/Czech text and combining marks; Arabic, Hebrew, Thai, Japanese, Korean, Chinese, Devanagari and
    symbols, which the game's fonts on disk do not cover (31 layouts with missing glyphs); mixed directions, tabs,
    empty lines, line and paragraph separators; widths of 60-400 px and none, the three wrap modes, the three ellipsize
    modes with one line, 2 or 3 lines and heights of 40-100 px, line spacing, alignment, justification, indents,
    single-paragraph mode, a right-to-left base, a rotated context; Pango markup and a markup error; an attribute list
    as Panorama builds one, with an attribute iterator. Every layout's extents, lines, runs, chosen fonts, glyphs, log
    attributes, cursor positions, visual cursor moves, hit tests and rendered bitmaps (`pango_ft2_render_layout`, and
    `pango_ft2_render_transformed` per run as Panorama draws) identical, and the page; the font map's 11 families,
    the metrics of 15 fonts and the 40 calls of PangoFT2's `FT_New_Face` hook too.
  - Derived entries (`pango-0007`, changed 2026-12-01, build 6998): `pangocases` pre-warmed from its learned file with
    every entry marked derived plus one derived entry no case asks for: the 117 cases, the page and the messages
    identical with Valve's libraries (PangoFT2's hook 42 calls against 40: the extra entry's fonts are opened); the
    entries the cases asked for again learned afterwards, the extra one still derived.
  - The font pre-warm (`pango-0007`, 2026-12-01, build 6998): `textbench` and `pangocases` with the rebuilt libraries
    run twice, cold (they learn into a fonts-seen file of their own: 24 and 77 fontsets) and pre-warmed from that file
    (all 24 and 77 loaded before the first layout, 8.8 and 41 ms); both runs identical with Valve's libraries in every
    compared line, page and message, the 40 calls of PangoFT2's hook included. Exported names unchanged; the other four
    libraries are byte for byte the same as without the patch.
    `experiments/textlibs/prewarmguard` (layouts identical with Valve's libraries in every run): one font map and thread
    learn, save after the map is released and pre-warm from the file; a second font map or a second thread switches it
    off (no file written, cold; a learned file unchanged after a pre-warm); a stale `.tmp` file is removed at the load;
    a full table of 512 old entries takes each new fontset in place of the least recently used one.
  - `experiments/textlibs/ftglyphs`: FreeType alone, all 41 `.otf`/`.ttf` files of the install, at 7 sizes in 4 load
    modes. All 1,148 glyph sets (bitmaps, advances, metrics) are identical, and so are the face and size metrics.
- **Each check catches its own change**:
  - A plain FreeType 2.5.3 changes all 16 pairs.
  - Fontconfig without `0003` takes 5 more `core/tools/fonts` files and prints 81 more warnings.
  - The research builds failed the glyph check without the settings header's constants in the autohinter (560 of
    1,148 sets differed). They also failed it with bohoomil's upstream backport patches (891 and 994 sets).
  - Pango, each Valve change left out in turn (an `-O2` build with the other patches): without `pango-0002` 18 of the
    117 layouts differ (the ones with a height), the 16 pairs not; without `0003` `pangocases` cannot start (no
    `pango_ft2_new_face_substitute`); without `0004` all 117 layouts and all 16 pairs differ; without `0005` 31
    layouts (the ones with missing glyphs); without `0006` 112 layouts and all 16 pairs. Upstream Pango with only the
    hook: all 117 and all 16.
- **Against the source, at the level of each function**: the libraries were also built at `-O0`, as Valve's are.
  For every function, the set of functions it calls was compared with Valve's x86_64 code. Outside the changes
  above, the only differences come from the compiler and SDK: inlined `abs`, the C++ library's `strchr`/`strstr`
  overloads, `mkostemp` in place of `mkstemp` + `fcntl`, `fstat$INODE64`, and symbol labels at shared addresses.
  `<fontpattern>` was found this way. The research builds of 2026-12-01 did not have it, and their identity checks
  added no font folders, so they did not catch it either. For Pango and PangoFT2 (all 759 and 276 functions) the
  comparison also took the strings each function uses, the structure offsets it reads and writes and its constants,
  in order; outside the five changes the differences are the compiler's (`floor`/`ceil`/`abs` inlined, `memcpy` and
  `memset` for structure copies, switch tables laid out differently, the order in which operands are loaded) and the
  build folder in two strings (`pango_get_lib_subdirectory`, `pango_get_sysconf_subdirectory`: Valve's names its
  build machine, these `/nonexistent/textlibs`; neither folder exists, so nothing is read from them). The
  line numbers in Valve's messages (`pango-layout.c`, `pangoft2.c`) match.
- **Not checked**: LCD (subpixel) rendering, which the game does not use (Pango renders grayscale); synthetic
  emboldening, since the game's fonts have real bold faces; the i386 half of Valve's universal binaries (the game is
  x86_64).

To change a patch: edit it (or regenerate it with `diff -u` against the tree `build.sh` leaves in
`vendor/textlibs/src/`), run `make textlibs`, and record in `docs/FINDINGS.md` what the gate said.

/* Dota 2 Launcher (textlibs): Valve's fixed Infinality settings for FreeType 2.5.3 + infinality-2.5.3-2014.11.29.patch,
   written for this project (patches/textlibs/README.md). src/textlibs/build.sh force-includes it into every FreeType
   source file (-include), so the patch's getenv("INFINALITY_FT_...") calls get the constants the game's
   libfreetype.dylib uses in place of the environment:
   - in ftsmooth.c, the 15 settings the game's library reads from its settings struct;
   - in ftlcdfil.c, the LCD filter string;
   - INFINALITY_FT_USE_VARIOUS_TWEAKS 1 everywhere, and INFINALITY_FT_AUTOHINT_SNAP_STEM_HEIGHT 100 in aflatin.c
     (the game's library has these two as constants in the code);
   - the four EMBOLDEN values and INFINALITY_FT_AUTOHINT_INCREASE_GLYPH_HEIGHTS still come from the environment, as
     in the game's library (the game sets none of them);
   - every other INFINALITY_FT_ name is unset.
   It also renames the patch's exported infinality_cur_width to g_nCUR_WIDTH, the name the game's library exports.
   Variables outside INFINALITY_FT_ go to the real getenv. */
#ifndef VALVE_INF_SETTINGS_H
#define VALVE_INF_SETTINGS_H
#include <stdlib.h>
#include <string.h>
static inline char *valve_inf_getenv( const char *name, const char *file )
{
  static const char *const smooth[][2] = {
    { "INFINALITY_FT_USE_KNOWN_SETTINGS_ON_SELECTED_FONTS", "1" },
    { "INFINALITY_FT_USE_VARIOUS_TWEAKS", "1" },
    { "INFINALITY_FT_AUTOHINT_MINIMUM_STEM_WIDTH", "0" },
    { "INFINALITY_FT_STEM_SNAPPING_SLIDING_SCALE", "30" },
    { "INFINALITY_FT_STEM_ALIGNMENT_STRENGTH", "0" },
    { "INFINALITY_FT_STEM_FITTING_STRENGTH", "0" },
    { "INFINALITY_FT_CHROMEOS_STYLE_SHARPENING_STRENGTH", "0" },
    { "INFINALITY_FT_BRIGHTNESS", "0" },
    { "INFINALITY_FT_CONTRAST", "20" },
    { "INFINALITY_FT_WINDOWS_STYLE_SHARPENING_STRENGTH", "100" },
    { "INFINALITY_FT_GAMMA_CORRECTION", "1000 160" },
    { "INFINALITY_FT_FRINGE_FILTER_STRENGTH", "100" },
    { "INFINALITY_FT_GRAYSCALE_FILTER_STRENGTH", "0" },
    { "INFINALITY_FT_AUTOHINT_HORIZONTAL_STEM_DARKEN_STRENGTH", "10" },
    { "INFINALITY_FT_AUTOHINT_VERTICAL_STEM_DARKEN_STRENGTH", "25" } };
  size_t i;
  if ( strncmp( name, "INFINALITY_FT_", 14 ) != 0 )
    return getenv( name );
  if ( strstr( file, "ftsmooth" ) )
    for ( i = 0; i < sizeof smooth / sizeof smooth[0]; i++ )
      if ( strcmp( name, smooth[i][0] ) == 0 )
        return (char *)smooth[i][1];
  if ( strstr( file, "ftlcdfil" ) && strcmp( name, "INFINALITY_FT_FILTER_PARAMS" ) == 0 )
    return (char *)"20 25 38 25 05";
  if ( strcmp( name, "INFINALITY_FT_USE_VARIOUS_TWEAKS" ) == 0 )
    return (char *)"1";
  if ( strstr( file, "aflatin" ) && strcmp( name, "INFINALITY_FT_AUTOHINT_SNAP_STEM_HEIGHT" ) == 0 )
    return (char *)"100";
  if ( strstr( name, "EMBOLDEN" ) || strcmp( name, "INFINALITY_FT_AUTOHINT_INCREASE_GLYPH_HEIGHTS" ) == 0 )
    return getenv( name );
  return NULL;
}
#define getenv( n ) valve_inf_getenv( (n), __FILE__ )
#define infinality_cur_width g_nCUR_WIDTH
#endif

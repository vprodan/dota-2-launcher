# Patches to Mesa for the experimental KosmicKrisp option

Applied in name order to Mesa commit `674c54fd70e3c9b969075da767601254f826a447` by `src/kosmickrisp/build-driver.sh`
(`make kosmickrisp`; docs/MAINTAINING.md, "KosmicKrisp (experimental)").

- `0001`-`0017`: ported from steamac's KosmicKrisp series (FX Steam Launcher, https://github.com/fxgl/steamac,
  `host/kosmickrisp/patches/`, written for Mesa `ce576c29`) to `674c54fd`. Each keeps its original author, date and
  message, with `Port note:` lines (what had to change) and a `Ported-from:` trailer naming the original file.
  Copyright 2026 FX GAMES FZ LLC and the patch authors; under steamac's NOTICE, its own changes in a patch are licensed
  under the licence of the project the patch applies to: Mesa's MIT for these files. They cover query pools past
  Metal's limits, a shader cache that keeps translated shaders on disk across processes, compile threads, and a fix to
  NIR serialization.
- `0018-normalize-blend-key.patch`, `0019-metal-wsi-present.patch`, `0020-msl-text-once.patch`,
  `0021-swizzle-out-of-range-identity.patch`: this project's own (MIT, as the Mesa files they change); each says what
  it does at its top. `0019` presents straight from the drawable through a Metal 3 command buffer committed once the
  frame is done (Steam's overlay and Apple's Metal HUD both draw; FINDINGS 2026-11-30 and 2026-12-02). `0020` stores
  each shader text of the disk cache once, under its digest (the cache about 290 MB instead of 6.7 GB; FINDINGS
  2026-11-30); a text the disk cache lost is a miss and is written again. `0021` reads an out-of-range component
  swizzle as identity (the game's BC1 views; FINDINGS 2026-12-02).

Exported with `git format-patch 674c54fd..<branch>` (0001-0017) and `git diff` (0018-0021; each against the tree with
the patches before it applied). To refresh them, see
MAINTAINING.

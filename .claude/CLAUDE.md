# Dota 2 Launcher

> For readers on GitHub: this file is the working brief for the AI coding assistant (Claude Code) used on this
> project. It is dense on purpose and records the maintainer's decisions and measured results. Start with the
> [README](../README.md) and [`docs/`](../docs/README.md) instead.

Goal: smooth Dota 2 on an Apple Silicon Mac (M4 Pro). "Smooth" means stable frame
pacing first (1% / 0.1% lows, no hitches in fights), average FPS second.

## Hard rule: offline-only testing

Every test, benchmark and experiment runs with Steam in Offline Mode. No exceptions.
Full rule and checklist: `docs/offline-testing.md`. Read it before running
or proposing anything that launches the game.

## How we work

- Measure, don't guess. No change is "an optimization" until it has before/after
  numbers from the same benchmark scenario (see `experiments/README.md` and `docs/MAINTAINING.md` >
  "Running experiments").
- One variable per experiment. Minimum 3 runs per variant; report cold-cache and
  warm-cache runs separately.
- Every experiment gets an entry in `docs/FINDINGS.md`, including negative results.
  Never retest something listed there without a new hypothesis.
- Every change must be reversible. Record how to revert next to how to apply.
  Never modify files inside the Dota 2 install without backing up the original.
- Prefer env vars and launch options over replacing binaries/dylibs.
- Community "FPS boost" launch options and cvars are hypotheses, not facts.

## Known results (details in docs/FINDINGS.md)

- Shader warmup helps (proven in an earlier project). Keep it; build on it.
- Why it helps (measured 2026-11-20): the stock game never saves the shaders its compile
  threads convert (SPIR-V to MSL), so every new process converts them again and hitches.
  A cache-merge training hook (Alchemist; retired, kept in the git-ignored `.local/retired/`) made the game save them. In the
  timedemo fight window: 1% low about 21 -> 45 FPS, worst frame about 120 -> 28 ms.
  Retrain after every Dota or macOS update.
- The caches can also be built with Dota closed from a one-time pipeline capture
  (Rubick, the app's rebuild until 2026-11-25); the stock game accepts them. Apple's own Metal cache is the larger
  cold-start cost and is per app (folder by bundle identifier; library entries keyed by the lengths of the
  executable's path and file name, so an outside tool with both as long as the game's reads the game's entries,
  FINDINGS 2026-11-24; confirmed in game: first start 16 s instead of ~470 s). The app's replay
  runs from such a copy (`gameLengthExecutable` in `Core.swift`), then `cachetool prime` checks.
- The game has a built-in Fossilize pre-warm (Tinker) that works on macOS with one line in
  `game/dota/gameinfo.gi` plus two environment variables (script retired to `.local/retired/`); it covers both
  cache layers and needs no hook after the capture.
- Invoker (v4c since 2026-11-25) is the app's rebuild (FINDINGS 2026-11-25): v4c removed `fresh`'s 90-144 ms
  first-sight frame (ice_surface_dota; now 45 ms, a frame second runs show too).
  v4b alone was measured as the default first: no capture, engine facts from the built-in table
  `src/invoker-engine.txt` (learned once with `fozsynth learn` from our answer keys; refresh after a Dota update that
  changes how the engine draws). In the game equal to the union (Rubick's replay + Invoker) at first sight in five windows, 3
  interleaved cycles; one rebuild 43 min (199 spread passes since 2026-11-25; the in-game series used 278), resumable. The app has no other way since 2026-11-25 (Rubick removed;
  docs only); it reads the game files with the ValveResourceFormat CLI, bundled into the app since 2026-11-25
  (`make vrf`: release zip checked by SHA-256, `Contents/Helpers/vrf/`).
- Shader quality (FINDINGS 2026-11-25, three entries): shadows, SSAO, deferred lights / specular or high-quality water
  make the game store `shaderquality 1` in `video.txt` (at exit; passing them as console variables keeps 0). The app
  builds one set per level: level 0 unchanged pipeline for pipeline (1.74 M), level 1 7.22 M pipelines / 23,880 modules
  (export at the level, `VCS_QUALITY`; `src/invoker-rules.h`; 73 `q1:` table rows), 96.9-99.7% of 25 high-settings keys
  offline. The stamp's table digest and rules version are per level (level 0 stays at invoker 5); the other level's
  caches are kept in `caches/quality<n>/` and put back in seconds. Measured 2026-11-26: a level-1 build with `--tier-run` is
  28.8 min (tier) + 105 min = 2 h 14 min, 997 MB, 164,414 Metal entries, 0 failed libraries; in the game with every
  setting on (cold, 3 cycles, 4 windows by the method, a fifth forced) first-sight 1% low 19-47 FPS against 3-11 with the
  level-0 caches (worst frame about 330-840 ms -> 46-105, one run 187). The app's own rebuild at level 1 end to end (FINDINGS 2026-11-26): 2 h 17 min, first tier installed after 32 min, 0 failed libraries, `installed-set.txt` 131 MB, start to window 11.2-12.2 s with the 997 MB file; flips between the levels 11-17 s since the prune fix (263629b; before it every install removed the kept level). A level-1 build drops 10,980 of 69,851 level-0 function entries from Apple's cache (its cap: at most 1 GiB of stored function entries, least recently used removed first, cannot be raised; FINDINGS 2026-11-27); after a flip back 1% low 13-22 against 44-54 FPS (1 run per window); since 2026-11-26 Apple's cache folder is kept with each kept level and swapped in at put-back (checked in the app: 0 entries missing, 21 s / 8 s), and the first tier is the whole default rebuild (12.3 min at level 0; the full set with the "Build the full set" row). Learn level-1 rows only from keys with the settings stored in `video.txt`.
- First tier (FINDINGS 2026-11-26, "The first tier in the app"): the rebuild installs the pipelines the tier table
  (`src/invoker-tier.txt`, learned from Steam's Linux pipeline list; user decision "ship the tables") selects first,
  then the rest. Level 0: 349,570 pipelines (20.1%), 9.2 min of replay and passes, the rest 36 min more (both steps
  45.1 against 39.8 min), every Metal entry of the one-step rebuild present (+103); offline the tier hits what the full
  set hits on all 32 keys (one row from our own keys: ssao ps `S_MOLTEN_VK`). Measured 2026-11-26: the app's own
  `--rebuild` installs the tier 12.1 min after a cold start, the rest 37.5 min later (82,244 entries, 0 failed); in the
  game the tier alone shows no measurable difference to the full set at level 0 and is no worse at level 1 (all-on
  `timid2` runs hang at exit, frames complete). The game-identity helper and the test helper key library entries
  differently: build snapshots for the game only with the former. The table is not in the stamp; relearn per MAINTAINING.
  Since 2026-11-26 (user decision) the first tier is the default build: the rebuild stops after it (about 12 min at
  level 0, about half an hour at level 1) and removes `caches/resume`; the rest only through the
  window's "Build the full set" (`FullSet.swift`, `rest=wanted` in `tier-state.txt`; taken back when the rest fails on
  shader libraries, so the tier is a finished install again). A tier-only level is kept on a
  flip with its tier state; the update check over a tier compares with the new tier. Checked in the app (FINDINGS 2026-11-26, "The first tier as
  the default build..."): the rebuild ends after the tier (12.3 min with one interruption), a tier-only level 0 is put
  back in 8 s; not run: "Build the full set" to its end, level 2 over a first tier.
- Second real Dota update (6997 -> 6998, FINDINGS 2026-11-30): stamp only, 1.6 s. The KosmicKrisp cache's key has no
  game build since then (driver, macOS build, installed list); after a Dota update the game starts on MoltenVK until the
  app's update check has run.
- First real Dota update (6988 -> 6997, FINDINGS 2026-11-27): 49 models (trees, plants) changed, 3 particles gone, no shader or pipeline; the app's
  check ran level 2 by itself after the game quit (list unchanged, 28 s); no table due. Level 3 (test V5) still unrun.
- The tier's spread passes (FINDINGS 2026-11-27): 169 of 189 file no Metal entry; stopping the v series after 8 empty
  passes gave the same 17,851 entries in 168 s instead of 434 s (offline, twice). In the code since 2026-11-27 for the
  first tier only (`SpreadCutoff`, `earlyStop` in `tierBuild`; the app's `--tier-run`: same function entries, passes
  183 s); the rest, full set and delta run every pass (unchecked with it).
- Worst frames left (FINDINGS 2026-11-27, "The hitch series", 16 runs offline): none of 20 ms or more in `fresh` or
  `blast` is shader work, so the caches have no gap there. `fresh` 68094 (~42 ms warm at 2560x1440, every run) is
  main-thread work with a burst of 133 new images, mostly render targets; `fresh`'s random 30-42 ms frames are
  stalls (see the profiler below); `blast`'s random ones did not appear and stay unexplained.
  The UI's render-target cache on (`+panorama_disable_render_target_cache 0`, off in the stock game) made 87% fewer
  new render targets, 68094 ~1 ms lower, the 1% low unchanged (`fresh` warm, 3 runs each; REJECTED, FINDINGS 2026-11-27); Steam's
  `+@panorama_min_comp_layer_dimension 0` names no variable in this build. Time Profiler on the game (offline, owner's
  yes): 68094 = the UI's style/layout pass plus the scoreboard's update, 61934 = a label's text layout (pango);
  random frames = the whole game off the CPU for 11-21 ms (3 frames, one run), cause open. System Trace filled the
  disk (38 GB in 60 s).
- The stalls traced (FINDINGS 2026-12-01, System Trace attached 21 s after launch and ended by the game's exit, 1.9 GB
  per run): the game spin-waits with `sched_yield` (6.5 million calls per 20 s); one on the main thread takes a full
  10.00 ms slice while every other game thread is blocked and cores are idle (the same place in 3 of 6 traces). No
  random stall caught. The yield is the C++ library's `atomic::wait` back-off compiled into `libtier0.dylib` (yield
  from 4 to 64 µs of waiting, no setting; 83% from the pool workers); replaced by a spin with a test-only hook: no
  difference in 4 pairs (80.3 against 80.4 FPS, same lows). An iPad display session (Sidecar) and Steam spinning at 95% of a core
  may disturb runs (seen next to odd runs, never measured in a controlled way): check both before a series.
- Stock knobs measured 2026-11-30 (FINDINGS): `-threads 8` against the stock 11 pool threads: average about 1%,
  1% low about 1.5 FPS higher, worst frames the same (not an app setting; the second series of 2026-12-01 confirmed
  the average at +1.5% and did not resolve the 1% low); `+v8_jitless 0` no difference (stock is
  interpreter-only); Adaptive Sync costs no FPS, and in exclusive fullscreen the game sets the display mode itself.
- Closed by reading (FINDINGS 2026-12-01): Rosetta has no tuning switch besides `ROSETTA_ADVERTISE_AVX`; none of
  steamac's 81 unported patches touches the present path or the main thread; Dota's shaders write no motion vectors
  (no frame interpolation or temporal upscaler from a driver); MetalFX spatial would be image quality only.
- The UI measured (FINDINGS 2026-12-01, two entries): Panorama is 1.2 ms of a frame in `fresh` and 1.7-1.95 ms in `blast` (11-16%; the engine's own
  `timedemo_profile.csv`, written by every timedemo); 68094 is the whole scoreboard styled and laid out in one frame;
  three layout variables (second pass off, transitions off, label wrap-before-shrink off) change nothing. Valve ships
  Pango, HarfBuzz, FreeType, Fontconfig and GLib (2014 versions) unoptimised; together under 1% of a frame, but most of
  the text hitch 61934 (a font's first use). HarfBuzz and Fontconfig rebuilt at `-O2` in the clone: 61934 28.3 -> 21.4
  ms, 68094 42.4 -> 38.0, average the same, text identical (3 pairs; the 1% low gain of that series was not confirmed).
  With FreeType 2.5.3 too (Infinality 2014-11-29 plus Valve's constants and line metrics reproduced; 1,148 of 1,148
  glyph sets byte-identical): 61934 17.6 ms, `blast` 1% low 42.2 -> 45.3 FPS (3 of 3 pairs, no overlap), 97917 26.5 ->
  18.2 ms. Owner's decision 2026-12-01: shipped as the opt-in row "Text libraries (experimental)" (`make textlibs`). Through the
  app's start path on the real install: 1% low 42.1 -> 44.9 FPS (3 of 3 pairs), 97917 27.4 -> 18.0 ms; a fourth Valve
  change found on the way (Fontconfig's `<fontpattern>`: only listed font files are scanned). Unverified online.
  Pango and PangoFT2 1.36.8 added the same day (five Valve changes reproduced, 117 layouts identical): under 1 ms on two
  text frames, the lows the same (SMALL); GLib's family STOPPED (Valve's build cannot be matched). All 61 game
  libraries surveyed: only this text stack is unoptimised. A release with the libraries must offer Pango's source (LGPL).
  Font pre-warm (our patch `pango-0007`, same day): the rebuilt Pango learns the fontsets the game uses
  (`textlibs/fonts-seen.txt` in the data folder; since the same day also filled from the game's style files with Dota
  closed: the row's "Prepare fonts" and `--textlibs prepare`, `FontsDerive.swift`; 82.7% / 97.8% of two answer keys in
  512 entries; a first run's text frames 18.3 -> 14.3 and 17.7 -> 12.8 ms; a 512-entry pre-warm is about 360 ms) and does
  their first-use work at the next start (67-82 ms during
  loading): 97917 26.8 -> 13.0 ms and 61934 28.8 -> 11.3 ms against stock, ordinary frames; lows and average within noise. Data: `.local/research/panorama-re.md`, `.local/research/ui-libs.md`.
- The fight frame by the engine's budget groups (FINDINGS 2026-12-01; `bench.sh` keeps `timedemo_profile.csv` for every
  run since then, `experiments/profile-summary.py` tabulates and diffs it; the profile is the whole playback, not the
  fight window): 11.58 ms = Client Rendering 6.11 (Frame Boundary 2.82, PanoramaUI 1.74, HUD 0.68) + Client Simulation
  3.63 + networking 1.07. A sweep of stock settings found NO NEW LEVER (FXAA, depth of field, mip bias, normal maps,
  parallax, bloom, cull threshold: nothing, most of them screened with one run; portrait animation off mixed); `-threads 8` or 9 confirmed at +1.5% average.
- Frame Boundary (FINDINGS 2026-12-01): 85-87% of it is `WaitForRenderingToComplete`, the main thread off the CPU about
  2.7 ms per fight frame waiting for the render thread and its pool jobs: the render side is the critical path there. No
  stock lever (four `r_*` variables screened). The Vulkan renderer's sampler cache contends on a `std::shared_mutex`
  (0.58 of a core); a test-only hook replacing that lock: 79.5 -> 81.2 FPS (+2.2%), lows unchanged, clone only, 4 pairs;
  not in the app. The engine's full VProf reads 0.4167 of real time under Rosetta; the lite profile is right.
- A/B series in the game must interleave the variants run by run: part of one series ran ~20% faster for both
  variants (just after the user unlocked the Mac), unexplained.
- Spread passes are needed (union without them: wallachia clearly worse) and cannot run in parallel (processes of
  one app contend for Apple's cache). Stock pacing knobs: `fps_max` 144/120 never bind in fights, 72 is not steadier,
  `ROSETTA_ADVERTISE_AVX` and `r_low_latency` no measurable difference; `+fps_max` on the command line persists into the user's `machine_convars.vcfg`.
- The fight windows are CPU-bound (FINDINGS 2026-11-25: render scale 0.5 / 0.8 / 1.0 changes nothing), so GPU-side
  levers cannot help. MoltenVK env knobs are exhausted (2026-11-25): command pooling off is worse; 16/256 command
  buffers and MTLEvent semaphores no difference; argument buffers much worse (1% low ~47 -> ~15, and the rebuild
  leaves 4 shader libraries failed). Exclusive fullscreen (Game Mode On, direct presentation per the Metal HUD)
  stays; a borderless window is no steadier. Game Mode has no public switch apart from the menu bar. A ~38 min
  session shows no drift, swap or thermal change (2026-11-25): late-session heat is not the problem here.
- `MVK_CONFIG_PREFILL_METAL_COMMAND_BUFFERS=1` is REJECTED: black screen (the FPS gain was
  measured with nothing drawn). Check screenshots before trusting numbers from any setting
  that changes rendering.
- Everyday setup: open "Dota 2 Launcher.app" instead of pressing Play in Steam; it finds
  the install itself and asks Steam to start the game (`steam://rungameid/570`). The Steam
  launch-option form still works but is optional (README, "Install").
- Benchmarks run the game directly with Steam in Offline Mode (`experiments/bench.sh`); without
  Steam the game ignores the user's video settings. The timedemo is capped by the user's `fps_max` (240 since 2026-11-21).
- User's video settings since 2026-11-24: 1920x1080 fullscreen 144 Hz, FSR on, render scale ~80%,
  parallax on; earlier runs used 1512x982 (fullscreen on build 6986, borderless from about 2026-11-23), FSR and parallax off. Don't compare across.
  By the 2026-11-27 evening runs `video.txt` said 2560x1440 and `r_low_latency` 1 (render scale 0.799; FSR, fullscreen, shader quality the same; FINDINGS 2026-11-27, "The hitch series").
- Replacing libVulkan/MoltenVK with another build did not help and seemed slower.
  Do not suggest it again unless there is a specific, new reason.
- KosmicKrisp (Mesa, Vulkan on Metal 4) in place of MoltenVK (FINDINGS 2026-11-28, experiment only): upstream builds
  for x86_64 unpatched and runs the game under Rosetta through a small forwarding shim named `libMoltenVK.dylib`
  (the renderer `dlsym`s only `vkGetInstanceProcAddr`); the shim also has to cap the game's occlusion query pools
  (upstream: 32,768 queries per device). Warm, in a cloned install without Steam, default settings, 4 interleaved
  pairs: avg about 76 against 80 FPS, 1% low about 43 against 36, worst frame about 29 against 33 ms. Without a kept
  pipeline cache every run hitches (1% low 6). Not a product path: our library in the game; the user's settings,
  primed MoltenVK caches and a cache build with Dota closed are unmeasured. Data: `.local/results/kosmickrisp/`.
  Patched (same entry): 17 of steamac's 98 KosmicKrisp patches ported to the same Mesa commit (query pools, caches,
  compile threads; `467db89f` in `.local/results/kosmickrisp/mesa-portc`) run the game with no shim workaround and
  warm by themselves from the second run, at the same speed; the full port and steamac's own tree are about 7%
  slower with falling lows. Use the 17-patch build for further KosmicKrisp work.
  A cache built with Dota closed works in the experiment with the unchanged derivation (FINDINGS 2026-11-29): first
  start on the tier's replay alone 75.8 FPS and 8 hitches (27 and 73 before the fix; warm 76.8 and 3-5; one cold
  start, no Steam). The earlier misses were the game resetting its video settings: KosmicKrisp reports device ID
  `64`, the game's MoltenVK `1b0203f0`, and the game then runs at shader quality 1. The shim must report MoltenVK's
  device ID, Vulkan 1.2 and MoltenVK's device extensions (in the experiment through `KKSHIM_*` variables; the app's shim reads `kosmickrisp.conf`) to
  the game and to the replayer, and the driver keeps `port/normalize-blend-key.patch`; no rule or table is needed.
  Without the device ID a start through Steam could overwrite the user's `video.txt` (unchecked). Open: Mesa's
  cache is 6.6 GB for the tier (the same Metal text under many keys; about 0.5 GB packed, estimated; closed by patch
  0020, below); the start
  through Steam and the series against primed MoltenVK followed (below). `kk-check.sh derive|keys|real|restore` reruns the checks; the
  miss logger works through the shim.
  The deciding series (FINDINGS 2026-11-29, through Steam in Offline Mode at the owner's settings, 2560x1440 with FSR,
  3 interleaved pairs): KosmicKrisp on caches built with Dota closed avg 62 FPS, 1% low 35.5, worst frame 33-35 ms;
  MoltenVK with the app's caches 80, 42, 27-30. WORSE at these settings; the gate for app work is not passed (superseded
  by the owner's decision of 2026-11-30 below; the gap grows with the pixel count: 59 FPS at
  render scale 1.0, 73 at 1920x1080, MoltenVK 79-85 throughout; 22% more GPU time per frame; `r_low_latency`, FSR and
  the submit thread do not close it; Mesa's Metal swapchain blits every frame into the drawable. REJECTED on this
  Mac; reopening needs driver work on the present path or the generated shaders).
  2026-11-30 (FINDINGS, two entries): the gap was the swapchain, not GPU work: Mesa's acquire blocks in
  `nextDrawable` 3.3 ms per frame. With `port/metal-wsi-present.patch` (`MESA_KK_WSI=direct`, build
  `porte-prefix`) KosmicKrisp is at 76.8 against 79.3 FPS, 1% low 42.5 against 41.8, worst frame about 1 ms longer:
  close, not a win; at 1920x1080 `direct`'s worst frames are worse than upstream's. Steam's Linux pipeline list is
  no better cache source: 555 of 616 game pipelines (90.1%) against the derived tier's 613 of 623 keys, and the
  driver's keys are the same with and without the shim's Vulkan 1.2 limit (so the limit may not be needed).
  Owner's decision 2026-11-30: ship it as it is, as an experimental opt-in row ("KosmicKrisp (experimental)" in
  Advanced settings, off by default, only in an app built with `make kosmickrisp`; the one owner-accepted exception to
  "no code of ours in the game"; MAINTAINING "KosmicKrisp (experimental)"). The device ID is read from Valve's MoltenVK
  at cache build (it holds the macOS version), not baked in; the game takes the shim only when the app, started as
  Steam's launch option, starts the binary itself (`game-launch`, reproduces `dota.sh`). In the app (FINDINGS 2026-11-30,
  "KosmicKrisp in the app"; the app's launch path from a wrapper, Steam offline; started by Steam's launch option once, to the main menu, same
  day: works, `video.txt` and MoltenVK's cache file untouched; the Steam overlay did not open: it hooks
  `presentDrawable:` and `commit` on a Metal 3 command buffer. Fixed (FINDINGS 2026-11-30, "The Steam overlay on
  KosmicKrisp"): `direct` presents through a Metal 3 command buffer that waits on an event from the Metal 4 queue, no
  `signalDrawable:` (with it ~3 FPS slower); driver `5713a28b`, app path 76.2-76.5 against MoltenVK 79.2-79.7; checked
  automatically: overlay library inserted, Shift+Tab posted to the game, screenshots (`.local/results/kosmickrisp/overlay/`), and by the owner in a start by Steam itself):
  cache 6.69 GB in 8.4 min; first start 77.0 FPS / 1% low 41.9 / worst 28 ms; warm 76.2-76.7 against MoltenVK 79.6-79.9,
  1% low 42.0-43.3 against 40.9-43.3. On KosmicKrisp the game overwrites MoltenVK's `shaders.cache.blob` at quit;
  `game-launch` puts it back.
  The cache with each text stored once (FINDINGS 2026-11-30, "KosmicKrisp's shader cache with each text stored once";
  `patches/kosmickrisp/0020-msl-text-once.patch`, ours): a shader entry names its MSL texts by blake3 digest, each
  distinct text is one entry; a missing text is a cache miss. 290 MB instead of 6.69 GB (7,035 texts, 638,901 shader
  entries), built in 7.1 min; driver `31d93fe5` (since 2026-12-01 `3d777ca1`: a text the disk cache lost is written again; same cache size, not run in the game) installed; first start 76.3 FPS / 42.9 / 27.7 ms; against the old
  driver interleaved 76.05 against 76.08 FPS, same lows; a full-cache replay 15.4-16.1 s against 15.8-26.4. The app's
  `kosmicKrispBytesPerPipeline` is 829 (19,020 before; its fill check refused the build with the old value).
  The rest of the gap (FINDINGS 2026-11-30, "The rest of KosmicKrisp's gap", Time Profiler aligned on 631 frames): the
  main thread gates the frame on both and runs about 0.5 ms (5%) more of the game's own code on KosmicKrisp (client
  systems +0.40, UI work moved from the job workers +0.26), with the same Rosetta translation, clock (3.92 GHz), counter
  mix and total CPU; Rosetta's runtime is not more; the driver's own code on it is 0.06-0.07 ms. No gain from patch
  0020 (upload-buffer reuse), MoltenVK's heap/budget, `maxUniformBufferRange` or `maxMemoryAllocationCount` in the
  shim, nor from answering the game with MoltenVK's features, limits, subgroup and format properties (FINDINGS
  2026-11-30, "KosmicKrisp answering the game with MoltenVK's...": median 12.81 against 12.82 ms; the game never reads
  the driver ID or name).
  On Dota 7004 (FINDINGS 2026-12-03, three entries): through the app's start path KosmicKrisp 73.4-73.7 against MoltenVK
  78.7-79.0 FPS, 1% low 33-38 against 41-45 (the owner felt the stutters); the present path (listener, user-interactive
  listener, GPU wait) and patch 0021 make no difference, yesterday's driver source is as slow; the Metal HUD costs about 1
  FPS; the text libraries are not the cause either (same gap without them; they raise both drivers' 1% low by about 2
  FPS). Left: the game builds 6999/7004 (cannot be run older); off by default, keep it so. Where the 0.76 ms goes (engine
  profile): +0.51 in the present step (WaitForPresent +0.30), +0.3-0.5 the game's own work; `r_low_latency` 0 changes
  neither driver nor the wait. Closing it needs driver work (where present waits, recording on own threads, shaders).
  Where the game threads wait (FINDINGS 2026-12-03, timing shim + wait probe + an experiment driver): KosmicKrisp's
  recording costs twice MoltenVK's on the game's threads (10.3 against 4.7 ms per frame summed), but moving it off them
  (deferred recording, or a driver thread that encodes and presents: `MESA_KK_ASYNC_SUBMIT`, experiment only) leaves
  the average unchanged; the main thread's extra wait is the engine's `WaitOnPresent` (0.41 against 0.12 ms) and a
  write lock, plus its own work. Deferred recording (`MESA_KK_DEFER_RECORD=1`, already in the driver) lowered the
  worst frame and raised the lows in 6 of 6 pairs; owner's decision the same day: on, set by the app's shim (`shim.c`),
  checked through the app's start path, the overlay and a start by Steam. Left: GPU time, what
  `WaitOnPresent` waits for.
  The GPU side (FINDINGS 2026-12-03, "KosmicKrisp's GPU side..."): at the owner's settings KosmicKrisp keeps the GPU
  active 95-97% (MoltenVK 89%) and at render scale 0.5 the gap is 3% with a better 1% low: it is GPU-bound. Per-pass
  GPU work is the same; less of it overlaps. NOT the driver's barriers (pairs, chain clearing, vertex freed, all
  render-pass barriers removed: at most +1%; no barriers at all: device lost) nor shared storage / heaps (Metal test:
  no difference). The shaders and the overlap (FINDINGS 2026-12-03, "KosmicKrisp's shaders and its pass overlap..."): the shaders are not slower (same fragment time; triangle merging left on and KK_WORKAROUND_14 off: no difference); the render-pass barriers serialize the passes (vertex alone 1.45 against 0.50 ms per frame), but dropping them all (a bound, not correct) brings the GPU's busy time to MoltenVK's and the frame rate up by only 1%: the rest is the main thread's extra time on KosmicKrisp, unexplained.

## Layout

Everything except the data folders is tracked and public (MIT), including this file. Keep it clean.
The product is ONE app; there are no production scripts.
- `src/launcher/` - the app (Swift), built as `src/bin/Dota2Launcher.app`, installed and
  shipped as "Dota 2 Launcher.app" (repo name: `dota-2-launcher`): `main.swift` (window, no-window flags),
  `Core.swift` (finding the game, state, rebuild, install), `Invoker.swift` (the rebuild), `Incremental.swift` (the
  incremental rebuild's decisions: stamp v2, installed list and diff, thresholds, delta schedule, failure memory,
  quarantine search, staleness, the single-instance lock, and the work's step weights and overall progress in percent,
  never going down (`RebuildTracker`, `MonotonicFraction`; a stopped rebuild read before it runs: `KeptSteps`,
  `resumePoint`); no app globals, tested by `make -C src test` with
  `src/tests/main.swift`), `Update.swift` (the update check after a Dota update, levels 1-3, level 3 off
  (`deltaEnabled`; passed test V1; off until a real Dota update is checked as V5); `--fingerprint`, `--plan`, `--update`, `--diff`, `--delta-run`; the "Engine table" row of System Info), `Sections.swift` (the window's collapsible sections "System Info" and "Advanced settings"; a section without
  rows is not shown; features add rows from their own files with `WindowRows.add`, MAINTAINING
  "Adding a row to the window"; builders `rowSwitch` (NSSwitch), `StatusNoteRow` (dot + text), `rowTwoNotes`,
  `showChoice` (three answers); `--preview` the window with no side effect), `SystemInfo.swift` (read-only Mac
  facts and samples, the Mac rows of "System Info", `--system`, `--system-json`), `FullSet.swift` (a release row of "Advanced
  settings": one row of two buttons, "Build the full set" (the rest of the first tier on request) and "Remove the shader
  caches", each with its status line), `KosmicKrisp.swift` (the experimental KosmicKrisp row, only
  in an app built with `make kosmickrisp`: its cache build, the run folder for the shim, the start through `game-launch`
  in launch-option mode; since 2026-12-02 (owner) no button: Rebuild shaders builds the cache after the shader work
  while the switch is on (`runKosmicKrispAfterWork` in `main.swift`, `kosmicKrispBuildFollows`; a due cache is due work,
  automatic with building automatically on, not again after its own failure, `failed.txt`; with nothing due it rebuilds
  both, the KosmicKrisp cache from nothing); the build's own `work/run/` and `work/shim.log`;
  Apple's Metal cache per driver since 2026-12-02: one folder per driver, the other kept in `caches/kosmickrisp/metal-mvk|kk/`,
  marker `metal-live.txt`, cut-swap record `metal-swap.txt`, `ensureMetalFolder` before the work, the KK build and every
  start from the app, the resting folder is the one a start by Steam would use (KK's only when on, built and the launch
  option set), `moltenVKMetalFolder` for the MoltenVK checks; decisions
  `metalSwapSteps` etc. in `Help.swift`; `--metal [mvk|kk]`; checked on throw-away folders only; `--kosmickrisp [build]`,
  `--preview-kk <state>`), `CleanCache.swift` (the work of "Remove the shader caches", back to stock; the confirmation
  offers "Restore the game's file" or "Remove" when the game's own file is kept (`CleanChoice`); `--clean [remove]`; the plan and texts in `Help.swift`, `cleanPlan`: stamp first, then the game's
  file (its own put back from `caches/original/`, the index `shaders.cache` kept), Apple's Metal folder, `caches/` but
  `rebuild.lock`; keeps `invoker/`, `samelength-*`, `launcher.log`), `Help.swift` (the window's instructions as
  sheets, shown only when their condition holds: the texts and conditions as pure functions, tested in
  `make -C src test`; `showHelp` in `Sections.swift`; also the start-over warning of Quit and Skip and play
  (threshold 15 s), the note of a resumed rebuild and the idle line of a stopped one, the first-start watcher's lines
  (`firstStartLines`: a whole percent, no time estimate since 2026-11-27; `--preview-firststart <fraction>|-`), the
  main window's pre-flight warnings under the small line (`preflightWarnings`: Low Power Mode, memory pressure, heat,
  display below its top refresh rate; at most 3, none when all is well, never blocking; no battery warning, FINDINGS has
  no measurement; `--preview-warn lowpower,memory,thermal,refresh`);
  `--preview-help rebuild|fullset|quit|skip|clean|cleanrestore|cleanplain|cleanbusy|guide` shows one at once in `--preview`,
  `--preview-job kk|fonts[,<fraction>]` a row job's bar (`PhaseTicker` in `Core.swift`: one monotonic percent),
  `--preview-work <fraction>[,<step>]` sample work, `--preview-idle <step>[,<passes>]` a stopped
  rebuild), `DockProgress.swift` (the
  work's bar on the Dock icon, cleared at every end), `WorkAlert.swift` (the notification when work of 15 s or more ends
  while the window is not in front; permission asked when the first long work has run 15 s, never at launch; the Dock
  icon bounces when not allowed; the decision and texts `workEndNotification` in `Help.swift`;
  `--preview-notify done|fullset|putback|update|starting|failed` shows a text in `--preview`). The main window's top (since 2026-12-02): status rows "Game" (the build), "Shader Cache" (the next start's driver's caches),
  "Metal Cache" (`statusRowLabels`, `gameStatusRow`, `shaderCacheStatusRow`, `metalStatusRow`), no build line or About
  button; three checkboxes under the status: "Build the shader caches automatically" (key `autoRebuild`, off by default since 2026-11-29, owner's decision: with it off, opening the app, the check after the game quits and `--quiet` start no build, rebuild, rest or update check; the window says what is due and Rebuild shaders starts it; put-backs always run; the decision is `dueWorkStartsNow` in `Help.swift`) above "Start Dota 2 automatically" above "Close the app after Dota starts" (key `quitAfterStart`, off; `quitAfterStartNow`). Closing the window hides it; Quit ends the app; after Play
  (or the automatic start, at once since 2026-11-27, no countdown; Option held while the app opens skips it for that run) the window stays and the check runs again when the
  game quits (`--quiet` and the launch option still end); the Dock icon's menu has only Play
  (`dockMenuItems` in `Help.swift`, since 2026-12-02). The launch settings of before (frame limit, `r_low_latency`,
  AVX, Metal HUD, four MoltenVK variables; `LaunchSettings*.swift`, `--settings`) were removed on 2026-11-25 after
  measuring (no released build ever wrote their files, so the app has no cleanup for them). Owner's decision
  2026-12-02 (partly reverses that): `LaunchSettings.swift`, the group "Launch settings" (all off by default, top to bottom: Metal HUD
  as `MTL_HUD_ENABLED=1` for the game only, `-novid`, `-prewarm_panorama`, `-console`, last the `-threads <n>` popup
  "Unset" + 1...logical CPUs with 8 marked measured; only switches found in the game's libraries, FINDINGS 2026-12-02:
  `-prewarm` and `+map_enable_background_maps 0` were removed), added in `becomeGame` to
  Steam's command and game-launch's (`launchCommandWithSettings`; a flag Steam's options hold is not added twice, the
  app's `-threads` replaces Steam's); only through Steam's launch option; no FPS claim beyond FINDINGS; owner's questions 7 and 8 not
  built; `--preview-launchsettings off|on|steamthreads`; MAINTAINING "Launch settings". The launch option's steps are one
  shared sheet (`launchOptionGuide`, "Done, it's set" / "Later", shown once by itself, key `launchOptionConfirmed`). `icon.swift` + `icon.json` (icons drawn at build time; previews for the README
  in `docs/images/`, the only image files in the repo, with `launcher-window.png`, a capture of `--preview`)
- `src/kosmickrisp/` - the experimental KosmicKrisp option's native parts: `shim.c` (the game's `libMoltenVK.dylib`
  stand-in, x86_64; reads `kosmickrisp.conf` next to itself), `../launch/game-launch.c` (starts the game as `dota.sh` does, the
  shim first), `build-driver.sh` (`make kosmickrisp`: Mesa `674c54fd` + `patches/kosmickrisp/` (17 ported from steamac,
  four of ours), the Khronos loader, zstd and SPIRV-Tools for x86_64 into the git-ignored `vendor/kosmickrisp/`)
- `src/launcher/AppUpdate.swift` (since 1.1.0, owner 2026-12-02): the app's own update from GitHub releases: the daily
  check (key `updateCheck`, on by default; nothing about the user is sent), the app menu's Check for Updates..., Update
  Automatically and status line (`AppUpdateMenu`; the "Updates" row went on 2026-12-02), the install on a click
  (zip checked by size, the API's SHA-256, entries, signature, bundle identifier, version; swapped in place, the
  version before kept as `.Dota 2 Launcher.previous.app`; relaunch with `--after-update`, which every later version
  must accept); `--update-check`, `--preview-update <state>`, test-only `--update-from` with `--data`. The first
  network access the app makes by itself; MAINTAINING "The app's own updates".
- Steam's launch option is read (never written) for the two experimental rows: `SteamLaunchOption` in `Core.swift`,
  `steamLaunchOptions` / `launchOptionState` in `Help.swift`, `--preview-launchoption <state>`; the account id and
  another command's text are never shown or logged.
- `src/launch/game-launch.c` - the helper both experimental options start the game with (`Contents/Helpers/game-launch
  <game> <shim folder or -> <library folder or -> [args]`; in the app only when either option is)
- `src/textlibs/` - the experimental text libraries option (owner's decision 2026-12-01; MAINTAINING "Text libraries
  (experimental)"): `build.sh` (`make textlibs`: HarfBuzz 0.9.35, Fontconfig 2.11.1, FreeType 2.5.3 + Infinality, Pango and PangoFT2 1.36.8 from
  upstream tarballs + `patches/textlibs/`, x86_64 `-O2`, reproducible, into the git-ignored `vendor/textlibs/`),
  `verify.sh <install>` (the identity gate with `experiments/textlibs/`; writes `known.txt`, the digests of the game's
  ten text files; without it the app has no row; its behaviour checks are `gate.sh`, their programs built by
  `gate-build.sh` into `out/gate/`, both also bundled for the app's own check). In the app: `TextLibs.swift` (row,
  `--textlibs [check]`, the app's own check after a Dota update changed some of the ten files, since 2026-12-03: symbols
  with `MachO.swift`, a Mach-O symbol reader, when only `libpanorama_text_pango` changed, else also `gate.sh`; outcomes in
  `textlibs/checked.txt` in the data folder; MAINTAINING "Text libraries (experimental)"),
  `--preview-textlibs`; its status ends with the pre-warm's state), key `textLibs`; takes effect only through Steam's launch option and when the game's ten
  files match `known.txt` or the app's own check passed for them.
- `src/cachetool.c`, `fozsynth.cpp`, `VcsExport.cs` - helpers bundled into the app by `src/Makefile`;
  `src/capture-hook/fozcapture.cpp` (capture interposer) and `fozmodules.cpp` - experiments only (answer keys, the
  miss logger, `fozsynth learn`); the Rubick code (`Capture.swift`, `Predict.swift`, `PredictedSet.swift`) was removed
  on 2026-11-25 (before 1.0.0; not in the published history);
  `launcher/Route2.swift` (Oracle, route 2) and fozsynth's capture-based modes were removed on 2026-11-25 (before 1.0.0);
  `invoker.cpp` (`fozsynth derive`, `fozsynth learn`), `invoker-rules.h` (its shader-quality rules as small functions, tested by
  `src/tests/rules.cpp` in `make -C src test`), `invoker-engine.txt` (Invoker's built-in engine table, bundled into the app),
  `invoker-engine-known.txt` (the table's baseline for the staleness signal: learned build, renderer SHA-256, known families; not in the stamp) and `launcher/Invoker.swift` are Invoker, the default way (FINDINGS 2026-11-25);
  `invoker-tier.txt` (the tier table: `static` and `flags` rows of shader family + stage, static and flag names, learned
  from Steam's Linux pipeline list; bundled; decides the build order only, not in the stamp; `fozsynth derive --tier`
  writes `tier.txt`; the matching rule and stale check in `invoker-rules.h`; the two-step rebuild in
  `Invoker.swift` `rebuildInTwoSteps`, state `caches/tier-state.txt`; FINDINGS 2026-11-26) and
  `experiments/invoker/tier-table.py` (converts / relearns it; MAINTAINING "Relearning the tier table")
- `Makefile` - `make` (fetches/builds Fossilize, builds the app; needs no Dota install: helpers
  link against `src/capture-hook/libMoltenVK.tbd`), `make install` (to /Applications), `make dist` (the app zipped
  into `dist/`, ad hoc signed; no installer or disk image), `make vcsexport`, `make experiments`
- `.github/workflows/build.yml` - builds the zip WITH both experimental options (owner, 2026-12-01) and publishes the
  release on a `v*` tag (zip + Pango's source; no checksum file). The text libraries' gate cannot run there:
  `src/textlibs/verified.txt` lists the library byte sets that passed it, `src/textlibs/known.txt` the game files;
  a tagged build whose bytes are not listed fails (MAINTAINING "Text libraries (experimental)"). Runner label
  `macos-latest` (the pinned `macos-26` got no runner). It runs on a `v*` tag, a pull request or by hand, not on a push to
  `main` (owner, 2026-12-02). 1.0.0 is one commit; from 1.0.1 (2026-12-02) releases are
  ordinary commits on top with a new version and tag: no more amending or force-pushing `main`.
- `experiments/` - bench.sh + frames-summary.py (the measurement harness), workloads.sh,
  mvk-hitches.py, herodemo.lua, fozjoin, ab-compare.py / bench-json.py, misslog/, invoker/; see its README
- `docs/` - `README.md` (index), `results.md` (detailed and historical measurements moved out of the README on 2026-11-28), `MAINTAINING.md`, `FINDINGS.md` (experiment log; every experiment gets an entry),
  no roadmap in the repository (the first roadmap was closed on 2026-11-25, the safe one on 2026-11-26; ideas that need
  our code in the game are kept privately in the git-ignored `.local/unsafe/`): open work is in MAINTAINING "Open items", what
  not to re-propose without a new hypothesis in MAINTAINING "Settled, parked and rejected", the safe rule in MAINTAINING
  "What counts as safe"; `offline-testing.md`, `incremental-rebuild.md` (rebuild only what a game update changed; levels 1-2 built, level 3 built, passed
  test V1 and off until a real update (V5); its "Implementation" section says what differs from the design; FINDINGS 2026-11-25), `shader-cache.md` (how the shader cache feature
  works, Mermaid diagrams; GitHub renders them, no image files), `ways.md` (hero names for
  the ways of building the cache: Alchemist, Rubick, Tinker, Oracle, Invoker)
- `vendor/Fossilize` (submodule, pinned, `ignore = dirty`), `patches/` (macOS build fix; read-only on-disk
  pipeline cache for the spread passes, `FOSSILIZE_PIPELINE_CACHE_READONLY=1`; `kosmickrisp/`: Mesa patches for `make kosmickrisp`, README there), `CHANGELOG.md`, `LICENSE`, `THIRD_PARTY_NOTICES.md` (shipped inside the app)
- `.claude/CLAUDE.md` (this file) and `.claude/agents/`: `findings-auditor` (checks README and
  docs numbers against the log; run it before publishing and after new experiments) and
  `source-reader` (facts from Fossilize / MoltenVK source and the game's libraries, with
  file:line), `bench-analyst` (checks an experiment's runs against the method, numbers and a
  verdict suggestion for FINDINGS). All read-only.
- `.claude/settings.json` + `.claude/hooks/`: `publish-scan.sh` blocks a
  `git commit` that adds personal paths, Steam ids or data files (`--all` scans every tracked file;
  can also be linked as `.git/hooks/pre-commit`). Revert: remove the entry from `settings.json`.
  (The game guard hook was removed on 2026-11-24; the offline rule and the backup rule still apply.)
- `.claude/skills/`: `/experiment <hypothesis>` (prior-entry check, plan, runs, log) and
  `/pre-publish [version]` (privacy scan, auditor, `make dist`, changelog). User-invoked only.

App data: `~/Library/Application Support/Dota2Launcher/` (invoker/ export; caches/ with stamp.txt (v2: env/set/hint), blob.sha,
installed.blob, installed-set.txt + installed-modules.txt, tier-state.txt (stage=tier|full, tier table digest, rest=wanted), quality<n>/ (the same files kept for the other shader quality level, with metal/: Apple's Metal cache folder, and tier-state.txt for a kept first tier), quality-metal/ (that folder copied before a rebuild for another level), failures.txt, quarantine.txt, updates.tsv, staleness.txt,
rebuild.lock, check/, original/, previous/, resume/, first-start.txt, kosmickrisp/ (the experimental option: stamp.txt, mesa-<driver>/,
work/ while it builds, run/ with the shim's copy and kosmickrisp.conf, shim.log, metal-mvk/ or metal-kk/ (the other
driver's Apple Metal folder), metal-live.txt, metal-swap.txt during a swap), textlibs/fonts-seen.txt (written by the
rebuilt Pango in the game: the font pre-warm's list), update/ (latest.json: the last update check; the download while an
update installs), and during a flip the short-lived quality-metal.partial/,
quality-metal-earlier/, quality-metal-left/, quality-putback/; samelength-*/ helper copies (under /private/tmp/dota-2-launcher-<uid>/
when the data path is too long); launcher.log). Test without the game: `Dota2Launcher --info|--rebuild|--repair|--clean|--prepare|--derive <dir>|--system|--fingerprint|--plan|--update|--diff|--delta-run|--tier-run|--kosmickrisp [build]|--metal [mvk|kk]`; `--clean` only against
throw-away folders (`--data`, `--game-dir`, `--steam-dir` and `--metal-cache` all given; the app refuses a part of them); the window
with no side effect: `--preview`.

Git-ignored: `.local/` (all private and generated data, `.local/README.md`: `results/` experiment output,
`replays/`, `research/` private working notes, `retired/` retired tools and documents, `unsafe/` ideas and mock-ups
that need our code in the game, `unsafe/implementation.md` the plan for them), `.claude/settings.local.json`,
`vendor/vrf/` (the ValveResourceFormat CLI `make vrf` downloads; bundled into the app), `vendor/kosmickrisp/` (the
KosmicKrisp driver's sources and build, `make kosmickrisp`), build output
(`*/bin`, `dist/`).

Publishing rules: tracked files are public. No personal paths (`/Users/...`), account ids,
machine identifiers, or real Steam manifest ids. Allowed: learned tables of names (the engine table
`src/invoker-engine.txt` and its baseline, the tier table `src/invoker-tier.txt`: shader family, static, flag and
state names, no shader code, no pipeline), and `patches/textlibs/` (owner's decision 2026-12-01: our own patches that
reproduce Valve's changes to FreeType and Fontconfig from how the game's libraries behave: settings values, line-metric
rules, the font-loading hook, the font-file filter; no Valve code), with the digests of the game's text files. Not allowed: anything else derived from Valve's shaders or from other
players' data: captures, caches, extracted shaders, Steam's Linux pipeline list, its modules and its pipelines (they
stay in the git-ignored `.local/results/`). Write `<repo>` for the checkout path, `<account id>` for Steam ids and
`<manifest id>` for a depot manifest. Commit only when asked to.

## Rules for the app

- No environment variable is a switch, in the app or its helpers (owner, 2026-11-28). What tests need is a command-line
  flag (the folder flags and `--preview-*`, `LaunchFlags` in `Incremental.swift`); variables the app sets for its own
  child processes are fine.
- Work stops at once when Dota 2 appears (finished steps kept); finished steps also survive a refused install. A write
  that fails on a nearly full disk is transient, otherwise a failed database write and unreadable shader files are
  deterministic (`failureKind`).

## Environment notes

- Reference machine for the published numbers: MacBook Pro, M4 Pro, macOS 27.2 (details in
  `docs/FINDINGS.md`, "Baseline facts").
- The app finds the install through Steam's library records; the default location is
  `~/Library/Application Support/Steam/steamapps/common/dota 2 beta/`.
- The game can only be started for tests with Steam in Offline Mode, which only the person at
  the Mac can switch on. Ask for it; never work around it.
- Screenshots (`screencapture`) need Screen Recording permission for the app the shell runs in.

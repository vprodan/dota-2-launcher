# Rule: offline-only testing

All tests, benchmarks and experiments in this project run with Steam in Offline
Mode. This applies to every contributor, human or AI assistant, and to any script in this repo.

## Why

- Safety: experiments may involve modified env vars, swapped libraries, config
  hacks and `-insecure`. None of that should ever touch a VAC-secured or
  matchmaking session.
- Reproducibility: no network jitter, no game coordinator, no surprise patch
  download mid-run, no other players' cosmetics changing the shader load.
- No collateral damage: a crashing experiment must not cost a real match,
  MMR or a low-priority penalty.

## The rule

1. Before any test launch: Steam > Go Offline, and wait for Steam to restart offline.
2. Test launches include `-insecure` (starts without VAC) as a second guard.
3. Allowed test scenarios: replay/demo playback, local bot match, demo hero mode.
   Not allowed: matchmaking of any kind, online lobbies, spectating live games.
4. Scripts that launch the game for testing must refuse to run unless the user
   has confirmed offline mode (prompt or explicit `--i-am-offline` flag).
5. Before going back online: revert every experimental change (stock dylibs,
   no experimental env vars, no `-insecure`) and verify game files in Steam if
   any file inside the install was touched.
6. Nobody launches a test while online, and nobody proposes "just try it in a real match".

## Consequence for the backlog

Anything that can only be measured online (network, server tick, real 5v5 with
live cosmetics) is out of scope for testing. Approximate it offline with a replay
of a real late-game teamfight.

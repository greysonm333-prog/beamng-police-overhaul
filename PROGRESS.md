# PROGRESS

## Done
- **M0 (merged, PR 1 + 2):** in-game probe spikes. Key findings in `docs/spikes/RESULTS.md`: cold spawn freezes
  0.4-0.9 s (so police come from a hidden pre-spawned pool), own steering controller is precise (vanilla AI only
  navigates), Vue HUD apps work, remote spike strips work, raycasts are cheap, routing is expensive.
- **M1 core (branch `m1/integration`, unit-tested only):** `pog_core_main` entry point with on/off switch and
  subsystem lifecycle; log, events, config (validated, saved to `settings/pog/config.json`), scheduler (rates,
  budgets, cost stats), seeded rng; `pog_adapter` engine gateway; police config/fleet selection.

- **M1 complete on `m1/integration` (unit-tested only, 511 tests incl. a whole-mod boot test):** hidden police pool
  (activate, then teleport, then verify placement), vanilla police off incl. traffic police, police driver
  (`pog_driver` + `pog_police_drivers`: follow, holdBeside, matchSpeed, stop, aiTraffic), Dragy meter + store +
  PogDragy/PogControl apps, debug overlay + PogDebug app, perf spike (`pog_spike_runner.run("perf")`),
  `pog_core_main.dumpStatus()` -> `settings/pog/status.json`, M0 spike bugs fixed.

- **First in-game M1 run (2026-12-07, PR 3 merged):** mod boots, vanilla police off, pool built 6/6 then 8/8,
  4 Dragy runs recorded, vanilla-police/traffic/OOBB capabilities present. The perf spike ended in a GPU hang
  (D3D12 "GPU stopped responding", DXGI device hung, then 0xC0000374) about 27 s after the pool was ready. No Lua
  error before it; earlier sessions with more spawns did not hang. Treated as a driver/renderer hang; rerun asked
  with a clean NVIDIA driver, `-gfx d3d12 breadcrumbs`, BeamMP off.
- **Fixes from that run (branch `m1/fixes-crash`):** pool waits up to 20 s for the road graph (it is not loaded at
  level ready, so the pool parked next to the player); spike log lines mirror live to beamng.log (a crash lost
  them); Dragy history write moved out of the sample task (22 ms frame), sample budget 1 ms.

- **Perf spike passed in game (2026-12-07, Borderless):** baseline 13.9 ms/frame, about 0.57 ms per active police
  car (r2 0.60, noisy), 8 cars measured, recommended unit cap 6 for a 4 ms budget. Pool placement error <0.1 mm
  over 9 placements (M0: 58-126 m). Driver follow mode drives straight into barriers (no obstacle handling yet).
- **Driver fixes from the in-game Run 5 (branch `m1/follow-trail`, unit-tested only):** follow now tracks the
  target's trail (it aborted on "lateral" ~5 s in, the target frame swings sideways by gap x turn angle in curves);
  pool cars send the size measured at spawn (the spawn box stays where the car spawned, so parked cars sent
  "badDims"); a lateral abort logs its error numbers in beamng.log.
- **Bullet system R&D (branch `claude/project-thread-sfam8a`, unit-tested only, standalone):** GE projectile
  flight (drag + gravity), world hits by raycast, car hits traced in the car's VM against collision triangles with
  a penetration/ricochet model, realistic damage through vanilla paths (slow tyre leaks, glass/light break groups,
  windshield after N hits, fuel tank, radiator/oil pan, engine, tiny dents with a scale slider), node-anchored
  bullet-hole decals, POG Weapons app (Fire/Tune/Hits/Perf), key bindings, report file. Design:
  `docs/weapons.md`; run sheet: `docs/weapons/RUN_SHEET.md`.

## Next
- Greyson runs `docs/m1/RUN_SHEET.md`; read results from his user folder; set the unit cap from the perf result.
- M2: police brains (state machine), chases, simulated radio.

## Decisions
- Teleport pool cars only while active: M0 showed `setPosRot` on an inactive car does not stick (58-126 m off);
  the 10-15 m "errors" on other paths were the car driving away before measurement.
- Vanilla traffic police: our hook `onTrafficSpecialVehiclesProviders` runs after `gameplay_police` (hooks run
  in name order) and unregisters the "police" provider; plus a sweep removing any traffic car with role police.
- Bullets: hitscan-style GE projectiles + per-car triangle tracing instead of physical jbeam bullet nodes (gun mods
  that use nodes lag at a few hundred rounds); default damage "Realistic" (Greyson), `weapons.dentScale` to exaggerate.
- Dragy: mph first, km/h second; compact meter + timeslip popup; bests per car setup (model + parts + vars hash).

## Known bugs / unverified
- Driver has no stuck detection: in the first run a follow-mode car got stuck behind a barrier and kept pushing.
  Needed (M2): no progress for a few seconds while commanded to move -> reverse/re-route, else abort and report.
- Display: alt-tabbing out of exclusive Fullscreen (D3D12) hung the GPU on Greyson's PC twice; use Borderless.
- Every vehicle spawn logs `Camera switched to "orbit"`; check in game that the player's camera/vehicle focus is
  not moved by pool spawns. Renderer logs "bindless material cbv array exhausted (8192 slots)" with many cars
  (also seen in sessions without the mod's pool; watch it if hangs repeat).
- Unverified in game: `getAllVehicles`, `removeTraffic`, `unregisterSpecialVehicleProvider`, debugDrawer
  signatures, `core_vehicle_manager.getVehicleData`, `be:getObjectOOBBHalfExtentsXYZ` axis order,
  `ai.setMode("traffic")`, siren audio. Driver validated only up to 18 m/s in M0 (cap 25 m/s).
- Bullet system: no engine call ran in game yet; most uncertain are decals on car meshes, GE `require("pog/...")`,
  `getNodeAbsPosition`, particle emitter datablocks (`docs/weapons.md`, Known limits).

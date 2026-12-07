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

## Next
- Greyson runs `docs/m1/RUN_SHEET.md`; read results from his user folder; set the unit cap from the perf result.
- M2: police brains (state machine), chases, simulated radio.

## Decisions
- Teleport pool cars only while active: M0 showed `setPosRot` on an inactive car does not stick (58-126 m off);
  the 10-15 m "errors" on other paths were the car driving away before measurement.
- Vanilla traffic police: our hook `onTrafficSpecialVehiclesProviders` runs after `gameplay_police` (hooks run
  in name order) and unregisters the "police" provider; plus a sweep removing any traffic car with role police.
- Dragy: mph first, km/h second; compact meter + timeslip popup; bests per car setup (model + parts + vars hash).

## Known bugs / unverified
- Unverified in game: `getAllVehicles`, `removeTraffic`, `unregisterSpecialVehicleProvider`, debugDrawer
  signatures, `core_vehicle_manager.getVehicleData`, `be:getObjectOOBBHalfExtentsXYZ` axis order,
  `ai.setMode("traffic")`, siren audio. Driver validated only up to 18 m/s in M0 (cap 25 m/s).

# PROGRESS

## Done
- **M0 (merged, PR 1 + 2):** in-game probe spikes. Key findings in `docs/spikes/RESULTS.md`: cold spawn freezes
  0.4-0.9 s (so police come from a hidden pre-spawned pool), own steering controller is precise (vanilla AI only
  navigates), Vue HUD apps work, remote spike strips work, raycasts are cheap, routing is expensive.
- **M1 core (branch `m1/integration`, unit-tested only):** `pog_core_main` entry point with on/off switch and
  subsystem lifecycle; log, events, config (validated, saved to `settings/pog/config.json`), scheduler (rates,
  budgets, cost stats), seeded rng; `pog_adapter` engine gateway; police config/fleet selection.

## In progress (M1)
- Police driver (vehicle `pog_driver` + GE `pog_police_drivers`): branch `m1/driver`, partial.
- Dragy meter + timeslip app + control panel: branch `m1/dragy`, partial.
- Hidden police pool, vanilla police suppression (incl. traffic police), debug overlay, perf test (0-8 cars),
  M0 bug fixes, M1 run sheet.

## Decisions
- Teleport pool cars only while active: M0 showed `setPosRot` on an inactive car does not stick (58-126 m off);
  the 10-15 m "errors" on other paths were the car driving away before measurement.
- Vanilla traffic police: our hook `onTrafficSpecialVehiclesProviders` runs after `gameplay_police` (hooks run
  in name order) and unregisters the "police" provider; plus a sweep removing any traffic car with role police.
- Dragy: mph first, km/h second; compact meter + timeslip popup; bests per car setup (model + parts + vars hash).

## Known bugs / unverified
- M0 bugs to fix in M1: props spike `findClosestRoad` table arg (fixed in adapter), strip spawn detection,
  PIT offset narrower than cars, frame-spike metric misses the spawn frame, garbage first speed after teleport.
- Unverified in game: `getAllVehicles`, `removeTraffic`, `unregisterSpecialVehicleProvider`, debugDrawer
  signatures, `core_vehicle_manager.getVehicleData`, siren audio.

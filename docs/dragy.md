# Dragy performance meter

Code: `pog/dragy/meter.lua` (pure timing), `store.lua` (pure history), `main.lua` (engine glue, subsystem
`pog_dragy_main`). UI: `PogDragy` app. Control panel: `pog/ui/panel.lua` and the `PogControl` app.
Status: unit-tested (meter, store, main with the fake engine, panel). Not yet tested in game.

## What is measured and how it is timed

The car is sampled every frame: simulation clock (sum of frame dts), horizontal speed (from the velocity vector,
vertical part ignored), cumulative horizontal distance (sum of position steps) and height. Samples with an
implausible speed (`pog_adapter.pose().valid == false`, over 150 m/s) are skipped; a position jump (teleport,
reset) or a gap over 1 s resets the meter.

| Result | Starts | Ends | Ranked by |
|---|---|---|---|
| 0-60 mph, 0-100 km/h | standing start (see below) | speed reaches the target | time |
| 1/8 mile, 1/4 mile | standing start | 201.17 m / 402.34 m driven | time (trap speed shown) |
| 60-100 mph, 60-130 mph, 100-200 km/h | first upward crossing of the lower speed, in a standing run or a roll | upper speed reached | time |
| 60-0 mph | downward crossing of 60 mph | extrapolated stop | distance |

- Standing start: speed at or below 0.2 m/s for 0.5 s makes the meter READY. Leaving standstill starts a launch
  candidate that counts once speed reaches 0.6 m/s within 1 s (hysteresis against physics jitter). The start time
  is extrapolated back to zero speed from the first two moving samples, so it lies between frames.
- Every threshold crossing is interpolated inside the frame with a constant-acceleration model, so a constant
  acceleration is timed exactly at any frame rate.
- A run ends when all targets are done, when speed falls 3 m/s below the peak (lift), at a stop, or after 60 s.
  The timeslip lists every result reached.
- A result is invalid when speed dropped by more than 1 m/s inside its range (shown, not ranked). Elevation change
  and grade are recorded for every result; over `dragy.slopeLimitPct` it is flagged and cannot set a best.
- Optional rollout (`dragy.rollout`): standing results start after the first foot (0.3048 m) of travel. Bests with
  and without rollout are kept apart.
- Braking tests under a gentle stop are not reported (see `BRAKE_*` constants in meter.lua).

## History file

`settings/pog/dragy/history.json` (user folder), version 1: setups keyed by car setup (model plus hash of every
part choice and tuning variable), each with `name`, `model`, `config`, `created`, `updated`, `runs` (newest 50,
oldest first, each `{at, kind, endReason, peakMps, rollout, results[]}`) and `bests` (per result id, `@rollout`
suffix for rollout results). At most 100 setups are kept (least recently used dropped). A corrupt or unreadable
file gives an empty history; a file from a newer version is never overwritten. Full format in store.lua.

## UI events (via guihooks.trigger)

- `PogDragyLive`, about 15 Hz while a car is driven: `{ state, stateLabel, speed, speedUnit, speedAlt, elapsed,
  split?, splitValid?, unit, setup }`. `{ off = true }` while the meter or mod is off.
- `PogDragyTimeslip` when a run ends: `{ setup, unit, kind, endReason, rollout, rolloutNote?, slopeLimitPct, peak,
  peakAlt, duration, hasPb, popupSeconds, runs, rows[] }`. Row: `{ id, label, time, dist, distAlt, grade,
  slopeFlag, valid, pb, trap?, trapAlt?, invalid?, best? }`. The primary unit comes first, the other unit second
  (`trap` / `trapAlt`).
- `PogDragyBests` on `requestState()`, vehicle change, unit change, new run or clear: `{ setup, unit, runs, rows[] }`.
- Lua events: `dragy.runFinished { setup, timeslip, newBests }`.
- Lua API: `pog_dragy_main.requestState()`, `pog_dragy_main.clearHistory(setupKey)` (default: current car, `"*"`
  clears everything).

## Settings

`dragy.enabled` (true), `dragy.rollout` (false), `dragy.primaryUnit` ("mph" | "kmh", default "mph"),
`dragy.slopeLimitPct` (1.0), `dragy.popupSeconds` (12). Change them from the control panel (unit) or
`pog_core_main.setSetting(key, value)`.

## Control panel (PogControl)

`pog_ui_panel.request()` pushes `PogPanel` `{ version, enabled, running, level, debugOverlay, failures, dragyUnit,
dragyEnabled, poolCounts, summary }`; the app also listens to the `PogState` event from `pog_core_main`. Buttons call
`pog_core_main.setEnabled`, `setDebugOverlay`, `setSetting("dragy.primaryUnit", ...)` and
`pog_ui_panel.saveStatusReport()`. `pog_core_main.dumpStatus` does not exist yet, so the report falls back to
writing `pog_core_main.status()` to `settings/pog/status.json`.

## API assumptions

| Call | Status |
|---|---|
| `pog_adapter.playerVehicleId`, `pose`, `uiTrigger`, `readJson`, `writeJson` | verified (M0) |
| `pog_adapter.vehicleSetup` (`core_vehicle_manager.getVehicleData(id).config`) | unverified: if it fails every car is key "unknown" and shares one set of bests |
| UI: `useBridge()` events/`api.engineLua` in a Vue app, `engineLua` reaching `pog_dragy_main` / `pog_ui_panel` / `pog_core_main` globals | the same pattern as the M0 probe app; the new apps themselves are untested |
| Vehicle velocity as the speed source (not wheel speed) | verified usable in M0; wheelspin is not distinguished |

## How to test in game (for the run sheet)

1. Start the game with the mod, load a map, open the UI apps menu (Add app > Utility) and add "POG Dragy" and
   "POG Control". Check Control shows the version, "On", level and pool counts.
2. Control: toggle 3D markers (Home tab; POG Debug shows numbers without them), toggle Dragy unit (the meter swaps big/small units), switch
   Mod OFF (Dragy shows "Meter is off", Control keeps working), switch it back ON. Press Save for a status report
   and check `settings/pog/status.json` / beamng.log.
3. Meter: stand still on flat road, launch, hold to above 60 mph and past 100 mph. Check the READY, GO, RUN
   labels, the timer, the timeslip popup (0-60, 0-100 km/h, trap speeds mph first), auto-dismiss after the
   configured seconds and click-to-dismiss.
4. Do a second faster/slower run: PB badge only on the faster. Compare 0-60 with an independent timer or recording.
5. Do a quarter-mile run, a roll 60-100 mph run, and a 60-0 braking stop.
6. Drive uphill: the result shows the slope flag and no PB. Enable `dragy.rollout` and repeat.
7. Change the car (or its parts/tuning) and check the Bests list is separate; switch back and the old bests return.
8. Restart the game: bests persist (`settings/pog/dragy/history.json`).

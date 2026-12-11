# Self-test (one button, in game)

Status: **unit-tested only; not run in game yet.** Every engine call it adds is marked below. The engine-call
check and the car check (2026-12-11) are described at the end.

The run sheets asked for 20+ manual steps per build. `pog_selftest_main` does the mechanical ones itself and
writes pass / fail / skip with the numbers behind each verdict, so a test session starts with one click and only
the things eyes and ears must judge are left.

## How to run it

- **POG Control** app, Home tab: **Self-test > Run** (the button turns into **Stop** while it runs, about 15 s).
- Or the GE console: `pog_selftest_main.run()`; `pog_selftest_main.abort()` stops it.
- Stand on a road with a few metres of free space to one side, traffic off. If a car is parked within 40 m it is
  used as the target; otherwise a parked police pool car is placed `selftest.targetDistance` (9 m) beside you,
  shot, repaired and parked again. With neither, the shooting part is skipped and says so.
- Results: a toast with the totals, failed checks listed in POG Control, the whole table in `beamng.log`
  (lines tagged `selftest`), and `settings/pog/selftest/report.json`.

## What it checks

| Check | How | Pass means |
|---|---|---|
| `mod.subsystems`, `mod.tasks` | `pog_core_main.status()`, scheduler stats | every subsystem loaded, no task raised errors |
| `engine.calls` | `pog_adapter.capabilities()` | a **note** (not a failure) lists engine functions this game version lacks |
| `engine.draw` | `pog_adapter.drawFailures()` | no draw call failed |
| `police.fleet` | `pog_police_pool.pogStatus().slots` | every pool car of the cars-by-wanted-level fleet is our own `pog_*` config (a **fail** names any stock stand-in or car that did not spawn; skipped for a fleet override) |
| `police.officers` | `pog_chase_gunfight.figureStatus()`, the game option `enableSeatOccupants` | every officer of the police cars that are out has a figure in his seat (skipped with no police car out; a **note** when the game option is off). Whether they are drawn is for your eyes |
| `gun.cursor` | `adapter.cursor()`, `adapter.cameraTurn()`, setting `gun.cursorAim` | the mouse cursor and the camera-turn timer third-person aim needs can be read (a **note** when no cursor is in the window; skipped with cursor aim off) |
| `target`, `plan` | the target car loads `pog_ballistics` and answers `selfTestPlan` | the car built its hit model and found rays |
| `door`, `sideGlass`, `windshield`, `tire`, `light`, `radiator`, `fuelTank`, `engine` | a real round along the planned ray | the car reported the expected crossing / effect |
| `through` | a rifle round on the side window's line | it crossed the cabin and left the far side |
| `sideGlass.game` | `obj:beamIsBroken` over the pane's glass breakGroup, before and after | the game broke the beams |
| `light.game` | the lens deformGroup in the car's triggered list, and `obj:beamIsBroken` over the light's mounting breakGroup | the lens cracked and no mounting beam broke (the light is still on the car) |
| `windshield.game` | triggered deform groups | the pane switched to its cracked look |
| `car.impactSounds` | the car's count of impact files played and files that failed to load, before and after | the mod's own impact sounds loaded and played (a failure means the game's sounds played instead) |
| `heli.engine` | `pog_police_heli.probe()`: builds the helicopter model, rotors and searchlight 60 m over your car for a moment, moves and aims them, plays the rotor file silently, creates and moves the silent 3D rotor sound (a failure there is a note: use `heli.rotorSound = chunks`), removes it all | the game created, moved and removed every piece (it cannot say whether it looks or sounds right) |
| `tire.game` | `obj:getGroupPressure`, before and 5 s after | the pressure fell by at least 3 % |
| `car.errors` | the car's own error counter | no Lua error in the car during the run |
| `world` | a round into the road 16 m ahead | a world hit came back |
| `perf` | bullet system timing for this run only (stats are reset at the start) | under the limits in `checks.PERF` |

A part the car does not have (no radiator in the hit model, no glass-only break group) is a **skip** with the
reason, never a failure. A ray blocked by a wall or by your own car is not fired.

## How a ray is chosen

`pog_lib/selftest_targets` (in the target car's VM) proposes rays from the hit model's geometry: side-facing
steel at door height, the largest side-glass and windshield triangles, a tyre sidewall, and component spheres
(light from its end of the car, radiator from the front, engine and tank from the side). Each proposal is
**dry-traced** on the model (no damage) and only kept if the round really reaches that part, so a mirror or a
bumper in the way cannot turn into a false failure. Up to 8 tries per part.

## Still for your eyes

The report repeats this list every time: spiderweb then shards on side glass, the cracked windshield look,
real gunshot sounds inside and outside, crosshair colours, small dents.

## Files

| File | VM | What |
|---|---|---|
| `mod/lua/common/pog_lib/selftest_targets.lua` | vehicle | pure: pick confirmed rays on a hit model |
| `mod/lua/vehicle/extensions/pog/ballistics.lua` | vehicle | `selfTestPlan`, `selfTestState` (readbacks) |
| `mod/lua/ge/extensions/pog/selftest/checks.lua` | GE | pure: shot plan and every verdict |
| `mod/lua/ge/extensions/pog/selftest/main.lua` | GE | subsystem: target car, step queue, report, UI state |

Rounds fired by the self-test carry `tag = "selftest:<run>:<part>:<n>"` on `weapons.shot` and `weapons.hit`,
and no `shooterId`, so police reactions to gunfire ignore them.

## Engine calls added

| Call | Where | Status |
|---|---|---|
| `veh:requestReset(RESET_PHYSICS)`, `veh:resetBrokenFlexMesh()` | `pog_adapter.resetVehicle` (repairs the borrowed pool car) | unverified in game; the flowgraph "Reset Vehicle" node makes these calls (atlas 0.40.5) |
| `obj:beamIsBroken(cid)` | `pog_ballistics.selfTestState` | unverified in game; vanilla `beamstate.lua` uses it (atlas 0.40.5) |
| `obj:getGroupPressure(pg)` | `pog_ballistics.selfTestState` | already used by the slow tyre leak (worked in runs 2-4) |

Settings: `selftest.targetDistance` (9 m), `selftest.usePoolCar` (on).

## Engine-call check (2026-12-11)

`pog_adapter` marks each engine call `[verified]` (measured in game) or `[unverified]`. Greyson asked for one run
to turn the unverified list into facts, so the self-test now ends with **Checking engine calls**
(`mod/lua/ge/extensions/pog/selftest/calls.lua`, `pog_selftest_calls`). It also runs alone: POG Control > Tools >
Reports > **Check engine calls** (`pog_selftest_main.run({ only = "calls" })`, about 10 s).

- Every adapter function whose comment or body says "unverified" (65 on 2026-12-11, with PR 72) is called once, the way the
  mod uses it, and judged: **pass** = ran and the game's answer was checked (a value in range, an object found in
  the scene by its id, a car that moved where it was sent, a car that reported back); **ran** = no error, but the
  game gives nothing to read back (a sound at volume 0.0001, a draw under the ground); **fail** = raised,
  missing, or an impossible answer; **skip** = the situation did not allow it (no traffic car, no pointer in
  the window, no borrowed police car).
- Calls that move, light or repair a car only use the police pool car the self-test borrowed (teleport, reset,
  light bar on then `lightbarOff`, seat figure in and out, plates set again with their own design). The player's
  car is only read. `removeFromTraffic` is tried on the walking figure, which is spawned 10 m behind you and
  removed again (a short freeze). Props, emitters, decals and draws go 400 m under you and are removed.
- Results: `settings/pog/selftest/engine_calls.json` (every call with its verdict and detail), `selftest calls`
  lines in `beamng.log`, and in the self-test report the summary row `engine.unverified` plus one `engine.<fn>`
  row per failure.
- `tests/spec/selftest_calls_spec.lua` reads `adapter.lua` and fails when an unverified function has no probe
  (or a reason in `M.NOT_PROBED`), so a new unverified call cannot be missed.
- After a run: change the markers of the calls that passed to `[verified in game <date>]` (ran = "ran without
  error in game"), and look at every fail.

## Car check (2026-12-11)

POG Control > Tools > Cops > **Car check** (`pog_selftest_carcheck.run()`; press again to stop). Not part of the
self-test run (it takes about a minute per car); the self-test shows its last result as row `police.carCheck`.

1. Finds the level's longest near-straight paved road on the road graph (`pog_lib/car_check`): curves gentler
   than 800 m radius, or 350 m when that gives less than 1.5 km, at most 3.5 km, no grade over 8 %, no narrow
   lanes or dirt. Every car runs the same road.
2. For each distinct model/config of the police pool (or the tier list when there is no pool): spawns a fresh car
   at the start (a short freeze), lets it settle on its brakes, then `pog_carcheck` (vehicle extension) drives it
   at full throttle: pure-pursuit steering, lifting only for a curve it cannot take flat out, braking to a stop
   60 m before the end. The steering direction is learned from how the car turns (flipped once if needed).
3. Each frame its speed and distance feed a Dragy meter (same rules as the player's: 0-60 mph, 0-100 km/h, 1/4
   mile, no rollout). Top speed = highest speed; **reached** when it stopped rising at full throttle (gain under
   0.15 m/s² over 3 s), which also ends the run early; otherwise it is a lower bound ("+", still rising when the
   road ran out). Runs also end on a crash (8 m/s lost in 0.5 s without braking), not moving, or 100 s.
4. Checks the tier order: no car of a higher tier may be slower to 60 mph (0.05 s tie) or have a lower reached top
   speed than a car of a lower tier. A lower top speed that was still rising is listed as "unsure".

Needs traffic off and no chase. Results: toast, `carcheck` lines in `beamng.log` (a table of every car),
`settings/pog/selftest/carcheck.json`. The car is never watched by the camera; the numbers are the result.

| File | VM | What |
|---|---|---|
| `mod/lua/ge/extensions/pog/selftest/calls.lua` | GE | engine-call probes, verdicts, report |
| `mod/lua/ge/extensions/pog/selftest/carcheck.lua` | GE | car check subsystem |
| `mod/lua/common/pog_lib/car_check.lua` | both | pure: road search, driver, top speed, tier order |
| `mod/lua/vehicle/extensions/pog/carcheck.lua` | vehicle | drives the car being measured, reports at 10 Hz |

Engine calls of the car check: `spawnVehicle`, `deleteVehicle`, `pose`, `roadGraph`, `groundZ` (adapter); in the
car `input.event(..., FILTER_AI)` (the race driver's inputs), `ai.setMode("disabled")`, `obj` pose getters and
`queueGameEngineLua` (all used in game before).

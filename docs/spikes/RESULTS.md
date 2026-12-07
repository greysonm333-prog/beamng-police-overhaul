# Milestone 0 results

Run by Greyson on 2026-12-07 on BeamNG.drive **0.40.6.0.312033**, West Coast USA,
i7-13700F / RTX 4060 Ti. All nine runs from the [run sheet](RUN_SHEET.md) completed.
Raw result files are kept outside the repo; numbers below are copied from them.

## Verdict per spike

| Spike | Verdict | Checks passed | Headline |
| --- | --- | --- | --- |
| `ui` | Works | 10 / 10 | Both Vue and Angular HUD apps receive Lua data and call back; round trip 31 ms mean, 47 ms p95; 99.8 % of packets answered |
| `world` | Works | 21 / 22 | Road graph 8,482 nodes / 9,227 edges, readable in 18 ms; line-of-sight rays cost about 7 µs each |
| `spawn` (traffic off / on) | Works, with one big caveat | 35 / 35, 36 / 36 | Vanilla police can be kept out; light bar switches; **a cold spawn freezes the game for 0.4 to 0.9 s** |
| `driver`, our controller | Works very well | 37 / 38 | Holds 10 m behind at 30 mph within 3 cm sideways and 1 cm in gap |
| `driver`, vanilla AI | Not usable for tactics | 34 / 37 | Gap error 7.4 m RMS, overshot to 45 mph and was aborted |
| `driver`, PIT nudge | Partly | 38 / 39 | Setup position held within 3 cm, but cars touched before the nudge and the nudge did not spin the target |
| `props` (two runs) | Works for remote strips | 22 / 31, 24 / 34 | Flex-R, Flex-R dual and Edge-R spawn, deploy and retract; a car driving over one lost 2 tires |

## Details and what they change

### HUD apps (ui)
- Vue path (`ui/modules/apps/<Name>/app.json` with `"vue": true`, `app.vue`, `@/bridge`) loads in 0.40.6.
  **Decision: all HUD apps are Vue.** The Angular fallback can be dropped.
- Lua to app (`guihooks.trigger`) and app to Lua (`bridge.api.engineLua`) both work; Lua return values reach the
  app through the `engineLua` callback. Sending cost is negligible (under 0.2 ms worst tick).
- About 11 % of the app's idle polls went unanswered (screenshot: 465 of 523). Harmless here, but the M1 Dragy app
  should rely on pushed events and treat polls as a fallback.

### World
- `map.getMap()` returns the graph instantly; walking all nodes in chunks cost 18 ms over 5 frames.
- `map.findClosestRoad` costs about 0.01 ms per call. Route queries (`map.getPath` / `getGraphpath`) cost
  3 to 16 ms for 3 to 5 km routes, so **routing must be rate-limited and spread across frames** (budget: at most
  one route query per frame, cached per unit).
- `castRayStatic` costs about 7 µs per ray. Six units plus the helicopter at 10 Hz is about 0.02 ms per frame:
  **line of sight is effectively free**, so we can afford several rays per check (roof, body, wheels).
- Whether static rays are blocked by vehicles was **inconclusive** (both test rays hit something 0.7 to 2.2 m from
  their origin). Assume they are not, and handle vehicles blocking sight with our own box checks.

### Spawning and vanilla police (spawn)
- 1,873 configs; police configs found by `configType = "Police"`.
- Our spawned cars were never claimed by vanilla traffic or police, and vanilla pursuit can be suppressed per
  vehicle with `ignorePursuit` (a forced pursuit test went to mode 1 without it and stayed at 0 with it).
  `gameplay_police` strictness and enable switches can be set and restored.
- Light bar modes 1 and 2 (vanilla: lights, then lights plus siren) switch through `electrics.setLightbarSignal`, and
  the game's own vehicle state reports the new mode. The siren sound itself was not measured.
- Setting velocity from GE right after spawning works: the car starts at road speed (20 m/s) and AI keeps it there.
  One of six trial cars took heavy damage on arrival and stopped, so the spawn pose needs a ground and clearance check.
- **Cold spawn call blocks for 400 to 880 ms.** That is a visible freeze every time a unit arrives.
  The cheaper paths are all under 2 ms: activating a deactivated car, unhiding a hidden car, or teleporting an active
  car. **Decision: physical police are a pre-spawned, deactivated pool**, filled at level load or behind a loading
  moment, and "materializing" a unit means teleport plus activate. `core_vehicleActivePooling` exists and works;
  `core_vehiclePoolingManager` does not.
- Frame time rose by several ms with each extra active car in these runs. M1 must measure steady-state cost per
  active police car to set the physical-unit cap (currently 6).

### Driving control (driver)
- Our controller (AI disabled, steering/throttle/brake from a vehicle-side controller, target pose from GE at 30 Hz,
  control loop about 130 Hz, compute 0.2 ms):
  - follow at 10 m: lateral error 2.7 cm RMS, gap error 1.1 cm RMS once settled;
  - PIT setup (2.2 m to the side, bumper at the rear axle): settles in 5.2 s, then 3 cm sideways, 34 cm lengthways.
- Vanilla AI follow lagged about 17 m behind (gap error 7.4 m RMS) and overshot to 45 mph. **Decision: vanilla AI is
  used only for navigation (routing, patrol, response driving); every close-quarters maneuver uses our controller.**
- The 2.2 m side offset is narrower than the two cars (about 2.2 m wide each), so they touched before the nudge.
  Fix: derive the offset from the measured widths plus a margin.
- The 1 s, 8 % steering nudge turned the target only 4.6° and did not spin it. A real PIT needs a stronger and
  longer steering profile plus a speed increase into the contact; this is M5 tuning work, now known to be feasible.

### Spike strips (props)
- Strips are a vehicle prop, model `spikestrip`, configs `edge40`, `edge40_2x`, `edge40_5x`, `edge90`,
  `edge90_3x`, `edge90_4x`, `edger`, `flex4`, `flex8`, `flexr`, `flexr_dual`.
- The remote types (`edger`, `flexr`, `flexr_dual`) spawned in about 0.1 s, and deploy and retract both work with
  `caseCoupler.toggleGroup()`. **Decision: police use `flexr`/`flexr_dual` for planned spike deployments.**
- Driving a pickup over an armed `edger` deflated 2 tires (`isTireDeflated` in `wheels.wheelRotators`).
  Tire damage is readable, which the police picture and HUD need.
- The other eight configs reported "spawn failed", but the game log shows they did spawn; the spike misread the
  return value (those configs have no controllers). They may have been left in the world during the run.
  Fix in M1: detect the new vehicle by id, and always clean up.
- The road-point lookup failed because the spike passed a plain table to `map.findClosestRoad`, which needs a
  `vec3`; it fell back to "straight ahead of the player". Placement error was 0.9 to 2.1 m. Fix: pass a `vec3`.

## Bugs found in our spike code

| Spike | Bug | Fix |
| --- | --- | --- |
| props | `map.findClosestRoad` called with a table instead of `vec3` | Pass `vec3` |
| props | Spawn treated as failed for controller-less configs; possible leftover props | Find the spawned vehicle by id; clean up on every path |
| driver | PIT side offset smaller than car width | Offset = half widths + margin |
| spawn | Frame-spike metric excludes the frame containing the spawn call, so it under-reports cold spawns | Measure the call frame itself |
| spawn | First speed sample after teleport is garbage (e.g. 98,633 m/s) | Skip the teleport frame |

## Impact on the design

1. **Physical police come from a pre-spawned pool**, never a cold spawn during play.
2. **Our own controller drives every close maneuver**; vanilla AI only navigates.
3. **Line of sight is cheap; routing is not.** Budget routing per frame and cache paths.
4. **HUD apps are Vue only.**
5. **Spike strips use the vanilla remote props**, so tire physics stay vanilla.
6. M1 adds a performance measurement of steady-state cost per active police car before the unit cap is fixed.

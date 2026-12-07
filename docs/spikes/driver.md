# Spike: `driver` (precision driving for PIT and boxing)

## The question

Can we drive a police car precisely enough for a PIT manoeuvre and for boxing a car in?
That means holding a commanded **lateral offset** and **longitudinal position** relative to a
moving target car at 20-35 mph, and then making a **short, controlled steering input** into
the target's rear quarter.

Why it matters: PIT, boxing and rolling roadblocks are the pursuit tactics the design leans on
most. If vanilla AI can do it, we use vanilla AI. If only our own controller can do it, every
real (spawned) police car needs our vehicle-side driver for close-quarters work. If neither can
hold about 0.3 m laterally, those tactics have to be faked (scripted forces or animation-style
nudges) or dropped, which changes the pursuit design a lot.

## What the spike does

1. Finds the longest straight multi-lane road on the map from the road graph (the search is
   spread over frames so the game does not freeze).
2. Spawns a target car and a police car in the rightmost lane, police behind.
3. The target drives itself with the vanilla AI at a steady 30 mph.
4. The police car is driven one of two ways (parameter `mode`):
   - `"input"` (default): vanilla AI off. Our controller in the car (vehicle extension
     `pog_spike_driverCar`) steers and works the pedals. The game engine sends it the target's
     position 30 times a second.
   - `"ai"`: vanilla AI `follow` mode, then `chase` mode for the PIT phase, speed-capped at 40 mph.
     Same measurements, so the two modes can be compared directly.
5. Sequence:
   - **warmup**: the target reaches speed. In `input` mode the police car also runs a tiny
     steering test (±6 % steering for 0.6 s each way) to learn which input sign turns left.
   - **follow** (10 s): 10 m behind the target, centred on it.
   - **PIT setup** (10 s): 2.2 m to the side (left by default), with the police front bumper
     level with the target's rear axle.
   - **nudge** (1 s, only with `pitNudge = true`, `input` mode only): a fixed small steering input
     towards the target.
   - **release** (3 s): wheel straight, brake.
6. Aborts at once if either car goes over 45 mph, if the police car yaws faster than 1.2 rad/s
   outside the nudge, if the police controller loses its position by 6 m, or if the road runs out.
7. Cleans up whatever happened: deletes both cars and puts you back in your own car.

## Steps for Greyson

1. Install the mod zip as described in the main README.
2. Start BeamNG.drive, choose **Freeroam**, load **West Coast USA**, and pick any car.
3. Make sure **traffic and police are off** (top menu, Traffic: none). Freeroam starts with
   traffic off, so this is normally already the case.
4. Leave your car parked where you spawned. Do not pause the game while the spike runs.
5. Open the Lua console with the `~` key and make sure the context drop-down says **GE**.
6. Run our controller first (about 1 minute):

   ```lua
   pog_spike_runner.run("driver")
   ```

   The camera moves to the police car. **Do not touch the keyboard, wheel or gamepad** until the
   console prints `spike 'driver' done ...`; the police car listens to normal driving inputs.
7. Run the vanilla AI for comparison:

   ```lua
   pog_spike_runner.run("driver", {mode = "ai"})
   ```

   After it finishes, copy `settings/pog/spike_results/driver.json` somewhere safe (for example,
   rename it to `driver_ai.json`): every run overwrites the same file.
8. Run the contact test. This one deliberately bumps the target car:

   ```lua
   pog_spike_runner.run("driver", {pitNudge = true})
   ```

9. Optional: repeat step 6 with the police car on the target's right side:
   `pog_spike_runner.run("driver", {side = -1})`.
10. Send back every `driver*.json` from `<user folder>/settings/pog/spike_results/` and
    `<user folder>/beamng.log`. If you can, also send a short video of steps 6 and 8.

If the console says **"your car is clear of the test road" failed**, the spike chose a road next to
your car. Drive a few hundred metres away from any big road and run it again (the result file
records where the straight is, under `straight.startX/startY`).

To stop a run at any time: `pog_spike_runner.abort()`. Cleanup still runs.

Other parameters (all optional): `targetMph` (20-35, default 30), `followGap` (m, default 10),
`pitLateral` (m, default 2.2), `sendHz` (20-60, default 30), `watch = false` (camera stays
in your car), `policeModel`/`policeConfig`/`targetModel`/`targetConfig`, `aiMode`
(`"follow"` or `"chase"`), `aiPitMode` (`"chase"` or `"follow"`), `inputFilter` (`"pad"` or
`"ai"`, see the API table).

## What it measures and how to read it

All errors are measured in the game engine from both cars' positions, the same way in every mode.
The reference point is the centre of the police car's **front bumper**, expressed relative to the
centre of the target's **rear bumper** (along the target's heading and to its left).
"Steady" values use the second half of each phase, after the transition.

| Record / check | Meaning | Pass |
| --- | --- | --- |
| `vehicle control loop >= 20 Hz` | how often our controller ran in the car (`vehicleLoopHzMin/Mean`) | ≥ 20 Hz |
| `target pose stream >= 20 Hz at the car` | how often target positions arrived (`vehicleMsgHzMin`) | ≥ 18 Hz |
| `follow lateral RMS` / `follow gap RMS` | steady follow errors (`phases.follow`) | ≤ 0.30 m / ≤ 1.0 m |
| `PIT lateral RMS` / `PIT lateral max` | steady side-offset errors (`phases.pitSetup`) | ≤ 0.25 m / ≤ 0.50 m |
| `PIT longitudinal RMS` | steady bumper-to-rear-axle error | ≤ 0.50 m |
| `PIT position settles within 6 s` | time until both errors stay inside 0.3 m / 0.75 m (`settleTime`) | ≤ 6 s |
| `no unintended contact before the nudge` | bounding boxes never came within 0.1 m (`closestGapM`) | no contact |
| `nudge made contact` | contact during nudge or release (geometry or the collision table) | contact |
| `targetYawChangeDeg`, `pitEffect` | how far the target turned after the nudge (`pitEffect` = 15° or more) | recorded |
| `maxSpeedMph`, `policeMaxYawRate` | safety margins | recorded |
| `poseConsistency*`, `getFrontPositionVsOursMeanM` | whether the car-side and GE-side positions agree | recorded |
| `searchFrameMsMax`, `geFrameWorkMsMax`, `vehicleComputeMsMax` | frame cost of the spike | recorded |

In `ai` mode the same checks run with an `[ai]` prefix. Vanilla AI has no concept of a lateral
offset, so its PIT checks are expected to fail. The interesting numbers are its follow errors,
and how close `chase` gets to the PIT position.

The thresholds come from car geometry. At a 2.2 m centre-line offset, two ~2 m wide cars have
about 0.2 m between them. Lateral errors much above 0.25 m RMS mean accidental contact while
boxing. A longitudinal error of 0.5 m still keeps the police bumper on the target's rear wheel
arch, which is where a PIT has to push.

### What would change the design

- **`input` passes, `ai` fails**: expected outcome. Close-quarters tactics use our own
  vehicle-side controller; vanilla AI is used only for getting there (chasing on the road graph).
- **`input` holds follow but not PIT** (lateral RMS 0.25-0.6 m): boxing is restricted to looser
  formations, and PIT needs a dedicated short-range controller (more tuning, a speed-dependent
  gain schedule) before M2.
- **Both fail badly, or the loop or stream rate is under 20 Hz**: driving inputs from Lua are not
  precise enough. PIT and boxing get scripted assists (small applied forces or brief AI-path
  overrides), and the pursuit design has to plan for that.
- **The nudge makes contact but the target barely turns** (`targetYawChangeDeg` under 15°): PIT
  needs a stronger or longer input, or a speed difference. That is a tuning question, not a design
  question.
- **The steering probe is inconclusive or finds `inputForLeft = +1`**: the steering sign we
  believe in (negative = left) is wrong. That is fine; the controller adapts. Record it for M1.

## API assumptions

| Call (VM) | What we expect | Source | Confidence |
| --- | --- | --- | --- |
| `map.getMap().nodes` (GE) | table nodeId → `{pos, radius, links}`; `links[other]` = edge with `drivability`, `oneWay`, `inNode`, optional `lanes` string | used widely by mods. The node fields are from the previous worker's notes and were **not re-verified** in this session | medium |
| edge `lanes` string, `+` = lane in the inNode→outNode direction (GE) | per-direction lane count | not verified. The code falls back to the road width when the string is absent | low |
| node `radius` = half road width (GE) | used for the rightmost-lane offset | not verified | medium |
| `core_vehicles.spawnNewVehicle(model, {pos, rot, config, cling, vehicleName, autoEnterVehicle})` (GE) | spawns and returns the vehicle object | BeamNGpy `researchGE.lua` (`handleSpawnVehicle`): [github.com/mshtyusuf/beamngpy](https://github.com/mshtyusuf/beamngpy). `autoEnterVehicle` is not in that source; cleanup restores your car anyway | medium |
| config path `vehicles/fullsize/police.pc` | the Gavril Grand Marshal police config | not verified. The spike falls back to the bare model and records it | medium |
| `quatFromDir(dir, up)` facing `dir` (GE) | spawn rotation | not verified. The spike checks the spawned heading and retries with `-dir`, recording which convention worked | low |
| `veh:getPosition()`, `getDirectionVector()`, `getVelocity()`, `getID()`, `delete()` (GE) | pose, velocity, id, delete | BeamNGpy `researchGE.lua` (vehicle state, `handleDespawnVehicle`) | high |
| `veh:getSpawnWorldOOBB():getPoint(0..7)` (GE) | 8 corners of the car's box, giving length, width and bumper offsets | BeamNGpy `researchGE.lua` (`handleGetBBoxCorners`). Falls back to an assumed 5.2 × 2.0 m box | medium |
| `veh:queueLuaCommand(str)` (GE → vehicle) | runs Lua in that car's VM | BeamNGpy `researchGE.lua` | high |
| `be:getPlayerVehicle(0)`, `be:enterVehicle(0, veh)` (GE) | read and switch the player's car (camera) | BeamNGpy `researchGE.lua` (`enterVehicle`). `getPlayerVehicle` is not verified | medium |
| `map.objects[id].objectCollisions[otherId]` (GE) | per-vehicle contact list | not verified (memory of vanilla gameplay code). Only a second contact signal: the geometric box test is primary | low |
| `extensions.load(name)` in the vehicle VM; vehicle extension `updateGFX(dt)` hook | loads our extension; called every graphics frame | standard extension system; not re-verified in this session | medium-high |
| `obj:getPosition()`, `getDirectionVector()`, `getVelocity()`, `getID()` (vehicle) | own pose | BeamNGpy `researchVE.lua` (`getVehicleState`) | high |
| `obj:getFrontPosition()` (vehicle) | front of the car; diagnostic only | BeamNGpy `researchVE.lua` | medium |
| `obj:queueGameEngineLua(str)` (vehicle → GE) | runs Lua in GE | BeamNGpy `researchVE.lua`; vanilla `input.lua` ([gist](https://gist.github.com/GettingWhiter/38d585e1517e38845053f199f47493be)) | high |
| GE and vehicle `getPosition()` return the same point | car-side and GE-side bumper estimates agree | not verified. Measured by `poseConsistency*` | medium |
| `input.event("steering"/"throttle"/"brake"/"parkingbrake", value, filter)` (vehicle) | drive the car directly | BeamNGpy `researchVE.lua` (`input.event(key, val, 1)`), [forum post](https://www.beamng.com/posts/1120451), vanilla `input.lua` signature `event(itype, ivalue, filter, angle, lockType, ...)` ([gist](https://gist.github.com/ikt32/207027cc29f1869a43f6ccef054e3845)) | high |
| filter `FILTER_PAD` global (value 1), or `"FILTER_AI"` with `inputFilter = "ai"` (vehicle) | gamepad-style smoothing without auto-centring; avoids `FILTER_DIRECT`, which needs a wheel angle | `input.lua` gists above. `"FILTER_AI"` appears in a newer `input.lua` copy | medium |
| steering sign: negative = left (vehicle) | sign of `input.event("steering")` | vanilla `kbdSteer` sends `right - left` (gist above). **Measured in game** by the warmup probe, not assumed | medium (measured) |
| `electrics.values.steering_input` (vehicle) | echo of the applied steering; diagnostic | [forum.beamng.tech](https://forum.beamng.tech/t/vehicle-ai-control/422) mentions electrics steering | medium |
| `ai.setMode("manual"/"disabled"/"follow"/"chase")`, `ai.setSpeedMode("set"/"limit")`, `ai.setSpeed(mps)`, `ai.setTarget(nodeId)`, `ai.setTargetObjectID(id)`, `ai.driveInLane("on")` (vehicle) | vanilla AI control | BeamNGpy `researchVE.lua` (`handleSetAiMode`, `handleSetAiSpeed`, `handleSetAiTarget`, `handleSetAiWaypoint`, `handleSetAiLine`). `"follow"` mode and `"set"` speed mode are not in that source | medium (`follow`/`set`: low) |
| arcade gearbox: holding the brake at standstill selects reverse | why stops use the parking brake | memory of game behaviour, not verified | low |

Every vehicle-side call reports its outcome as a check (`police car: ...`, `target car: ...`),
so the result file shows which calls exist in v0.40.

## Files

- `mod/lua/ge/extensions/pog/spike/driver.lua`: GE spike: setup, phases, safety, measurement, cleanup.
- `mod/lua/ge/extensions/pog/spike/driver/straight.lua`: longest-straight finder and polyline helpers (pure, tested).
- `mod/lua/ge/extensions/pog/spike/driver/metrics.lua`: error, statistics, contact and rate maths (pure, tested).
- `mod/lua/vehicle/extensions/pog/spike/driverControl.lua`: the controller (pure, tested against a kinematic model).
- `mod/lua/vehicle/extensions/pog/spike/driverCar.lua`: vehicle-side glue: inputs, AI calls, telemetry.
- `tests/spec/driver_*_spec.lua`: unit tests, plus an end-to-end run of the glue against a fake engine.

## Known risks and open questions

- **Soft-body physics is not the kinematic model.** The gains are tuned only against a
  kinematic bicycle model in the tests. Tyre slip, steering lag and suspension will differ.
  Expect a tuning pass from the first results; all gains are overridable through
  `driverControl.defaults`.
- **Input filter lag.** `FILTER_PAD` may smooth the steering. `steerEcho` against `steer` in
  `lastTelemetry` shows how much. If the lag is large, try `inputFilter = "ai"`.
- **Latency.** Target poses cross VMs once per frame and are extrapolated by their age. Unknown
  ordering between GE and vehicle frames can leave about one frame (~0.2 m at 30 mph) of gap bias.
  The GE-side measurement includes it, so the numbers are honest.
- **Bumper positions are estimates** from the spawn bounding box (mirrors and bull bars count).
  This adds a constant bias to the longitudinal error, the same in both modes.
- **The road may be too short.** If the longest straight under 12° per node and 4 m chord
  deviation is shorter than ~720 m, the run stops early and says so. The road-graph thresholds
  are in `driver/straight.lua`.
- **Vanilla `follow` AI mode** may not exist or may behave differently in v0.40. Its report
  check shows that.
- **The PIT nudge strength** (8 % steering for 1 s) is a guess, and `targetYawChangeDeg` tells
  us how good it is. Real PIT also uses a small speed difference, which is not tested here.
- **Open question for Greyson:** is a target at a constant 30 mph on a straight a good enough first
  test, or do you also want a gentle-curve run? (The controller has curve feed-forward, but the
  spike only picks straights.)

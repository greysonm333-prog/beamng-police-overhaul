# Police driver (M1)

The production version of the M0 driver spike. Each police car in the world runs our own controller in its
vehicle VM. It steers, accelerates and brakes the car through `input.event`. Vanilla AI is used only as a
hand-off (`aiTraffic`); it does no close manoeuvres. Status: unit-tested. Nothing here has run in game yet
(the M0 spike controller it is ported from has).

## Parts

| File | VM | Role |
|---|---|---|
| `mod/lua/vehicle/extensions/pog/driver/control.lua` (`pog_driver_control`) | vehicle | Pure control law, no engine calls |
| `mod/lua/vehicle/extensions/pog/driver.lua` (`pog_driver`) | vehicle | Glue: own pose, inputs, AI hand-off, telemetry, safety |
| `mod/lua/ge/extensions/pog/police/drivers.lua` (`pog_police_drivers`) | GE | Attach/detach, commands, target pose feed, GE safety, status |

## Modes

| Mode | Target | What the car does |
|---|---|---|
| `idle` | no | Released: no inputs from us, vanilla AI off |
| `stop` | no | Brakes in a straight line to a standstill, then sets the parking brake |
| `follow` | yes | Drives the target's own path (a breadcrumb trail of its rear bumper, 1 m spacing, 250 m kept) and holds `gap` m of trail (default `drivers.followGap`, 10 m) behind it, centred on that path, so it takes curves and lane changes where the target did |
| `holdBeside` | yes | Holds a slot beside the target: `side` = `"left"`/`"right"`, `along` = m from the target's rear bumper (default: its rear axle) |
| `matchSpeed` | yes | Matches the target's speed and holds its heading relative to the target (no vanilla lane keeping while our inputs drive) |
| `aiTraffic` | no | Hands the car to vanilla AI traffic mode (drives around on its own; used by the perf test) |
| `aiGoto` / `aiFollow` / `aiChase` | no / id / id | Vanilla AI drives to a road node / follows a vehicle / vanilla `chase` mode on a vehicle (presses it, aims ahead); `hot` = no speed limit and whole road, `aggression` 0.3-1 (`ai.setAggression`) |
| `race` | optional | Drives a corridor from the GE side (`setCorridor`) on its own racing line, as fast as the grip allows; with a target it holds `gap` m plus a headway by `aggression` (0.35 s calm .. 0.12 s at 1) behind its rear bumper. `aggression` 0.3-1 = share of the grip used, `pass` = may overtake obstacles. See "Race mode" |
| `pit` | yes | PIT from `side`, at up to `drivers.raceMaxSpeed`: closes at up to 8 m/s, aligns with the front bumper 0.6 m past the target's rear bumper, so its front wheel sits behind the target's rear axle (within 1 m along, 0.5 m across, 0.2 rad, held 0.25 s; gives up after 10 s), then (2026-12-11, Greyson: "goal is for cop to knock out my rear wheels to the side and spin me out") holds that slot (speed relative to the target clamped to 2 m/s plus a 1.5 m/s creep, light brake allowed so it slows with a target that slows instead of running up its side) and turns its nose into the quarter: up to 0.5 rad of heading into the target over 0.3 s, at most 10 m/s of sideways speed and 11 m/s2 of yaw acceleration (`M.pitPushWheel`); 2.5 s push, breaks off 10 m back. Spun = the target's yaw rate over the limit or its heading turned from where it was at first contact. Telemetry `pitPhase` (align/contact/clear) and `pitResult` (spun/pushed/alignTimeout). Simulated with a contact model (tests/support/sim_contact.lua, sim_pit.lua): spins a human-like counter-steering driver 40-89 mph both sides; not tested in game |
| `boxLead` | yes | Rolling box lead: in front of the target, centred, `gap` m (3) between bumpers, passing it on the routed path; with `squeeze` it drives 1.5 m/s slower than the target. No contact abort . Target slower than 3 m/s: waits up to 9 m back to pull out, gives 0.5 m more room, cuts in once its rear bumper is 0.6 m past the nose and stops 3 m further on, still turned in (across the lane); `side` picks the pass side |

Command flags: `offset` (follow: lateral m from the target's path, + left; used to pull in behind a stopped car
offset to the left), `box` (any mode: contact with the target is expected, no contact abort), `closing` (m/s: cap on the
closing speed towards a slot, for a gentle approach to a car that stands still).

**M0 bug fix:** the side offset in `holdBeside` is `targetWidth/2 + ownWidth/2 + drivers.lateralGap` (0.5 m),
never the fixed 2.2 m that was narrower than the cars. Own width comes from `pog_adapter.dimensions` (the spawn
box, read right after the pool spawns the car). Target width comes from `pog_adapter.liveBox`.

## Frames and signs

- World: x and y are horizontal, z is up. A heading `(fx, fy)` is a unit vector; its left is `(-fy, fx)`. Yaw
  grows counter-clockwise.
- Target frame: origin at the centre of the target's rear bumper, `s` forward and `y` to its left.
- `leftCmd`: +1 is full left. The raw input is `leftCmd * inputForLeft`. Vanilla `input.lua` sends
  steering = right - left, so `inputForLeft = -1`. M0 measured the sign but did not record it, so a one-time
  steering probe per car confirms it (`steerProbe`; the result is remembered in the VM).

## Control loops (ported from M0, unchanged gains)

- **Lateral:** lateral error → desired lateral speed (`lateralKp`, capped `maxLateralSpeed`) → heading relative
  to the target (capped `maxRelHeading`) → wheel angle (`headingKpLat`, bicycle model), plus a small integral
  trim inside `lateralIBand`. Curve heading feed-forward comes from the target yaw rate (GE estimates it from
  successive headings, smoothed).
- **Longitudinal:** gap error → relative speed (`gapKp`, capped `maxClosingSpeed`, slewed) → speed PID →
  throttle/brake with a deadband. The setpoint decelerates before it stops, so it never steps.
- **Transitions:** setpoints are slewed and routed around the target, never through it. Steering and pedal
  outputs are rate limited, so a mode change produces no step.
- Every constant (units and reason) is in `M.DEFAULTS` at the top of control.lua. Each can be overridden with
  `pog_driver.configure{tuning = {...}}`. Settings exposed in GE: `drivers.poseHz` (30), `drivers.maxSpeed`
  (25 m/s; M0 validated up to 18 m/s, raised after the run sheet), `drivers.followGap` (10 m),
  `drivers.lateralGap` (0.5 m).

## Follow trail and speed

- Follow keeps a trail of the target's rear bumper (1 m spacing, 250 m). It starts with a smooth Hermite leg
  from the police car to the target, so a car placed before the target turned still starts on its path.
- The car's place on the trail is searched only 10 m back to 40 m ahead of where it last was, so a trail
  that loops back near the car cannot pull the projection onto the wrong part.
- Speed is capped to `sqrt(5 m/s^2 / curvature)` for the sharpest trail curve from one car length behind to
  25 m ahead, compared with the car's true speed (not its speed along the trail).
- Steering lock: 0.9 of full lock up to 6 m/s, blending to the M0 limit 0.5 at 14 m/s (unverified in game).

## Safety layers

1. **Vehicle:** no target pose for `targetTimeout` (0.5 s) → brake. Stale for `targetLostAbort` (2 s), overspeed
   for 2 s, lateral error over 4 m for 1 s, body contact, or stuck (asking for 3+ m/s with 30%+ throttle while
   under 1 m/s for 3 s) → abort to stop. Lateral and stuck aborts send their numbers (error, s, y, heading,
   speed, frame) and GE logs them.
2. **Vehicle:** garbage speed readings (> 150 m/s, M0 bug 5) are skipped; teleports and resets re-latch the
   controller.
3. **Vehicle:** a Lua error in the control step releases the pedals and sets the parking brake.
4. **GE:** the target car disappears → `stop` and `drivers.aborted {reason = "targetGone"}`. Implausible target
   readings (`pose.valid == false`) are never sent.

## Race mode (`pog_lib/raceline.lua`, `pog_lib/race_driver.lua`; unit-tested only)

The car plans and drives its own line; the GE side only says where the road is.

- **Corridor** (GE -> car, about 2 Hz): `setCorridor {seq, vEnd, flat, obstacles}`. `flat` = 6 numbers per point
  (`x, y, z, roomLeft, roomRight, speedCap`; cap 0 = none), 2 to 120 points, starting a few metres behind the car.
  `obstacles` = up to 8 cars `{x, y, vx, vy, length, width}`. `vEnd` = speed allowed at the corridor's end (0: the
  car plans to be able to stop there, so it never outdrives what it has been told about the road).
- **Line**: the path of least bending inside the corridor (banded least squares with the walls as active
  constraints, half a car width plus a margin kept clear), which gives late-apex, out-in-out lines by itself.
- **Speed**: forward/backward pass over the line with a friction circle (cornering uses up braking grip), crests,
  the point caps and `vEnd`. Obstacles: pass on the side with room, else follow at their speed, else stop.
- **Driving**: steering = curvature feed-forward + lookahead feedback + a per-corner trim + yaw damping; brakes as
  late as the envelope allows; the next 0.4 s of the line are kept when a new corridor arrives (no twitch).
- **Gap to the suspect** (2026-12-10, after Greyson's run: "when i slowed down, the cop slowed down as well way
  too quick"): wanted gap = `gap` + headway x own speed (0.35 s at aggression 0 .. 0.12 s at 1; the lead's 4.5 m
  + 0.18 s at the default 0.75 = about 8 m at 45 mph, 11 m at 80 mph). Closing speed = what it can still brake
  off before that gap with a share of its braking (0.4 calm .. 0.9 at 1), so it keeps its speed towards a
  suspect that has slowed and brakes late. Brake check: the suspect's braking is estimated (low-passed, up
  to 12 m/s2) and fed forward, a suspect braking gentler than the closing plan is matched (no closing in on
  it), and 0.15 s of own speed is taken off the room for the lag. Simulated at the lead's gap and aggression
  1, from 15-40 m/s: braked at 5-8 m/s2 the closest approach is 2.6-3.8 m (it was 0.1-1.1 m before these
  three); braked harder than the patrol car itself can (10 m/s2 against 0.9 g of grip) it touched. The
  safety net (3 m kept) brakes harder only when the planned share is no longer enough
  (before: any closing that needed more than 1 m/s2, which made it brake gently from far back).
- **Keeping up** (Greyson, 2026-12-10: in the same car as the cop "and then just accelerate. The cop always
  falls super far behind"). Simulated against the same car with the pedal on the floor, before: the unit lost
  2 m/s all the way (never above 93% throttle), was 1.5 m/s down within the first second, and stopped at
  60 m/s. Now: the suspect's speeding up is fed forward like its braking (in line behind it only), traction
  control leaves alone the first 1 m/s or 8% of driven-wheel slip on a straight (less on a slippery road,
  none in a corner), `drivers.raceMaxSpeed` is 80 m/s. On its tracks beside the map's road (his highway
  lane): the corridor ends ahead of a moving suspect, so the unit may arrive there at the suspect's speed
  (a standstill there capped it near 40 m/s), and it stays on unbroken tracks up to 400 m behind (at 45 m it
  was sent across to the map's road and braked to walking pace). Simulated from 54 to 155 mph: 13-19 m
  behind at the end, which is the gap it keeps at that speed (before: 95 m on the road, 135-700 m beside it).
  And the reason the race driver so often had no road at all: the game stores each road link on one side
  only and our road index read that as the whole graph (see `PROGRESS.md`, 2026-12-11), so in one direction
  of every road the unit behind the suspect got "noRoute" and the game's AI or the tracks instead.
  A unit that drops back logs why: "unit N dropping back: ... driving: ..." (`pog_chase_racing.pace`).
  Not run in game; the size of `lastSlip` under full throttle in game is unknown.
- **Swerve** (Greyson: "a bit farther so it can swerve if i brake check"): when keeping its distance would
  take more than all of its braking, the suspect is braking, travelling along the line (within 20 degrees:
  slowing to turn off or round a hairpin is no brake check) and the unit is above 6 m/s, it goes round the
  suspect: 0.8 m between the cars' sides, on a side with room inside the corridor for the next 1.5 s and no
  other car from 6 m behind the suspect to 2 s ahead (`meta.obstacles`); with both sides open the side it is
  already on, else the roomier, else the right. Until it is past the suspect's rear corner the tyres are for
  steering first (0.8 of the grip), then it holds the suspect's speed beside it (it stops where the suspect
  stops) and drops back in line once the suspect drives on. Never on a clock: getting back in line beside the
  suspect would be steering into it. No side free: it brakes as before. Braking for the suspect in a bend
  keeps a margin (0.85 of the grip circle). Simulated, 288 straight runs (15-40 m/s, braked at 6-12 m/s2,
  suspect in and beside its line): no contact, 0.35 m or more between the cars up to 11 m/s2, 0.18 m at
  12 m/s2, never off the road; bends of 150 and 300 m radius: 1.35 m or more. Not run in game.
- **Grip**: `obj:getStaticFrictionCoef()` x `aggression` share x a learned scale that drops when the car slides,
  the wheels slip under braking (`wheels.wheels[i].lastSlip`) or it runs wide, and recovers slowly.
- **Inputs** go out with `FILTER_AI` like the game's own AI (steering only rate-limited, pedals as sent), not
  `FILTER_PAD` (pad smoothing and the player's steering assists). `configure {raceInputs = "pad"}` switches back.
- **Gives up** (abort, mode `stop`, GE falls back to the game's AI): `offLine` (far outside the corridor),
  `stuck`. A corridor that stops arriving is driven to its end, where the car stands still (`stale`).
- Telemetry adds `raceState`, `gap`, `remaining` (m of corridor left), `grip`, `gripScale`, `corridorSeq`,
  `badCorridors`. Setting `drivers.raceMaxSpeed` (80 m/s; 60 until 2026-12-11).

## GE ↔ vehicle protocol

- GE → car: `pog_adapter.callVehicleExtension(id, "pog_driver", fn, arg)` with literal tables:
  - `configure {unitId, cfgSeq, length, width, front, maxSpeed, followGap, lateralGap}`
  - `command {mode, gap, side, along, speedCap, cmdSeq}`
  - `setTarget {seq, t, rearX, rearY, frontX, frontY, fx, fy, vx, vy, length, width, yawRate}`, at `drivers.poseHz`
  - `release()`
- Car → GE at 5 Hz: `pog_police_drivers.onTelemetry(vehId, {...})` with mode, acknowledged sequence numbers,
  gap and lateral errors, speed, pedals, loop rate, compute time, probe state, abort state and error counters.
  It is built only from numbers, booleans and identifier strings.
- Events: `drivers.modeChanged {vehId, mode}` and `drivers.aborted {vehId, reason}`. The driver attaches
  automatically on `pool.materialized` and detaches on `pool.dematerialized`.
- `pogStatus().units[vehId]` = `{mode, reportedMode, targetId, gapError, lateralError, speed, loopHz, steerSign,
  telemetryAge, aborted, abortReason, skippedPoses, lastError}` (the debug overlay reads these).

## API assumptions

| Call | Expectation | Source | Status |
|---|---|---|---|
| `extensions.load` in the vehicle VM, `updateGFX` hook | loads, ~130 Hz | M0 driver spike | verified |
| `obj:getPosition/getDirectionVector/getVelocity/getID` | own pose | M0 | verified |
| `input.event(name, v, FILTER_PAD)` | steering/throttle/brake/parkingbrake | M0 | verified |
| `obj:queueGameEngineLua` | telemetry to GE | M0 | verified |
| `ai.setMode("disabled")` | AI off | M0 | verified |
| `ai.setMode("traffic")`, `ai.setSpeedMode("limit")`, `ai.setSpeed` | vanilla traffic driving | atlas 0.40.5 vehicle/ai | unverified |
| `onReset` vehicle hook | called on reset | atlas 0.40.5 hooks | unverified |
| `be:getObjectOOBBCenterXYZ`, `be:getObjectOOBBHalfExtentsXYZ` (adapter `liveBox`) | live box of the target; axis order assumed | atlas 0.40.5 cpp.md (centre present in M0) | unverified |
| `input.event(name, v, FILTER_AI, nil, nil, nil, "ai")`-style inputs from our driver | steering rate-capped only, pedals as sent | game `ai.lua:437`, `input.lua` | unverified |
| `obj:getStaticFrictionCoef()` | tyre/ground friction estimate | game `ai.lua:5208` | unverified |
| `wheels.wheels[i].lastSlip / downForceRaw / isPropulsed`, `sensors.gz` | wheel slip, load, airborne | game `ai.lua:538-565` | unverified |
| `electrics.values.steering_input` | steering echo (diagnostic only) | atlas | unverified |

## How to test in game (for the run sheet)

Mod on, in a level, traffic off, standing on a long straight road. In the GE console:

```lua
local p = pog_adapter.playerVehicleId(); local pos = pog_adapter.position(p); local d = pog_adapter.direction(p)
pog_police_pool.materialize({x = pos.x - d.x * 25, y = pos.y - d.y * 25, z = pos.z}, d, 0)
-- a moment later:
cop = pog_police_pool.pogStatus().slots[1].vehId
pog_police_drivers.command(cop, {mode = "follow", targetId = p, gap = 12})
-- drive at 30-50 mph; then try:
pog_police_drivers.command(cop, {mode = "holdBeside", targetId = p, side = "left"})
pog_police_drivers.command(cop, {mode = "matchSpeed", targetId = p})
pog_police_drivers.command(cop, {mode = "stop"})
pog_police_drivers.command(cop, {mode = "aiTraffic"})
pog_core_main.dumpStatus()  -- writes settings/pog/status.json, including driver telemetry
```

Turn on the debug overlay to see each car's mode and its gap and lateral errors live.

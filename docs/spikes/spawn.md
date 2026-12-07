# Spike: `spawn`

## The question

Can we bring a police car into the world **out of the player's view, already moving
along the road, without a visible frame hitch**, and stop vanilla traffic and police
from taking it over or starting their own pursuit?

### Why it matters

Most police units in the design are "virtual" records that move on the road graph.
A unit becomes a real car only when it gets close to the player, and only where the
player cannot see it appear. That hand-over happens many times in every pursuit. If it
causes a stutter, the pursuit feels broken. If vanilla police grab our cars or start
pursuits of their own, our perception rules mean nothing. The answers decide:

- whether we spawn cars cold (when needed), or keep a **pool** of parked cars and
  bring them in, and which way of parking and revealing is cheapest;
- how far away and how far outside the view cone the hand-over must happen;
- whether a spawned car can be given road speed right away, or needs a few seconds
  of AI driving (so it must appear further away);
- which switches keep vanilla police quiet, and whether they can be restored cleanly.

## How to run it (for Greyson)

Run it twice: once with traffic off, once with traffic on.

1. Install the mod zip as described in the main README.
2. Start BeamNG.drive, choose **Freeroam**, load **West Coast USA**, and pick any
   ordinary car (not a police car).
3. Drive to a town street with buildings around, for example the streets around the
   gas station in the middle of the town. Stop on the road and leave the car still.
   Use the normal chase camera (press `C` until you see your car from behind).
4. **First run, traffic off.** Make sure traffic is off (the default after loading a
   map; if you turned it on, turn it off in the Traffic menu).
5. Open the Lua console with the `~` key. Check that the drop-down at the top says
   **GE**, not a vehicle.
6. Type this and press Enter:

   ```lua
   pog_spike_runner.run("spawn", {traffic = false})
   ```

7. Do not touch the mouse, keyboard or camera for about **2 minutes**. You will hear
   sirens for a second at a time; the police cars are behind buildings, out of your
   view, so you should not see them appear. If you do see a car pop up, note roughly
   when and where.
8. Wait for the console line
   `spike 'spawn' done: ... Result: settings/pog/spike_results/spawn.json`.
9. Rename that file to `spawn_traffic_off.json` (so the second run does not
   overwrite it). It is in `<user folder>/settings/pog/spike_results/`.
10. **Second run, traffic on.** Turn traffic on in the game's Traffic menu (default
    settings, police included) and wait until the traffic cars have appeared. Stay in
    the same place.
11. In the console, type and press Enter:

    ```lua
    pog_spike_runner.run("spawn", {traffic = true})
    ```

12. Again do not touch anything for about 2 minutes, then rename the result to
    `spawn_traffic_on.json`.
13. Send both JSON files and `<user folder>/beamng.log`.

If something goes wrong, `pog_spike_runner.abort()` stops the spike; it still deletes
its cars and restores every setting it changed.

### Optional parameters

All are optional; the defaults are what we want from the first runs.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `traffic` | not set | What you expect the traffic state to be. The spike checks it matches. |
| `spawns` | 3 | Number of cold spawns to measure. |
| `frames` | 60 | Frames recorded before and after each measured action. |
| `minDist`, `maxDist`, `targetDist` | 150, 400, 250 | Spawn distance window from the player, metres. |
| `roadSpeed` | 20 | Initial speed to give, m/s (72 km/h). |
| `motionSeconds` | 10 | How long each cold-spawned car's speed is tracked. |
| `poolTrials` | 3 | Trials per cheaper path. |
| `config` | auto | Force a vehicle, for example `"fullsize/police"`. |
| `skipPool` | false | Skip the cheaper-path step. |
| `loadPursuit` | true | Load the v0.40 pursuit helper briefly to list its functions. |

## What it does, step by step

| Step | What happens | Main records |
| --- | --- | --- |
| snapshot | Records the vanilla state it may touch: traffic state and count, police vars, `gameplay_police.enabled`, the player's pursuit mode and `ignorePursuit` flag. Taken first because loading the pursuit helper resets police vars. | `vanillaBefore`, `runLabel` |
| probe | Which engine APIs exist; the function lists of `gameplay_traffic`, `gameplay_police`, `gameplay_traffic_trafficUtils`, `core_vehicleActivePooling` and the v0.40 pursuit helper (`gameplay_pursuit_pursuit`, loaded for the run, then unloaded). | `apis`, `apisMissing`, `moduleFunctions`, `pursuitFiles`, `policeVarsAroundPursuitLoad` |
| configs | Lists every vehicle config with `core_vehicles.getConfigList()` and picks out police ones (tagged *Config Type = Police*, or a police word in the name). Also asks vanilla's own `createPoliceGroup(5)`. Picks stock `fullsize/police` if it is there. | `policeConfigs`, `vanillaPoliceGroup`, `spawnConfig`, `getConfigListMs` |
| vanilla | (A) Control: forces a vanilla pursuit of the player for one call, then ends it, to show the switch below has something to block (traffic on only). (B) Sets `ignorePursuit` on the player's traffic entry and tries to force a pursuit again. (C) Sets police `strictness` to 0. (D) Sets `gameplay_police.enabled = false`. B, C and D stay on for the rest of the run; a 1 s poll records the highest pursuit mode the player gets. | `vanillaInterference`, `maxPlayerPursuitModeDuringRun` |
| points | Walks the whole road graph (1500 nodes per frame) for two-way road nodes 150-400 m away and outside the camera's view cone plus 10°, scores them (near 250 m, far behind the camera), casts two static rays (bumper and roof height) from the camera to the best 16, and keeps spread-out points that are hidden. | `spawnPointSearch` |
| cold | For each of 3 points: 60 frames, spawn the police car (in the right lane, facing toward the player), 60 frames. Then gives it motion: spawns 1 and 3 get 20 m/s from GE along the road plus AI driving; spawn 2 gets AI driving only (baseline). Tracks speed for 10 s. Checks vanilla did not adopt the car. Turns light bar and siren on (state 2), reads it back, then lights only, then off. | `coldSpawns`, `coldSpawnSummary` |
| pool | Deletes the cold cars (the first deletion is measured), spawns one spare car, then measures three cheaper ways to bring it in, 3 times each: **activate** (parked with `setActive(0)`, then teleport and `setActive(1)`), **unhide** (parked with `setHidden(true)`, physics still running, then teleport and `setHidden(false)`), **teleport** (already active, just moved with `setPosRot`). Then checks a `core_vehicleActivePooling` pool tracks `setActive`. | `deleteVehicle`, `spareSpawn`, `cheaperPaths`, `cheaperPathSummary`, `vehicleActivePooling` |
| cleanup | Deletes every car it spawned, deletes the pool, unloads what it loaded, restores `ignorePursuit`, strictness, the police vars and `gameplay_police.enabled`, and checks the state matches the snapshot. | `vanillaAfter`, checks |

A "frame spike" is the worst frame in the 60 after the action minus the median frame
in the 60 before. Frame times are real (wall-clock) time.

## How to read the result

| Check | Pass means | If it fails |
| --- | --- | --- |
| `police configs discovered` | We can find police cars without a hard-coded list. | We ship our own list of police configs. |
| `out-of-view spawn points found` / `hidden by static raycast` | The view-cone plus raycast method finds hidden road points at 150-400 m. | Look at `spawnPointSearch.counts`: few nodes in range means a bigger window; rays never blocked means static rays miss buildings and we need another visibility test. |
| `cold spawn hitch within 33 ms` | A cold spawn costs at most about two 60 fps frames. | Cold spawns are visible as stutter: we need a pool. |
| `cheaper path 'X' hitch within 33 ms` and `no worse than a cold spawn` | Path X is a usable way to bring a pooled car in. | Compare `cheaperPathSummary`: the cheapest passing path becomes the design. If all fail, units must appear further away and less often. |
| `initial velocity applied (geVelocity)` | GE can give a just-spawned car road speed at once. | Units must spawn further away and accelerate by AI (see `timeToRoadSpeed` of the aiOnly spawn). |
| `cold spawn N reaches 80% of road speed` | The car is up to speed; `motion.timeToRoadSpeed` says how fast. | The car stalls or crashes after the velocity kick; see `motion.trace`, `finalDistanceToRoad`, `lights.damage`. |
| `cold spawn N not claimed by vanilla traffic/police` | Vanilla traffic left our car alone. | Vanilla adopts spawned cars: we must remove them from traffic or tag them differently. |
| `ignorePursuit flag blocks a forced vanilla pursuit` (traffic on) | The per-vehicle flag stops vanilla pursuing the player. | Rely on `gameplay_police.enabled = false`. |
| `gameplay_police.enabled can be switched off` | The documented master switch exists. | We need the heavier approach (patching or unloading `gameplay_police`). |
| `light bar and siren on` | `electrics.set_lightbar_signal(2)` works on the spawned car. | Look at `lights.electricsMode2` for the real keys. |
| `core_vehicleActivePooling tracks setActive` | Vanilla pools can manage our parked cars. | We write our own pool bookkeeping. |
| `vanilla traffic/police settings restored`, `all spawned vehicles deleted` | Cleanup worked. | Tell us; the game may need a restart. |

What would change the design:

- **Cold spawn over 33 ms, a cheaper path under it**: keep 2-4 pre-spawned, parked
  police cars per pursuit and reveal them; never spawn during the chase.
- **All paths over 33 ms**: hand-overs only at 400 m+ and during moments the camera is
  busy, and fewer real cars at once.
- **Velocity kick does not work**: spawn further away, give the AI a few seconds, and
  hide the car longer.
- **`ignorePursuit` and `enabled` both fail with traffic on**: we must keep vanilla
  police out of traffic entirely (our own traffic police provider) in M1.

## API assumptions

Atlas = [beamng-lua-atlas, 0.40.5](https://github.com/Tim0219800/beamng-lua-atlas/tree/main/doc/0.40.5),
a scan of the 0.40.5 game Lua and C++ bindings. Everything below is still probed under
`pcall` in game.

| Call | What we expect | Source | Confidence |
| --- | --- | --- | --- |
| `core_vehicles.getConfigList()` | `{configs, filters, displayInfo}`; entries with `model_key`, `key`, `Name`, `aggregates`, info fields like `"Config Type"` | Atlas [core/vehicles.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/core/vehicles.md); entry fields from RLS Career Overhaul (v0.40 mod) | high (shape); medium (entry fields, recorded) |
| `core_vehicles.spawnNewVehicle(model, {config, pos, rot, autoEnterVehicle = false})` | returns the vehicle object; `false` at the vehicle limit, `nil` on failure; `rot` is the visual rotation (spawn turns it 180° itself) | Atlas core/vehicles.md, [spawn.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/spawn.md) | high |
| `gameplay_traffic_trafficUtils.createPoliceGroup(amount, allMods)` | list of police model/config entries (entry shape unknown, recorded) | Atlas [traffic/trafficUtils.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/gameplay/traffic/trafficUtils.md) | medium |
| `map.getMap().nodes[id] = {pos, radius, links}`; an edge may be stored on one node only; edge `drivability`, `oneWay` | road graph | Atlas [map.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/map.md) (via the `world` spike) | high |
| `map.findClosestRoad(pos)` | `node1, node2, distance` | Atlas map.md | high |
| `core_camera.getPosition()`, `getForward()`, `getFovDeg()` | vec3, vec3, vertical FOV in degrees | Atlas [core/camera.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/core/camera.md) | high (vertical vs horizontal FOV: medium; the cone assumes a 2.4 aspect to be safe) |
| `castRayStatic(origin, unitDir, maxDist)` | hit distance, `>= maxDist` when clear; static geometry only | Atlas traffic/vehicle.md; [unofficial docs](https://github.com/Rc-Cookie/Unofficial-BeamNG.drive-Lua-Documentation/blob/main/meta/extensions/globals/raycast.meta.lua) | high (signature); medium (that it hits buildings) |
| `quatFromDir(dir, up)` | quaternion facing `dir` | Atlas spawn.md example | high (exists); medium (axis convention; corrected at run time from the measured heading) |
| `be:getPlayerVehicle(0)`, `getObjectByID(id)`, `be:getObjectActive(id)` | player car, vehicle by id, active flag | Atlas [ge_utils.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/ge_utils.md), [cpp.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/cpp.md) | high |
| `veh:getID()`, `getPosition()`, `getDirectionVector()`, `getVelocity()`, `delete()` | as named | Atlas cpp.md (`BeamNGVehicle`) | high |
| `veh:setPosRot(x, y, z, qx, qy, qz, qw)`, fallback `veh:setPositionRotation(...)` | raw object pose; vehicles point along -y, so the raw rotation is the heading turned 180° | Atlas cpp.md (both listed on `BeamNGVehicle`); -y note from spawn.md | high (exist); medium (argument order and that it moves the physics body) |
| `spawn.safeTeleport(veh, pos, rot, checkOnlyStatics, visibilityPoint, removeTraffic)` | last-resort teleport; returns nothing; we pass statics only and no traffic removal | Atlas spawn.md | high |
| `veh:setActive(0/1)`, `veh:setHidden(bool)`, `veh:isHidden()` | park without physics and drawing / hide drawing only | Atlas cpp.md, core/vehicleActivePooling.md | high (exist); medium (`setHidden` leaves physics running) |
| `veh:getRefNodeId()`, `veh:applyClusterVelocityScaleAdd(node, scale, vx, vy, vz)` | with scale 0, sets the car's velocity | Atlas cpp.md (methods exist on GE `BeamNGVehicle`; not on the vehicle-side `obj`) | high (exist); **low** (scale 0 meaning "replace"; inferred from the name and mod use) |
| `veh:setDynDataFieldbyName("ignoreTraffic", 0, "true")` | hint for vanilla AI to ignore the car | Atlas cpp.md (method exists); field name from mod code | high (method); **low** (that anything reads the field) |
| `veh:queueLuaCommand(str)` / vehicle `obj:queueGameEngineLua(str)` | run Lua in the other VM | Atlas cpp.md | high |
| `core_vehicleActivePooling.createPool({name, maxActiveAmount})`, `pool:insertVeh(id)`, `pool.allVehs[id]` (1/0), `pool:deletePool(keepVehicles)`, module `deletePool(id)` | pool tracks active state through `onVehicleActiveChanged` | Atlas [core/vehicleActivePooling.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/core/vehicleActivePooling.md) | high |
| `gameplay_traffic.getState()`, `getTrafficData()`, `getNumOfTraffic()`, `getTrafficVars()` | `'off'/'spawning'/'loading'/'on'`; id -> traffic vehicle (includes the player); count; vars by reference | Atlas [gameplay/traffic.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/gameplay/traffic.md) | high |
| `gameplay_police.setPursuitMode(mode, targetId)`; no effect when the target has `ignorePursuit` | start/stop a vanilla pursuit | Atlas [gameplay/police.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/gameplay/police.md) | high |
| `gameplay_police.getPursuitData(id).mode` | -1..3 | Atlas gameplay/police.md | high |
| `gameplay_police.getPoliceVars()` / `setPursuitVars(table)` | vars by reference / merge | Atlas gameplay/police.md | high |
| police `strictness = 0` stops offence detection | quieter vanilla police | RLS Career Overhaul fork of police code | **low** |
| `gameplay_police.enabled = false` | the module's update does nothing | Atlas gameplay/police.md notes | medium |
| `gameplay_police.getPoliceVehicles()` (alias `getPolice()`) | id -> police traffic vehicle | Atlas gameplay/police.md | high |
| `gameplay_pursuit_pursuit` (file `lua/ge/extensions/gameplay/pursuit/pursuit.lua`), `getManager()`; `reset()` on load resets police vars | v0.40 pursuit helper | Atlas [gameplay/pursuit/pursuit.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/gameplay/pursuit/pursuit.md) | high |
| `FS:fileExists(path)` | bool | Atlas cpp.md | high |
| `map.objects[id].states.lightbar` | light bar state seen from GE | guess, read only as a second source | **low** |
| vehicle `electrics.set_lightbar_signal(state)`, `electrics.values.lightbar` | 0 off, 1 lights, 2 lights + siren (mod 2 without a siren sound) | Atlas [vehicle/electrics.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/vehicle/electrics.md) | high |
| vehicle `ai.setMode("traffic")`, `ai.setSpeedMode("limit")`, `ai.setSpeed(mps)`, `ai.driveInLane("on")` | AI drives in lane at up to the given speed | Atlas [vehicle/ai.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/vehicle/ai.md) | high |
| vehicle `beamstate.damage` | damage number | common in mods | medium |

## Known risks and open questions

- **Rotation convention.** Spawn and teleport rotations may come out reversed. The
  spike measures each car's facing after it appears, flips the convention for later
  cars if needed, and records `headingAgreement`. The first car may face the wrong
  way; that is a finding, not a failure.
- **Velocity kick.** `applyClusterVelocityScaleAdd` with scale 0 is our best reading of
  how mods set velocity. If it adds instead of replacing, the car simply goes 20 m/s
  faster than it was (it starts still), so the result is the same for this spike.
- **The control test briefly starts a vanilla pursuit** of the player (traffic on only)
  and ends it in the same frame. A "pursuit ended" message may flash.
- **Raycasts from the camera only.** A point hidden from the camera can still be
  visible from a mirror or after a quick camera turn. The 10° margin and the
  behind-the-camera preference reduce this; the design will re-check visibility
  just before revealing a car.
- **Moving the player or camera during the run** makes the chosen points stale; the
  steps tell Greyson to keep still.
- **Traffic on with police**: vanilla police cars may drive past our cars or crash
  into them; the records show this only indirectly (speed traces, damage).
- **Not measured yet**: the cost of spawning several cars in one frame, and spawns on
  a slower PC. Both can be added if the first numbers are borderline.
- Vanilla has its own spawn point helpers (`trafficUtils.findSafeSpawnPoint`,
  `finalizeSpawnPoint` with lane snapping). The spike does not use them, so the view
  logic is ours and tested, but they may be worth reusing for lane placement in M1.

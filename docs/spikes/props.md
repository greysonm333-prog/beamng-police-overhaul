# Spike `props`: spawning and operating spike strips

## The question

Can our game-engine (GE) Lua spawn the vanilla spike strips that BeamNG added in v0.37,
place them across a lane at a chosen point and heading, deploy and retract them remotely,
and delete them again?

v0.37 added four strip families
([patch notes](https://beamng.com/game/news/patch/beamng-drive-v0-37)):

| Family | What it is |
| --- | --- |
| Flex | Scissor strip, 4 m (one lane) or 8 m (two lanes) |
| Flex-R | Flex in a box, extends automatically when a car approaches, or manually, depending on its control mode; a dual version exists |
| Edge | Small plastic case with 40 or 90 cm of spikes; also chained packs for throwing |
| Edge-R | Suitcase launcher that fires 4 m of Edge strip automatically after arming, or manually, then retracts |

The patch notes say strips puncture tires and that punctures "slowly drain the tire of air".
They do not say how a strip is operated from code. That is what this spike finds out.

**Why it matters.** The design has police roadblocks and spike-strip deployments ahead of
a fleeing player. If we can spawn and arm vanilla strips from Lua, we reuse BeamNG's own
models and tire-puncture physics. If we cannot, we must build our own strip prop, or fake
punctures in vehicle Lua, which costs a milestone of work and looks worse.

## How to run it (for Greyson)

1. Install the mod zip as described in the main README.
2. Start BeamNG, choose **Freeroam**, and load **West Coast USA**.
3. Pick any ordinary car (the default is fine).
4. Turn traffic **off** (Traffic menu, or leave it off if you never turned it on). Parked
   and moving AI cars can get in the way of the strips and the test car.
5. Drive to a long, straight, quiet two-lane road with at least 120 m of straight road
   ahead and no junction in the first 60 m (a straight stretch of highway works well).
   Stop in the **right-hand lane**, pointing along the road. Put the car in park or hold
   the brake.
6. Open the Lua console with the `~` key and make sure the drop-down says **GE**.
7. First run (strips only, about 5 to 7 minutes):

   ```lua
   pog_spike_runner.run("props")
   ```

   Strips will appear about 40 m ahead of you, one at a time, open and close, and
   disappear. Do not drive during the run.
8. Second run (adds a car driving over an armed strip, about 2 more minutes):

   ```lua
   pog_spike_runner.run("props", { driveOver = true })
   ```

   An AI pickup appears about 15 m ahead of you and drives over a strip. It is deleted at
   the end.
9. When the console prints `spike 'props' done: ...`, send back
   `<user folder>/settings/pog/spike_results/props.json` and `<user folder>/beamng.log`.
   The second run overwrites the first file, so copy it away between runs.

Optional parameters (put them inside the `{ }`, separated by commas):

| Parameter | Meaning | Default |
| --- | --- | --- |
| `only = "flex"` | Test only configurations whose name contains this text | all |
| `maxStrips = 4` | Test at most this many configurations | 12 |
| `maxCandidates = 6` | Deploy/retract guesses tried per strip | 4 |
| `lookahead = 60` | Metres ahead of you to place strips (at least 22 for `driveOver`) | 40 |
| `laneFraction = -0.5` | Sideways offset as a fraction of the road half-width; 0.5 = right lane, -0.5 = left lane, 0 = centre line | 0.5 |
| `driveOver = true` | Add the AI drive-over test | off |
| `driveOverConfig = "flex_4"` | Which strip the car drives over (name filter) | the first strip whose deploy action worked |
| `carModel = "etk800"` | Model of the drive-over car | `pickup` |

If something goes wrong mid-run, `pog_spike_runner.abort()` stops the spike and deletes
everything it spawned.

## What it does and measures

1. **API census.** Records which engine functions exist (`apiCensus`) and finds your car.
2. **Discovery.** Finds strip models at runtime, never by hard-coded name:
   - the vehicle catalogue (`core_vehicles.getModelList`), keeping models whose key or
     display name contains `spike` or `stinger`;
   - the file system (`FS:findFiles` on `/vehicles/` for `*spike*`, two depth settings);
   - each model's `.pc` configuration files and `core_vehicles.getModel(model).configs`;
   - each model's input-action JSON files (BeamNG binds vehicle-specific controls there),
     with their action code copied into the result;
   - any `*spike*` Lua files under `/lua/`.
   Recorded in `discovery` and `stripsToTest`, with the time each lookup took.
3. **Placement.** Finds the road under you (`map.findClosestRoad`), walks the road graph
   40 m forward, taking the straightest branch at junctions, and offsets into the lane.
   If that fails it falls back to "40 m straight ahead of the car" and says why
   (`placement.source`, `placement.fallbackReason`).
4. **Per strip configuration:**
   - spawns it 0.3 m above the road point, facing along the road, and records how long
     `spawnNewVehicle` blocked the frame (`spawnMs`);
   - waits 2.5 s, loads a small vehicle-side probe (`pog_spike_propsProbe`) into the strip
     and measures the round-trip latency of a ping (`probeLatencyS`);
   - snapshots the strip: electrics values, controllers and their functions, and the node
     cloud (extent and up to 120 node positions);
   - measures placement error (horizontal, vertical, along and across the road) and the
     angle between the strip's long axis and the road. If the strip lies along the road
     instead of across it, it deletes it and respawns it turned 90 degrees, and records
     both attempts (`orientation`, `yawOffsetDeg`). This tells us the model's axis
     convention;
   - takes a no-action baseline to learn which values change by themselves (`noiseKeys`);
   - builds a list of deploy/retract **candidates** from what it found, in this order:
     input actions (what the game binds to keys), controller functions with names such as
     deploy/extend/arm/launch/toggle and retract/disarm/close/stow, and electrics values
     with spike-related names. Each candidate is tried: deploy, wait 3 s, snapshot,
     retract, wait 3 s, snapshot. A candidate "changes state" if the node cloud changes
     size by more than 0.25 m or electrics values change (noise removed). Every attempt
     is recorded under `attempts`;
   - deletes the strip and checks it is gone.
5. **Drive-over** (only with `driveOver = true`): spawns the chosen strip again, deploys
   it with the action that worked, spawns an AI car 25 m before it in the same lane,
   reads its tires, sends it along the road graph over the strip at about 47 km/h
   (falls back to AI traffic mode if it does not move), and reads the tires 2 s and 14 s
   after crossing (punctures drain slowly). Tire fields come from the car's wheel list
   (any field whose name mentions pressure, deflated, puncture, leak, burst, broken or
   flat); all field names are recorded so we can see what is available.
6. **Cleanup.** Deletes every strip and car it spawned and, if a spawn moved you into
   another vehicle, puts you back in yours.

### Reading the result

Each check in `props.json` passes or fails. The important ones:

| Check | Pass means | If it fails |
| --- | --- | --- |
| `spike strip models found` | Strips are discoverable at runtime | Look at `discovery.fsAttempts`; names may differ from our patterns |
| `<strip>: spawned` | `spawnNewVehicle` can spawn the strip from GE | Strips may not be spawnable as vehicles; we would need another spawn route |
| `<strip>: placed on target` | Strip landed within 1.5 m of the chosen point | Check `errorAlong`/`errorAcross`; a constant offset is a reference-node offset we can correct |
| `<strip>: lies across the lane` | Long axis at least 75 degrees from the road | Also see `yawOffsetDeg`: 90 means "spawn it turned 90 degrees" |
| `<strip>: vehicle probe answered` | GE and the strip's vehicle Lua can talk | Remote operation from GE may be impossible this way |
| `<strip>: a deploy action changes state` | We found a way to deploy it from code | The key result. See `attempts` and `discovery.perModel.*.inputActions` |
| `<strip>: a retract action changes state` | We found a way to retract it | Retract may not exist for that type (for example a thrown Edge pack) |
| `<strip>: deleted` | `obj:delete()` removes it | Leftover props would pile up in a pursuit |
| `drive-over: tire state changed` | Driving over an armed strip changes tire fields we can read | We cannot detect punctures this way; see `tiresBefore.fieldNames` |

**What would change the design:**

- No deploy action found for Flex-R or Edge-R: police deploy only pre-armed (Flex/Edge)
  strips, or we write our own controller call once we read the action code recorded here.
- `spawnMs` above about 30 ms: strips must be spawned out of view, well ahead of time.
- Strips cannot be placed within about 1 m or across the lane: we write our own
  placement correction (the result shows the systematic error to correct for).
- Tire state not readable: our pursuit logic cannot react to a successful stinger, and we
  need another signal (wheel speed, damage, or our own puncture model).

## API assumptions

"Confidence" is how sure we are the call works as written in v0.40 before Greyson runs
the spike. Every call is guarded, so a wrong assumption shows up as a failed check.

| Call | What we expect | Source | Confidence |
| --- | --- | --- | --- |
| `core_vehicles.spawnNewVehicle(model, {config = "vehicles/<m>/<c>.pc", pos = vec3, rot = quat, autoEnterVehicle = false})` | Spawns a prop/vehicle and returns its object | [Forum: spawn props programmatically](https://beamng.com/threads/spawn-props-programmatically.88535/) (config path, pos, rot); `autoEnterVehicle` from memory of vanilla `core_vehicles` | high (spawn), medium (`autoEnterVehicle`) |
| `quatFromDir(vec3 dir, vec3 up)` | Rotation facing `dir`; fallback `quat(x, y, z, w)` from our own yaw maths | Vanilla mathlib, unverified here; the forum uses `quatFromAxisAngle` | medium; the spike measures the resulting heading |
| `obj:getID()`, `obj:getPosition()`, `obj:getDirectionVector()` | Object id, reference-node position, forward vector | [Forum: coordinate conventions](https://www.beamng.com/threads/what-are-the-coordinate-frame-conventions-for-vehicle-camera-vec3-api.108584/), common in mods | high |
| `obj:delete()` | Removes the spawned object | Common SimObject method; forum alternatives `core_vehicles.removeCurrent/removeAll` | medium-high; the spike checks the id is gone |
| `getObjectByID(id)` / `be:getObjectByID(id)` | Object or nil after deletion | Common in mods | high |
| `getPlayerVehicle(0)` / `be:getPlayerVehicle(0)`, `be:enterVehicle(0, obj)` | Player car; re-seat the player | Common in mods | high / medium |
| `core_vehicles.getModelList()`, `core_vehicles.getModel(model).configs` | Catalogue of models; configs per model | Vanilla vehicle selector; exact shapes unverified, so we accept several shapes | medium |
| `FS:findFiles(path, pattern, depth, recursive, includeDirs)` | List of matching paths | Common in vanilla and mods; argument meaning unverified, two variants tried | medium |
| `jsonReadFile(path)` | Parsed input-action JSON | Shared global, already used by the runner | high |
| `map.findClosestRoad(pos)` -> `nameA, nameB, distance`; `map.getMap().nodes[name] = {pos, radius, links}` | Road under the player and the graph to walk | Vanilla `map.lua`; also probed by the `world` spike | high |
| `veh:queueLuaCommand(code)` / `obj:queueGameEngineLua(code)` | GE -> vehicle and vehicle -> GE Lua strings | Brief rule 8; BeamNGpy and mods use both | high |
| Vehicle extension loaded with `extensions.load("pog_spike_propsProbe")` becomes the global `pog_spike_propsProbe` | Lets GE call the probe by name | Same extension loader in both VMs (unverified for the vehicle VM) | medium; the ping check verifies it |
| `controller.getAllControllers()`, `controller.getControllerSafe(name)` / `getController(name)` | Controller instances and their functions | [Controller docs](https://documentation.beamng.com/modding/vehicle/vehicle_system/dynamic_runtime_systems/controller/) | medium |
| `electrics.values` | Table of vehicle signals | Long-standing vehicle Lua API | high |
| `v.data.nodes` and `obj:getNodePosition(cid)` | Node list; node position relative to the object, in world axes | Common in vehicle mods | medium |
| `wheels.wheelRotators[i]` (fallback `wheels.wheels`) with a deflation/pressure field such as `isTireDeflated` | Per-wheel tire state | Vanilla `wheels.lua`, from memory; we record all field names rather than assume one | low-medium |
| `ai.driveUsingPath{wpTargetList, driveInLane, avoidCars, routeSpeed, routeSpeedMode, aggression}` | AI drives through road-graph nodes at a set speed | [Docstring quoted on the BeamNG forum](https://www.beamng.com/goto/post?id=1774211) | medium |
| `ai.setMode("traffic")`, `ai.setSpeedMode("set")`, `ai.setSpeed(ms)`, `ai.setAvoidCars("off")`, `ai.setMode("stop")` | Fallback AI driving and stopping | Same forum thread (`setMode("stop")`); others from memory | medium (`setAvoidCars` low, called only if present) |
| How a strip is deployed (input action, controller function or electrics value) | Unknown; discovered at runtime | Patch notes describe auto/manual modes only | **unknown: this is what the spike measures** |

## Known risks and open questions

- **Remote operation may not be exposed as a function.** The strips may deploy through a
  physics trigger, a radial-menu action or a part/config choice (auto vs manual mode)
  that our candidate list does not cover. The result still records every input action's
  code, controller and electrics key, so a second, targeted run can try the right call.
- **Our candidate actions run real code on the strip.** They only call functions on the
  strip's own controllers or set its own electrics values, built from validated
  identifiers and literals. The worst case is a strip in an odd state, and it is deleted
  straight after.
- **Auto-mode strips (Flex-R, Edge-R)** may fire by themselves when the test car
  approaches; the drive-over result records whether we deployed it (`deploySpec`) or
  relied on its own mode.
- **Position error** is measured at the object's reference node, which may not be the
  strip's centre. A constant offset across runs is a model property we can correct for.
- **AI behaviour.** The AI may steer around the strip despite `avoidCars = "off"`, or not
  follow the node path. `minDistanceToStripM`, `aiMode` and the fallback fields show what
  happened. If the car never crosses, the tire check is inconclusive, not failed physics.
- **Spawn rotation convention** for vehicles versus props is unverified. The result
  records each strip's heading error and the test car's `carHeadingErrorDeg`; a value
  near 180 means we must flip the direction we pass to `quatFromDir`.
- **Runtime.** With twelve configurations the first run takes roughly 5 to 7 minutes,
  mostly waiting 3 s after each action so slow mechanisms finish moving. Use `only` or
  `maxStrips` to shorten it.
- **Open question for Greyson:** is there a road you would rather we standardise on for
  all spawning spikes, so results are comparable between runs?

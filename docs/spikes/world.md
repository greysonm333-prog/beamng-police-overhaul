# Spike `world`: road graph and line-of-sight cost

**Question.** Can Game Engine (GE) Lua read West Coast USA's road graph quickly enough
to move "virtual" police units along it, and can we afford line-of-sight (LOS)
raycasts for every nearby unit 10 times a second?

**Why it matters.** The design keeps most police units as virtual records that move on
the road graph and become real cars only near the player and out of view. Police only
act on what they perceive, so each nearby unit needs regular LOS checks to the player.
If reading or routing on the graph is slow, virtual units need caching or a coarser
graph. If raycasts are expensive, the perception system needs fewer rays, a lower rate
or a time-sliced budget. The camera reading decides how "out of the player's view" is
tested before a unit is spawned.

The spike is **read-only**: it spawns nothing and changes no settings. It takes about
15 seconds.

## What Greyson does

1. Install the mod zip and start BeamNG.drive (see the main README).
2. Choose **Freeroam**, load **West Coast USA**, and pick any ordinary car
   (for example the Gavril Grand Marshal).
3. If there are AI traffic cars around, turn **traffic off** in the game's traffic
   settings, so other cars do not get in the way of the vehicle test.
4. Drive to a **flat, straight street in the town centre**, among buildings (around
   the downtown blocks near the large intersections). Stop in the middle of the road.
   Buildings around you make the raycast numbers realistic.
5. Use the normal **chase (orbit) camera** behind the car. Do not use the free camera.
6. Make sure the game is **not paused** and the window has focus.
7. Open the Lua console with the `~` key and switch the context drop-down to **GE**.
8. Type this and press Enter:

   ```lua
   pog_spike_runner.run("world")
   ```

9. Do not touch anything for about 20 seconds. The game may stutter once or twice
   during the "route" phase; that is expected and is one of the measurements.
10. When the console prints `spike 'world' done: ...`, send back
    `<user folder>/settings/pog/spike_results/world.json` and `<user folder>/beamng.log`.

Optional: run it a second time on a country road outside town (fewer buildings) and
send that file too (rename the first one before running again, since it is overwritten).

Advanced parameters (not needed normally):
`pog_spike_runner.run("world", {simSeconds = 5, reps = 20})` sets the seconds per
workload simulation and the number of frames per raycast batch size.

## What it measures

| Phase | What it does | Main records |
| --- | --- | --- |
| environment | Which APIs exist, the player car, the timer used | `apis`, `player`, `timerSource` |
| camera | Camera position, forward, FOV, active camera; is the player inside the view cone? | `camera` |
| road read | `map.getMap()` call time; time to list every node id | `roadRead`, `mapTableShape` |
| road walk | Walks all nodes and links (2000 nodes per frame): counts, total length, which fields nodes and links have and their types, lane counts, one-way count, drivability, speed limits | `roadGraph`, `roadWalk` |
| closest road | `map.findClosestRoad` at the player, `map.findBestRoad`, then 100 timed calls at random spots within 300 m | `closestRoadAtPlayer`, `closestRoadBenchmark` |
| route | `map.getPath` between far-apart nodes (SW-NE corners, NW-SE corners, player to farthest corner), path length and time; `map.getPointToPointPath` once | `routeAttempts`, `pointToPointPath` |
| ray probe | Downward rays: do `castRayStatic` and `Engine.castRay` hit the ground? A ray across the player's car at body height (and a control ray above the roof): do rays see vehicles? Shape of `Engine.castRay` and legacy `be:castRay` results | `rayProbe` |
| ray origins | 200 "police eye" points 30 to 250 m around the player, snapped to the ground, 1.4 m up | `rayOrigins` |
| baseline | Frame times with no extra work (60 frames) | `baselineFrameMs` |
| ray bench | `castRayStatic` from those points to the player in batches of 10, 50 and 200 rays per frame, 20 frames each: time per batch and per ray, frame time after each batch, share of rays blocked | `rayBenchmark` |
| engine bench | The same with `Engine.castRay`, 20 rays per frame, for comparison | `engineRayBenchmark` |
| simulation | The real workload: 6 units, then 6 units + a helicopter (150 m up), each checking 3 rays (car centre, front, rear) at 10 Hz, staggered across frames, for 5 s each | `simulation_6units`, `simulation_6units_heli` |
| verdict | Frame budget model at 60 and 30 FPS from the measured per-ray cost (mean and p95) | `losBudgetModel`, checks |

Timing uses `os.clockhp` (high-resolution clock) when it exists, otherwise `os.clock`;
`timerSource` says which. Times are in milliseconds (`Ms`) or microseconds (`Us`).
Summaries give `count`, `mean`, `min`, `max`, `p50`, `p95`.

## Reading the result

Checks that must pass for the design to stand as written:

- `map.getMap() returns a table`, `road graph has nodes`, `road graph has links`.
- `findClosestRoad at player returns a road` (you are on a road).
- `route found between far-apart nodes`.
- `castRayStatic available`, `castRayStatic hits the ground under the player`.
- `camera position readable`, `camera forward readable`, `camera forward is a unit vector`.
- `6 units x 10 Hz LOS fits 1 ms per frame` and
  `6 units + helicopter x 10 Hz LOS fits 1 ms per frame`: the worst frame of the real
  workload simulation spent at most 1 ms on LOS rays. The 1 ms budget is a tentative
  number (about 6% of a 60 FPS frame); see open questions.

Records to look at:

- `rayProbe.staticSeesVehicles`: `true` if `castRayStatic` stopped at the player's car,
  `false` if it passed through, `"inconclusive"` if something else was hit (move to a
  flatter, emptier spot and rerun). The check `castRayStatic vehicle test conclusive`
  only says whether the test could decide.
- `rayBenchmark[3].perRayUs`: cost of one ray. Under about 20 µs means LOS is cheap.
- `rayBenchmark[*].frameMsAfterBatch` compared with `baselineFrameMs`: whether a
  200-ray frame is visible as a hitch.
- `routeAttempts[*].ms`: one cross-map route. Over about 20 ms means routes must be
  computed rarely (cached, or with `getPointToPointPathJob` in a coroutine).
- `roadWalk.totalMs` and `roadRead.collectIdsMs`: cost of a full graph pass.
- `roadGraph.edgeFields`: whether links carry `speedLimit`, `lanes`, `oneWay`,
  `drivability` on this map (virtual unit speeds depend on it).
- `camera.playerInViewCone` should be `true` with the chase camera.

### Results that would change the design

| Result | Consequence |
| --- | --- |
| `castRayStatic` sees vehicles (`staticSeesVehicles = true`) | Other cars can block police LOS for free; otherwise traffic never blocks LOS unless we add our own vehicle test. |
| `castRayStatic` misses buildings (`blockedRate` near 0 in town) | Static raycasts are useless for LOS; fall back to `Engine.castRay` or road-graph visibility. |
| Simulation worst frame over 1 ms | Fewer rays per check (1 instead of 3), lower rate for distant units, or a fixed per-frame ray budget. |
| Route over 20 ms | Cache routes per unit; use job (coroutine) routing; route on a coarser graph. |
| Links lack `speedLimit` | Virtual units need our own speed table by road type and radius. |
| Camera getters missing | "Out of view" must use another source (for example `getCameraPosition`) before spawning. |

## API assumptions

Main source: tim19Atlas, a reference generated from the Lua shipped with **0.40.5.0**
and an in-game scan of C++ bindings (unofficial). "High" means seen in shipped 0.40.5
Lua; "medium" means seen in the C++ scan or in older shipped Lua; "low" means guessed.

| Call | What we expect | Source | Confidence |
| --- | --- | --- | --- |
| `map.getMap()` | `{nodes = {[id] = {pos = vec3, radius, links = {[otherId] = edge}}}, nodeAliases, buildSerial}`; each edge stored on one node only | [atlas map.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/map.md), [vanilla map.lua mirror](https://github.com/wlkmanist/BeamNG_lua/blob/master/lua/ge/map.lua) | high |
| edge fields | `drivability`, `oneWay`, `lanes` (string of `+`/`-`), `speedLimit` (m/s), `inNode`, `outNode`, `type`, `hiddenInNavi`, `noMerge`, `gated` | atlas map.md; [map.json format](https://documentation.beamng.com/modding/levels/level_formats/map/) | high (recorded, not assumed) |
| `map.findClosestRoad(pos)` | returns `node1, node2, distance` or nil | atlas map.md | high |
| `map.findBestRoad(pos, dir)` | same returns, direction-aware | atlas map.md | high |
| `map.getPath(a, b)` | array of node ids, `{}` when no path | atlas map.md, vanilla graphpath.lua | high |
| `map.getPathLen(path)` | path length in m | atlas map.md | high |
| `map.getPointToPointPath(p1, p2)` | array of node ids between two positions | atlas map.md | high |
| `castRayStatic(origin, unitDir, maxDist)` | hit distance; `>= maxDist` when nothing is hit; static collision only | atlas [traffic vehicle.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/gameplay/traffic/vehicle.md) (`checkRayCast`), [unofficial docs](https://github.com/Rc-Cookie/Unofficial-BeamNG.drive-Lua-Documentation/blob/main/meta/extensions/globals/raycast.meta.lua) | high (signature); low (whether it hits vehicles; tested) |
| `Engine.castRay(from, to, includeTerrain, renderGeometry)` | table with `pt`, `norm` or nil; vanilla comments it "SLOW" | atlas [ge_utils.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/ge_utils.md), [cpp.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/cpp.md) | high |
| `be:castRay(from, to)` | legacy; listed in the 0.40.5 C++ scan, signature unknown; only probed under pcall | cpp.md; [forum, 2017](https://www.beamng.com/goto/post?id=711625) | low |
| `core_camera.getPosition()`, `getForward()`, `getFovDeg()`, `getQuat()`, `getActiveCamName(0)` | vec3 / vec3 / degrees / quat / string for the main view | atlas [camera.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/core/camera.md) | high |
| `getCameraPosition()`, `getCameraForward()` | deprecated wrappers of the above; fallback only | vanilla `lua/ge/server/commands.lua` | medium |
| `getPlayerVehicle(0)` | player vehicle object or nil; fallback `be:getPlayerVehicle(0)` | atlas ge_utils.md | high |
| `veh:getPosition()`, `veh:getID()`, `veh:getDirectionVector()` | vec3, number, vec3 | atlas cpp.md (`BeamNGVehicle`) | high |
| `be:getObjectOOBBCenterXYZ(id)` | bounding box centre as three numbers | atlas cpp.md; vanilla `render/playerTags.lua` | high |
| `os.clockhp()` | high-resolution seconds; fallback `os.clock()` | atlas [stepHandler.md](https://github.com/Tim0219800/beamng-lua-atlas/blob/main/doc/0.40.5/ge/extensions/util/stepHandler.md) | high |
| `vec3(x, y, z)` | vector constructor | used throughout vanilla GE Lua | high |

## Known risks and open questions

- **Vehicles and `castRayStatic`.** "Static" suggests terrain and static meshes only. A
  2017 forum post says GE raycasts do not see vehicles; the spike tests it on 0.40.
- **Buildings.** West Coast buildings should have static collision, but this is not
  verified per building. The blocked share in town versus the country is the evidence.
- **Ray length.** Rays here are up to about 250 m (and about 170 m from the helicopter).
  Cost may grow with length; if that matters, a future run can bin by distance.
- **Route hitch.** `map.getPath` runs Dijkstra over the whole map in one call, so the
  route phase can cause a short stutter. It is measured once per pair (at most 3).
- **Graph pass.** The node walk is split into 2000-node chunks; listing the node ids is
  one full pass in a single frame, and its cost is recorded.
- **Timer.** If `os.clockhp` is missing, `os.clock` is used, which may have coarser
  resolution. `timerSource` records which.
- **View cone.** The camera check treats the view as a circular cone of the FOV angle; a
  real frustum is wider horizontally. Good enough for a sanity check, not for gameplay.
- **Open question for Greyson:** is 1 ms per frame the right LOS budget, or should
  perception get more or less of the frame?
- **Open question:** 3 rays per check (centre, front, rear) is an assumption; the design
  may want more (for example, the roof) once we see the per-ray cost.

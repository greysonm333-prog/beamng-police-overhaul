# Bullet system (R&D, standalone)

Status: **unit-tested only, not run in game yet.** Run sheet: `docs/weapons/RUN_SHEET.md`.

A test bench for realistic gunfire against cars and the world. It is decoupled from the police systems: nothing
fires unless you press a key, use the POG Weapons app, or call the Lua API. Police integration comes later
(`fireFromVehicle` / `startTurret` are the hooks for it).

## Approach and why

Existing gun mods (Universal Machine Gun, Player Weapons and Guns) pre-load physical jbeam "bullet" nodes and
throw them at cars. That gives real deformation for free but costs a physics node per round, so they report lag
at a few hundred rounds, and small, fast nodes tunnel through thin panels. We use a different split:

1. **Flight in GE Lua.** Each round is a point with gravity and quadratic drag (RK2 sub-steps at 240 Hz).
   Cost: a few microseconds per round per frame. Caps: `weapons.maxBullets` (64) rounds in flight.
2. **World hits.** `castRayStatic` along each frame's segment, then `castRay` around the hit for the surface
   normal. Asphalt (normal up) vs concrete (walls) decides ricochet angle and the hole texture.
3. **Car broad phase.** Every car's oriented bounding box (`be:getObjectOOBBCenterXYZ` + half axes), cached once
   per frame. A round only costs anything when its segment enters a box (`weapons.vehicleMargin` padding).
4. **Car narrow phase in the car's own VM.** GE sends the ray to the car (`pog_ballistics`, loaded on demand).
   The VM tests it against the car's collision triangles (`v.data.triangles`, current node positions), in order,
   with a per-material penetration model, and replies with crossings, holes and the exit ray. GE flies the round
   on from the exit point, so one round can go through a door, the cabin and out the other side.
5. **Damage through vanilla paths, not big deformation.** Greyson chose "Realistic": holes, functional damage,
   tiny dents. A hit breaks the beam vanilla already uses for the consequence, so the game's own systems react:

| Hit | What we call | What the game then does |
|---|---|---|
| Tyre (rubber triangle) | slow leak: `obj:setGroupPressure` decays (tau 25 s per 9 mm hole); `instant`: `beamstate.deflateTire` | tyre goes flat |
| Side/rear glass | `beamstate.breakBreakGroup(group)` | glass shatters (vanilla effect) |
| Windshield | counts hits; breaks group after `weapons.windshieldHits` (6) | laminated glass holds, then breaks |
| Headlight / taillight | `breakBreakGroup` | light breaks and goes out |
| Fuel tank | `obj:breakBeam(storage.breakTriggerBeam)` | vanilla fuel leak |
| Radiator / oil pan / oil cooler | global `onBeamDeformed(cid, 1)` on the deform-group beam | coolant/oil loss, overheating |
| Engine block (sphere around `device.engineBlockNodes`) | `device:applyDeformGroupDamage(amount, "main")` | engine damage |
| Body panel | `obj:applyForceVectorTime(cid, impulse/dt, dt)` on the 3 triangle nodes, scaled by `weapons.dentScale` | tiny dent (0 = none, 1 = realistic, 50+ = cartoon) |

6. **Looks.** Bullet holes are dynamic decals (`Engine.Render.DynamicDecalMgr.addDecal`, the immediate-mode call
   `editor/vizHelper.lua` makes every frame). Car holes are anchored to their triangle's 3 nodes with barycentric
   weights, so they move and bend with the car. Four procedural textures (`mod/art/pog/decals`, regenerate with
   `tools/make_hole_decals.py`): metal (torn lip, chipped paint), plastic (stress ring), glass (spiderweb),
   concrete (crater + dust). Sparks/glass/plastic particles at the hit node, vanilla impact sounds, and for world
   hits a short-lived vanilla particle emitter (dust or sparks; experimental, switches itself off after 3
   failures).

## Files

| File | VM | What |
|---|---|---|
| `mod/lua/common/pog/ballistics.lua` | both | pure maths: vectors, drag + RK2 flight, ray/box, ray/triangle, penetration and ricochet model, spread, encode |
| `mod/lua/common/pog/ballistics_data.lua` | both | rounds, weapons, materials (tuning tables) |
| `mod/lua/common/pog/vehicle_hits.lua` | both | pure car hit model: build from jbeam data, trace a ray, decide effects |
| `mod/lua/vehicle/extensions/pog/ballistics.lua` | vehicle | glue: reads nodes, applies effects, tyre leaks, replies to GE |
| `mod/lua/ge/extensions/pog/weapons/main.lua` | GE | subsystem `pog_weapons_main`: firing, flight, world hits, car hand-off, drawing, UI, report |
| `mod/lua/ge/extensions/pog/weapons/holes.lua` | GE | bullet-hole store (caps per car / world) and placement maths |
| `mod/ui/modules/apps/PogWeapons/` | UI | POG Weapons app: Fire / Tune / Hits / Perf tabs |
| `mod/lua/ge/extensions/core/input/actions/pog_weapons.json` | GE | bindable actions (Options > Controls > Gameplay, "POG:") |

Shared modules in `lua/common` load with `require("pog/ballistics")` in both VMs (vehicle `main.lua` adds
`lua/common` to `package.path`, verified in the game files; GE inferred, the run sheet checks it).

## Lua API (GE console)

| Call | Does |
|---|---|
| `pog_weapons_main.fireFromCamera(weapon?)` | one shot along the camera view |
| `pog_weapons_main.fireAtMouse(weapon?)` | one shot from the camera at whatever is under the cursor |
| `pog_weapons_main.fire({origin, dir, weapon, shooterId, spreadDeg, speedScale})` | any shot |
| `pog_weapons_main.fireFromVehicle(shooterId, targetIdOrPoint, weapon?)` | from a car's roof edge (police hook) |
| `pog_weapons_main.startTurret(shooterId, targetId, seconds, weapon?)` / `stopTurret(id)` | car fires at a car at the weapon's rate |
| `pog_weapons_main.describeVehicle(vehId)` | hit model summary of a car (triangles by kind, components) |
| `pog_weapons_main.dumpReport()` | writes `settings/pog/weapons/report.json` (also automatic at level end if anything fired) |
| `pog_weapons_main.clearHoles()` / `clearStats()` | reset |

Weapons: `pistol` (9 mm), `pistol40`, `rifle` (5.56, auto), `shotgun` (00 buck, 9 pellets), `slug`,
`marksman` (.308), `heavy` (.50 BMG test). Events: `weapons.shot {shotId, weapon, shooterId, pellets}`,
`weapons.hit {kind = world|vehicle, vehId, weapon, crossings, effects, ...}`.

## Settings (`pog_core_config`, all in the app's Tune tab)

`weapons.weapon`, `applyDamage`, `dentScale` (1), `penetrationScale` (1, higher = thicker panels), `tireLeak`
(slow/instant), `tireLeakScale`, `windshieldHits` (6), `maxBullets` (64), `maxRange` (1500 m), `holes`,
`maxHolesPerCar` (48), `maxWorldHoles` (150), `holeDrawDistance` (70 m), `worldFx`, `tracers`, `debug`,
`debugTrails`, `vehicleMargin` (0.25 m).

## Performance design

- Nothing runs while nothing is in flight: the step task starts on the first shot and stops when the last round
  is spent; the draw task runs only while holes, tracers or the debug view need it.
- Car tracing only happens when a round's segment enters a car's box, and runs in that car's VM (its own thread
  budget, not GE's). The car's hit model is built once per car and after each reset (its cost shows as
  "model ms").
- Holes are culled by `holeDrawDistance` and capped per car and in the world (oldest go first).
- The Perf tab shows step ms, draw ms, VM trace ms, reply delay (frames), timeouts and failures, max and average.

## Known limits and open questions (need the in-game run)

- Every engine call is checked against the 0.40.6 game Lua or the 0.40.5 atlas, but **none ran in game yet**.
  Most uncertain: whether `DynamicDecalMgr` decals project onto car meshes (if not: fall back to small debug
  quads or a mesh decal), the GE `require("pog/...")` path, `veh:getNodeAbsPosition` for hole anchoring, the
  particle emitter datablock names, `applyForceVectorTime`'s third argument (assumed: seconds).
- Engine blocks have no collision triangles, so they are modelled as a sphere around the block nodes.
- Rounds hand off to a car and fly on after its reply (usually the next frame); at very high closing speeds the
  car's movement since the request is compensated by shifting the ray (`vehPos`).
- Interior parts (seats, occupants) have no triangles in most cars; rounds cross the cabin freely.

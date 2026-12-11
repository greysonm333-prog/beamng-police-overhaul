# Bullet system (R&D, standalone)

Status: **first in-game run 2026-12-07 found three bugs, fixed and unit-tested; not re-run in game yet.**
Run sheet: `docs/archive/run-sheets/weapons.md`.

## First in-game run (2026-12-07)

Tested in game: firing, GE flight, world hits by raycast (526 hits: concrete/asphalt, ricochets), world dust/spark
emitters, the report file, the POG Weapons app. Bugs found (all fixed, unit-tested):

1. **No car damage at all:** every car hit crashed in the vehicle VM (`attempt to call field 'rng'`). The shared
   modules lived at `lua/common/pog/`, and the extension loader requires extension `pog_ballistics` as
   `"pog/ballistics"`, so `require("pog/ballistics")` returned the extension itself. Moved to
   `lua/common/pog_lib/`; `tests/spec/module_paths_spec.lua` now fails on any such clash. GE never noticed
   (221 replies timed out silently): the car side now answers every failed hit with an error, logged in beamng.log.
2. **Draw task died:** a debug label passed `true` as its background colour, the colour helper raised, and the
   scheduler stopped the whole draw task (holes and tracers with it) after 5 errors, never restarting it. Fixed the
   call, the helper ignores bad colours, each draw part is isolated, and a stopped task is restarted.
3. **No bullets visible, no gunshot:** tracers were off by default and only drawn for real tracer rounds; there was
   no gunshot sound at all. Tracers now draw for every round by default; a placeholder gunshot plays at the
   shooter's car.

Still unknown: whether the bullet-hole decals show (the call returned no error, but nothing was confirmed). The
**Decal test** button draws a 1 m hole to settle it.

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
| Side/rear glass | stands `weapons.sideGlassHits` rounds (6) of any gun: holes only at first, the spiderweb material from about half way, then `beamstate.breakBreakGroup` on the pane's glass-only group (+ `beamstate.triggerDeformGroup`). See "First run of the 2026-12-09 build" below | vanilla broken-glass look, glass particles; rounds then fly through the opening |
| Windshield | crack marks until `weapons.windshieldJ` (2000 J), then `beamstate.triggerDeformGroup(pane)` | whole pane switches to the vanilla cracked look and stays in place |
| Headlight / taillight | `beamstate.triggerDeformGroup` on the light's lens group; never its mounting breakGroup | lens cracks and the light goes out; the part stays on the car |
| Mirror | nothing mechanical (hole, sound and debris only) | stays on the car |
| Bolt-on pieces (lightbar, spotlights, antenna) | no dent push on any of their nodes (`vehicle_hits.markBoltOns`) | stay on the car |
| Fuel tank | `obj:breakBeam(storage.breakTriggerBeam)` | vanilla fuel leak |
| Radiator / oil pan / oil cooler | global `onBeamDeformed(cid, 1)` on the deform-group beam | coolant/oil loss, overheating |
| Engine block (sphere around `device.engineBlockNodes`) | `device:applyDeformGroupDamage(amount, "main")` | engine damage |
| Body panel | `obj:applyForceVectorTime(cid, force, dt)` on the 3 triangle nodes. `weapons.smallDents` (on): a velocity kick of 14 m/s x sqrt(E/500 J) times node mass; off: the real momentum. Both x `weapons.dentScale` | small 1-2 cm dent (target, untested) / nothing visible |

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
| `mod/lua/common/pog_lib/ballistics.lua` | both | pure maths: vectors, drag + RK2 flight, ray/box, ray/triangle, penetration and ricochet model, spread, encode |
| `mod/lua/common/pog_lib/ballistics_data.lua` | both | rounds, weapons, materials (tuning tables) |
| `mod/lua/common/pog_lib/vehicle_hits.lua` | both | pure car hit model: build from jbeam data, trace a ray, decide effects |
| `mod/lua/vehicle/extensions/pog/ballistics.lua` | vehicle | glue: reads nodes, applies effects, tyre leaks, replies to GE |
| `mod/lua/ge/extensions/pog/weapons/main.lua` | GE | subsystem `pog_weapons_main`: firing, flight, world hits, car hand-off, drawing, UI, report |
| `mod/lua/ge/extensions/pog/weapons/holes.lua` | GE | wall/road bullet-hole store (capped) and decal looks |
| `mod/ui/modules/apps/PogWeapons/` | UI | POG Weapons app: Fire / Tune / Hits / Perf tabs |
| `mod/lua/ge/extensions/core/input/actions/pog_weapons.json` | GE | bindable actions (Options > Controls > Gameplay, "POG:") |

Shared modules in `lua/common/pog_lib/` load with `require("pog_lib/ballistics")` in both VMs (vehicle `main.lua`
adds `lua/common` to `package.path`; GE loaded them fine in the first in-game run). Never `lua/common/pog/`: that is
the namespace extension names map to (see bug 1 above).

## Lua API (GE console)

| Call | Does |
|---|---|
| `pog_weapons_main.fireFromCamera(weapon?)` | one shot along the camera view |
| `pog_weapons_main.fireAtMouse(weapon?)` | one shot from the camera at whatever is under the cursor |
| `pog_weapons_main.fire({origin, dir, weapon, shooterId, spreadDeg, spreadScale, speedScale, tag})` | any shot; `tag` is copied to the `weapons.shot` and `weapons.hit` events (the self-test marks its rounds with it) |
| `pog_weapons_main.fireFromVehicle(shooterId, targetIdOrPoint, weapon?)` | from a car's roof edge (police hook) |
| `pog_weapons_main.startTurret(shooterId, targetId, seconds, weapon?)` / `stopTurret(id)` | car fires at a car at the weapon's rate |
| `pog_weapons_main.describeVehicle(vehId)` | hit model summary of a car (triangles by kind, components) |
| `pog_weapons_main.dumpReport()` | writes `settings/pog/weapons/report.json` (also automatic at level end if anything fired) |
| `pog_weapons_main.clearHoles()` / `clearStats()` | reset |

Weapons: `pistol` (9 mm), `pistol40`, `rifle` (5.56, auto), `shotgun` (00 buck, 9 pellets), `slug`,
`marksman` (.308), `heavy` (.50 BMG test). Events: `weapons.shot {shotId, weapon, shooterId, pellets}`,
`weapons.hit {kind = world|vehicle, vehId, weapon, crossings, effects, ...}`.

## Settings (`pog_core_config`, all in the app's Tune tab)

`weapons.weapon`, `applyDamage`, `smallDents` (on), `dentScale` (1), `penetrationScale` (1, higher = thicker
panels), `tireLeak` (slow/instant), `tireLeakScale`, `sideGlassHits` (6), `sideGlassJ` (3000), `windshieldJ` (2000), `maxBullets` (64), `maxRange` (1500 m), `holes`,
`maxWorldHoles` (150), `holeDrawDistance` (70 m), `worldFx`, `tracers` (on: every round),
`shotSound`, `shotVolume`, `impactSounds`, `nearMissSounds`, `fxVolume`, `recoilBloom`, `debug`, `debugTrails`,
`vehicleMargin` (0.25 m).

## Refinements after the first run (2026-12-08, unit-tested only)

- **Pooled world FX:** a few hidden emitters per kind are created at level load and then only moved and shown
  (`obj.hidden` / `setPosition`, as vanilla flowgraph does). The first run created one per hit: 3-40 ms spikes.
- **Impact, ricochet and near-miss sounds:** `Engine.Audio.playOnce('AudioGui', event, {volume, pitch})` (the
  call vanilla drift sounds make). It is not positional, so the volume falls as 1/distance from the camera
  (-6 dB per doubling), silent past 150 m. A supersonic round passing within 4 m of the camera cracks once.
  Rounds the player fires from the camera are excluded. All events are vanilla placeholders.
- **Recoil bloom:** each shot adds heat per shooter and weapon, decaying in 0.3-0.8 s. The spread is
  base x (1 + heat x factor), so the first shot is accurate and held automatic fire opens up (table `D.BLOOM`).
- **Glass and light holes:** when a pane or light breaks, its holes go with it, and the round that broke it adds
  none.
- **Calibration:** `tests/spec/weapons_calibration_spec.lua` locks the penetration model to real-world car tests.
  Every duty round gets through one door. Buckshot gets through at most one door. The .40 stops in the far door,
  and 9 mm barely exits it. Rifle rounds and slugs pass both doors. Only .50 BMG gets through an engine block.
  Windshields slow pistol rounds, and wheel rims stop them.

## Second in-game run (2026-12-08) and fixes (PR after 14, unit-tested only)

Greyson's video + screenshot (West Coast, pistol/rifle at the patrol car and his own car):

- **Pooled emitters never stopped.** `obj.hidden = true` does not stop a `ParticleEmitterNode`: hidden pool
  emitters kept puffing at their last hit (huge dust clouds, orange "fire" from BNGP_1). Now stopped with
  `setActive(false)` + the `active` field (unverified) and parked at z = -1000 so a no-op stays invisible.
  Ricochet sparks are drawn streaks (0.12 s) instead of an emitter.
- **Windows never broke.** Root cause from the game's own jbeam (roamer, 0.40.6): a side window has no nodes or
  triangles of its own. The door's metal triangles cover the opening and the glass is a set of brittle beams
  between door nodes (`breakGroup` `doorglass_FR`, `deformGroup` `doorglass_FR_break`). A windshield is a glass
  centre node with unbreakable beams in `windshield_break`. So every window hit was classified as door steel.
  Panes are now found from those beams (all 3 triangle nodes on the pane's beams; a pane with a glass-material
  node also needs that node in the triangle, which keeps the roof triangles next to the windshield out).
  Splinter-then-shatter by round energy (Greyson's request; real tempered glass usually goes on the first hit,
  so the thresholds are settings).
- **Same impact sound everywhere.** Glass uses vanilla events from the game's jbeam
  (`Glass>impact_glass_windscreen_01` splinter, `Glass>glassbreaksoundN` shatter, `extglassbreaksound2` lights),
  tyres a low-pitched plastic thud (placeholder).
- **Holes too big.** Steel 9 mm decal 4 cm -> 2.4 cm (hole ~1.2 cm), concrete 6.3 -> 3.6 cm, windshield star
  23 -> 11 cm. The 1 m decal test is meant to be big.
- **No car holes visible.** Unknown whether `DynamicDecalMgr` projects onto vehicle meshes. New **Car decal test**
  button: a 0.5 m decal on the camera side of the player's car. If it does not show, the fallback to evaluate is
  the livery system (`editor_api_dynamicDecals`, bakes decal layers into the car's textures) or the vehicle
  object's `addDecal` (in the 0.40.5 method list, arguments unknown).
- **No dents at dentScale 15.** Expected from physics: a 5.56 round gives ~1.4 N s; even x15 moves a door node a
  few mm, which springs back. New `smallDents` mode sizes the push as a node velocity kick instead.
- **No report.** It was only written at level end; now autosaved every 30 s while there are new hits.
- **Draw cost** 1.7 ms avg / 14 ms max (debug view on): the Perf tab now splits holes vs debug drawing.
- Colored shards on the road behind the patrol car are not our decals (ours are grey); probably vanilla light /
  trim debris. To confirm in the next run.
- Log: "Couldn't find action pog_weapons_fire_mouse" comes from the early binding pass before mod actions load
  (BeamMP's `playernametags` shows the same); to confirm the key works.

## Third in-game run (2026-12-08, PR 15 build) and fixes (unit-tested only)

Greyson on the ETK 800 and the patrol car:

- **Works:** small dents (`smallDents`) look good; world holes, sounds, lights breaking.
- **Car decal test: nothing on the car.** `DynamicDecalMgr` decals draw on the world but not on vehicle meshes.
  Car bullet holes need another way (livery bake via `editor_api_dynamicDecals`, or the vehicle's `addDecal`);
  next research item. The hit model still records every hole, so only the drawing changes.
- **Doors and roof rails shattered like glass; windows never spiderwebbed.** On the ETK 800 the door structure
  beams also carry the window's `*glass*_break` deformGroup, so the pane grew to the whole door, and the shatter
  broke all those beams (door torn apart). Fix: a pane is built only from brittle glass beams (glass breakGroup or
  a glass-material node); a car without them falls back to its other glass-group beams only while the pane has at
  most `PANE_MAX_NODES` (16) nodes. Glass never breaks beams any more: the first hit switches the pane to its
  vanilla damaged material (`beamstate.triggerDeformGroup`, the crazed look plus the vanilla glass sound), and a
  shatter hides the side window's meshes from GE (`obj:setMeshAlpha(0, mesh)`, meshes from the beams'
  `deformSwitches`; per-mesh name unverified in game). A car reset shows them again. Glass with its own triangles
  and a glass-only breakGroup still breaks the vanilla way.
- **Inner trunk taillights indestructible.** Lights on a trunk or tailgate have no beams of their own (roamer
  facelift tailgate lights, game jbeam): the tailgate's beams carry `tailgatelight_L_break`, and the lens switches
  to its damaged material when they deform. Those deformGroups are now light components (a sphere around the
  beams' nodes); a hit triggers the deformGroup once.
- The pieces on the road were the outer taillight lenses that vanilla drops when a light's breakGroup breaks.

## Player gun from the car (R&D, unit-tested only; history: changed after run 4, aiming replaced after run 5, see below)

`pog_weapons_gun` + HUD app **POG Gun** + keys "POG gun: ..." (Greyson's direction, 2026-12-08): no gun model, no
animations, immersive.

- **Where the shot comes from.** First person: the camera. The vanilla driver camera already moves the head up to
  0.6 m towards the side window when you look past ~70 degrees (`core/cameraModes/occupant.lua`), so leaning out
  clears the pillar for real. Third person: from the car's roof line towards the point under the reticle.
- **Aim: centre of the view, not the mouse cursor.** The mouse already turns the camera in the driver view, a free
  cursor would fight it, and centre aim works the same on a controller. The reticle is dynamic
  (`pog_lib/aim`, a damped spring): it trails fast camera turns, sways with the car's acceleration, and recoil
  pushes it up and sideways while the camera stays still; it drifts back and you pull it onto the target, like
  Star Citizen's first-person reticle. Rounds go where the reticle is, not the screen centre.
- **Reticle colour** (first person, `gun.reticleColours`): the player's car traces the aim ray against its own
  triangles 15 times a second (`pog_ballistics.probe`): grey = your car blocks it, amber = only your own glass
  (the round will break it), green = clear. Third person is always the plain colour.
- **Windows.** Driver / passenger keys and HUD buttons. There is no real roll-down without per-car jbeam edits, so
  the pane's glass meshes fade out in `gun.windowFadeS` (0.3 s) with `obj:setMeshAlpha` and the car is told the
  pane is open, so rounds pass. The driver side is the side the camera sits on in first person.
- **Ammo and reloads** per weapon (`HANDLING` in `ballistics_data`: magazine, short reload time); reload is heard
  (mag out / mag in), an empty trigger clicks and reloads. `gun.ammo` off = endless.
- **Feel:** short muzzle flash just outside the window, quiet brass on seats/carpet 0.35-0.7 s after a shot
  (placeholder sound, low volume and high pitch, no metal tinkle). Camera kick and ear ringing are not built:
  Greyson wants both off by default, and there is no verified camera-shake or audio-filter call yet.
- **Police reaction** comes when the chase integrates it: every shot already emits `weapons.shot` with
  `shooterId` = the player's car, which the chase can turn into a big heat jump.

## Fourth in-game run (2026-12-08, PR 16 build) and the gun rework (unit-tested only)

Run 4 showed: doors fixed, side glass breaks and disappears (setMeshAlpha per mesh works in game), first-person
reticle good but too draggy, world sparks good. Problems and what changed:

- **Glass looks like vanilla now.** Hiding the meshes left an empty frame. A pane's first hit now switches its
  glass materials to the car's windshield damage material (`obj:switchMaterial(msc, windshieldDmgMat)`, the
  spiderweb), the second (or a strong round) breaks it the vanilla way: `beamstate.breakBreakGroup(doorglass_X)`,
  which gives the shard material, the glass sound and particles. Reset puts materials back
  (`obj:resetMaterials`). The windshield keeps the vanilla cracked look (it never falls out in vanilla).
- **Line-of-fire rules** (`pog_lib/line_of_fire`, both views): grey = your car's body, pillars, dash or the
  windshield is in the way, firing refused; yellow = only side/rear glass (the shot breaks it); green = clear
  (window down, already broken, or leaning out). Grace: grey only after 2 blocked answers in a row, and an old
  answer (> 0.35 s) never refuses a shot.
- **Keys.** "gun out / put away" toggles the gun; fire (left mouse suggested) only shoots while it is out, so it
  does not clash with clicking otherwise. Every fire path (old POG fire keys too) goes through the gun: ammo
  counts, empty clicks and reloads, and no gun fires faster than its rpm (held keys no longer spam).
- **Windows.** The car is the only owner of window state (`pog_ballistics.toggleWindow`); it picks the front
  door pane on the eye's side (driver) or the other side (passenger), answers open/closed/broken, and the gun
  fades the meshes it names. Presses are ignored until the car answered (0.6 s at most). Broken = nothing to roll.
- **Third person.** Hold right mouse to swing the camera (vanilla), release, aim with the cursor, left click.
  The car tries three lean positions from the driver's eye (0, 0.3, 0.55 m out of the driver window, slightly up)
  and uses the first with the best status for both the head path and the path to the target; the shot leaves from
  there (visible only in Debug view). No muzzle flash or kick in third person. Without a fresh answer it falls back
  to the roof line and cannot hit its own car.
- **Tracers.** The orange fragments were per-frame segments drawn at full alpha. Now `weapons.tracers` is off; tracer
  ammo (every 4th rifle round) draws the path covered since the last frame, fading in from 15 to 60 m.
- **Reticle.** Stiffer spring (320/34), max lag 3 degrees: much less drag.
- **Gun sounds** (replaced by real recordings after run 5, see below). No CC0 recordings were reachable from the
  build machine (opengameart/freesound blocked), so a script synthesized them: N-wave blast, noise burst, gas-column sweep, supersonic crack for
  rifle rounds, action tick; an outside version (ground slap-back + long outdoor tail) and an inside-the-car
  version (dense cabin reflections, muffled tail, slight saturation) per weapon. The shooter's car plays them on
  pooled sources (`obj:createSFXSource(file, "AudioDefault3D", profile, node)`, three voices per file, +-3 % pitch);
  inside version at the driver's eye when the camera is in the shooter's car. If a source cannot be created the
  old placeholder event plays (the `weapons.gunSoundFiles` switch that forced it was removed 2026-12-11). "AudioDefault3D" is the non-looping
  description modders use in SFXProfile json; vanilla's own file sources use the looping one.
- **Performance.** Car hole decals (invisible on cars) were still drawn each frame (~2 ms in the run-4 log): now off
  unless `weapons.carHoleDecals`.
- **Battlehawk (Bruckell Bastion) rear windows** (fixed after the PR, unit-tested): their brittle glass beams join
  d21/d23/d25/d26/d27 while every window triangle also uses d22 or d24, so no triangle was all-glass-beam nodes. A
  triangle now also belongs to a side pane when it uses one glass-beam node and all three nodes lie inside the box
  of the glass-beam nodes (2 cm tolerance; thin across the car, so roof and door-skin triangles stay out).

## Fifth in-game run (2026-12-08, PR 17 build): new aiming, real sounds, gun pools (unit-tested only)

Greyson: the first / third person aiming was "too janky, needs an overhaul ... doesn't have to be as realistic";
the synthesized sounds were "still so bad", use real recordings; add street guns: "cops have a gun pool, player
has a gun pool with glocks / smgs / ars". The run-5 log showed no sound errors (the synthesized files played).

- **Aiming, rebuilt** (`pog_lib/drive_aim`, `pog_weapons_gun`), modelled on GTA-style drive-bys and Scraps' "aim
  where the camera looks": one rule for both views. A fixed HUD crosshair (screen centre in first person,
  `gun.crosshairRaise` = 0.18 of half the screen above it in third person, so it sits over the car). The aim point
  is what lies under it: castRayStatic for the world plus box tests for other cars, the own car ignored. The round
  leaves a hidden muzzle 0.25 m outside the car's side on the aimed side, at the driver's eye height (the car
  reports its eye once, `pog_ballistics.eyeInfo`), and flies to the aim point. Gone: the lagging 3D reticle, cursor
  aim, lean origins and the 20 Hz own-car probes (`aim.lua`, `line_of_fire.lua`, VM `probe`).
- **Zones instead of probes.** Red = no shot: within `gun.frontBlockDeg` (25) of straight ahead (the windshield) or
  when the muzzle-to-target line crosses the own box (shrunk 0.15 m). Yellow = the closed window on that side
  (driver or passenger) breaks on the first shot (`pog_ballistics.breakWindow`: vanilla breakGroup, shards and
  sound; the gun marks it broken at once). White = open or broken window.
- **Crosshair** (POG Gun app, teleported to the page body so it does not depend on where the app sits): four ticks
  whose gap is the current spread (recoil bloom), red X when blocked, grey while reloading, a white X for 160 ms on
  each car hit by the player's rounds (`weapons.hit` with `shooterId`).
- **Real gunshots.** `tools/import_gun_sounds.py` cuts the "Prepared SFX" tracks of the Free Firearm Sound Library
  (CC0, see `docs/weapons/SOUNDS.md`): 2-3 separate shots per gun (variants; a shot never repeats the variant played
  last, plus +-3 % pitch), trimmed at -52 dB or 2.5x the track's noise floor, an outside version (as recorded, rumble
  cut) and an inside-the-car version (2-9 ms cabin reflections, highs rolled off, low end up, tail muffled, gentle
  saturation, 0.85x). 10 sounds, ~1 MB. One unusable file makes that weapon fall back to the placeholder for good.
- **Gun pools** (`ballistics_data.POOLS`): police = duty pistol 9 mm / .40, patrol rifle, shotgun (buck / slug),
  marksman rifle; player = Glock 19, Glock with auto switch, .38 snub revolver, micro SMG, AK pistol, AK-47, AR-15,
  sawed-off (2 shells, wide pattern); test = .50 BMG. New rounds 7.62x39 and .38 Special. The gun uses its own
  setting `gun.weapon` (player pool only until 2026-12-11, now every weapon: see below); next / previous weapon keys and the app's arrows cycle it, each weapon
  keeps its magazine, switching stops a burst or reload. The weapons test bench still lists every weapon.
- Fixed on the way: the gun first asked the car for the driver's eye only after 1 s (start value of the retry timer).

## Gun picker, one gun per car, wanted level in the POG Gun app (2026-12-08, unit-tested only)

Greyson: "One gun per car but you can switch guns without resetting ur car (maybe don't put it in parts menu
then ...). Maybe a mini drop down in the hud app showing wanted level, ammo, gun drop downs?" So the gun stays
out of the parts menu (a part change respawns the car and drops its speed).

- **Dropdown** in the POG Gun app lists every weapon since 2026-12-11 (`uiState().weapons` = `{ id, label }`); picking calls
  `uiAction("selectWeapon", id)` -> `pog_weapons_gun.selectWeapon(id)`. The arrows and keys still cycle. A
  switch only changes the setting `gun.weapon`: nothing is sent to the car, so speed and damage are untouched.
- **One gun per car** (setting `gun.perCar`, default on): the pick is saved under the car's model and config
  file in `settings/pog/gun/cars.json` (`{ version = 1, cars = { ["model|configFile"] = weaponId } }`). When the
  player gets into another car, the HUD task (8 per second) brings back that car's gun with a short toast; a car
  with nothing saved keeps the current gun. Off = one gun for every car.
- **Wanted row** (only while the chase runs): stars 0-5 from the heat level (`pog_chase_main.wanted()`), a red
  ARMED tag once the police know you shoot (`heat.violent`), and what the primary unit is doing (in pursuit,
  lost sight of you, searching, ...). Ammo / reload stays on the same app as before.

## Shooting from a moving car (2026-12-08, unit-tested only)

- `pog_lib/gun_steadiness` turns the shooter car's motion into one spread factor (1 = parked, capped at 4.5):
  speed adds up to +1.5 (full at 40 m/s, about 90 mph), a jolt (bump, landing, crash; from the change of velocity
  between samples) adds up to +2.0 and fades in about half a second. Smooth braking and cornering under 2.5 m/s2
  count as steady.
- The player gun samples its car at the aim rate (30 Hz), widens the crosshair gap by the factor and passes the
  same factor to the shot (`fire({ spreadScale = ... })`), so the gap always shows what the next round will do.
  An explicit `spreadDeg` is never scaled (self-test and test bench stay exact).
- Setting `gun.movingAccuracy` (0 = off, 1 = default, up to 3). The module is shared so police shooters can use
  the same rule later.

## Bullet holes on cars as shapes (2026-12-08, unit-tested only)

Run 3 showed `DynamicDecalMgr` decals never draw on cars. What was checked (atlas 0.40.5): the vehicle method
`obj:addDecal` exists but no vanilla Lua calls it (no known signature, so not used); the livery system
`editor_api_dynamicDecals` bakes layers into the player car's texture from a camera projection, needs the
editor tool's setup and works on the player car only (not police cars), so it is far too heavy for holes.
Chosen: draw each car hole as flat geometry with the vanilla FFI wrapper `utils/debugDraw.drawTriSolid`
(`pog_adapter.drawTriSolid`, packed colour from the global `color()`, depth tested): a dark six-sided disc
(1.1x the round's radius) and a ring around it (bare metal 2.2x on steel, a pale stress mark on plastic, a
7x crack halo on glass), anchored to the hit triangle's nodes like before, so it moves and bends with the
car. Holes facing away from the camera are skipped; both windings are drawn because the culling side is not
known. Physics triangles sit a little off the visible body, so the shape is lifted `weapons.carHoleOffset`
(0.02 m) along the surface normal: if holes hide inside the body or float, that setting is the knob. Settings
`weapons.carHoleShapes` (on), `weapons.carHoleOffset`; the old decal path stays behind `weapons.carHoleDecals`.
Cost: 36 triangles per visible hole (cap 48 per car, `weapons.holeDrawDistance`).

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
  quads or a mesh decal), the GE `require("pog_lib/...")` path, `veh:getNodeAbsPosition` for hole anchoring, the
  particle emitter datablock names, `applyForceVectorTime`'s third argument (assumed: seconds).
- Engine blocks have no collision triangles, so they are modelled as a sphere around the block nodes.
- Rounds hand off to a car and fly on after its reply (usually the next frame); at very high closing speeds the
  car's movement since the request is compensated by shifting the ray (`vehPos`).
- Interior parts (seats, occupants) have no triangles in most cars; rounds cross the cabin freely.
- Sounds: the gunshot is our own synthesized file per weapon (see run 4); the old placeholder
  (`event:>Vehicle>Afterfire>01_Single_EQ1`) is the fallback. World impact and near-miss sounds are non-positional with distance-scaled volume (see above);
  car hits play the vanilla part-impact sound at the hit node (positional).

## Run 7 (2026-12-09, PR 19 build): arm-out-the-window aiming, window probe, layered gunshots (unit-tested only)

Greyson's run (two videos and a markup; the build was the PR 19 zip, but the aim code was unchanged since PR 18):
third person "doesn't even work", first person inconsistent ("red on car", "yellow even if car comes with no
windows"), "audio still is terrible and the shots come from strange positions around the car". His markup: the
driver holds the gun out of the driver window at arm's reach (red dot), so the zone is the wide arc on the driver
side from there, forward along the car included, not the head's line of sight.

- **Why third person was red:** the old zone refused anything within 25 deg of straight ahead, and the chase camera
  mostly aims down the road. **Why shots came from odd spots:** the hidden muzzle went to the side the target was
  on, so a target right of the car fired from 0.25 m outside the passenger door, 1.2 m from the driver.
- **New zone (`pog_lib/drive_aim.solve`):** the gun hand is `ARM_OUT` 0.35 m beyond the driver side of the box,
  0.30 m ahead of and 0.12 m below the driver's eye (the car's internal camera node). Any line from the hand that
  misses the own car (box shrunk 0.15 m for mirrors) is a shot. Passenger-side targets the hand cannot reach
  around the car: the gun points across the cabin (hand inside, 0.35 m toward the passenger) and the round has to
  leave the box through the passenger side face; windshield, rear window or roof = no shot (red). The front cone
  (`gun.frontBlockDeg`) is now 0 = off.
- **Windows:** the car is asked once (`pog_ballistics.windowInfo`, again after a reset) which side panes exist and
  whether they are broken; a side with no glass (convertible, no door glass) is clear (white) from the start instead
  of yellow until the first shot.
- **Gunshots rebuilt (`tools/import_gun_sounds.py` v2):** the old files were the near-mic track only, a ~40 ms click
  that fell 50 dB in 60 ms. Now near crack + mid-mic body + synthesized low thump + outdoor tail (slapbacks at
  70-450 ms, diffuse decay rt60 1.0-2.0 s, darkening), soft saturation. Measured on the files (old -> new):
  first 100 ms RMS vs peak -17 -> -14 dB (pistol), -15 -> -10 dB (AK); 100-300 ms -45 -> -26 dB (pistol),
  -39 -> -20 dB (AK); tail to -40 dB 0.34 -> 0.61 s (pistol), 0.33 -> 1.02 s (AK). Not heard in game yet.
  A/B file for a quick listen: `/mnt/project-files/builds/gun-audio/old_vs_new_gunshots.mp3`.

## Run 8 (2026-12-09, main + PR 24/25 build): zones, audio blend, crosshair, windshield aim, FX, lag (unit-tested only)

Greyson's list after run 8, with what changed:

- **Zones (`drive_aim`):** the arm cannot point back into the car (`ARM_INWARD_DEG` 4), so front and right-front
  angles are refused; passenger-side shots must leave between the pillars and above the sill (`WINDOW_FWD` 0.55,
  `WINDOW_BACK` 0.95, `BELT_BELOW` 0.45); targets behind the driver go out of the rear glass (`which = "rear"`,
  the hand turns back over the seat, the rear pane breaks on the first shot). Look-back range is vanilla's 160 deg
  occupant-camera cap (core/cameraModes/occupant.lua), not ours.
- **Audio:** the interior and exterior shot are cross-faded by how far the camera is out of the window
  (`drive_aim.outsideMix`, 0 inside to 1 at 0.55 m past the side; equal-power), instead of switching. Shots are
  louder (`weapons.shotVolume` 1.5, regenerated files with more drive).
- **Crosshair (PogGun app):** four short thick translucent lines, no centre dot; every shot kicks them out a few
  px and fast fire stacks the kick (bloom), easing back in ~0.1 s. Hit marker = small faint X, white for a hit, red
  for a critical (tire, engine, radiator, oil, fuel tank: `gun.isCritical`).
- **Windshield shots off target (root cause, from the 22.23 video):** he was on foot. The gun treated the walker
  like a car and fired from a hand out of its "driver window", ~0.7 m left of and below the eye, at the target's
  box face (the glass). Rounds crossed the crosshair at the glass and kept climbing into the A-pillar, roof and the
  wall behind. Now on foot (`gameplay_walk.isWalking`, [unverified]) rounds leave from the camera, and on any car
  the aim point is 1 m inside its box along the eye ray (`CONVERGE_DEPTH_M`), so from the window hand the round
  crosses the eye line inside the cabin instead of at the glass.
- **Muzzle flash:** solid depth-tested core cone + 5 random petals for 0.06 s, first and third person
  (`gun.muzzleFlash`).
- **Impact FX:** the old ricochet streaks were debug lines with no depth test, so they showed through walls and
  looked like "yellow lines in random spots". Now sparks are small glowing slivers (solid triangles, depth tested)
  that fly, fall and fade (7 per ricochet, 3 when concrete stops a round; none beyond 120 m). World hits use the
  round's own hit point when the surface probe lands more than 0.5 m away.
- **Lag:** `weapons.maxRange` 1500 -> 600 m (sky shots stop being simulated sooner, so the debug trails stay short).
  Car holes: hole disc only by default (`weapons.carHoleRing` off = a third of the triangles), at most 40 drawn per
  frame nearest car first (`weapons.carHoleMaxDrawn`), only within 30 m (`weapons.carHoleDrawDistance`), and the
  triangle call reuses its colour and three vec3 instead of allocating per triangle.

## Impact feel and police rounds on the player's car (2026-12-09, unit-tested only)

Greyson's picks 5 and 6 of the bullet damage overhaul.

**Debris** (`pog_lib/impact_fx`, drawn by `pog_weapons_main`): where a round enters a car, and where it
leaves again, a small burst of particles: paint flakes in the car's colour (`pog_adapter.vehicleColor`, plus
primer grey and bare metal), sparks (along the glancing path on a ricochet), glass bits, dark bits for plastic
and rubber. Each is one solid triangle (`drawTriSolid`, both sides), at most 320 alive, none for hits further
than 80 m from the camera. Setting `weapons.carImpactFx`. The vanilla particle puffs the car's VM already made
are unchanged.

**Sounds** (`pog_lib/impact_sound`, files from `tools/make_impact_sounds.py`, see `docs/weapons/SOUNDS.md`):
the car that is hit plays the mod's own file on a pooled source (`obj:createSFXSource`, the calls the gunshot
files use): sheet metal from outside, the cabin version at the driver's head when the camera sits in that car,
ricochet whine, plastic, tyre. Glass keeps the game's recordings; a file that cannot be loaded falls back to
the game's event for good. World hits and the near-miss snap play through the player's car
(`pog_ballistics.impactSound`), and fall back to the old placeholder events without a player car. (The switch `weapons.impactSoundFiles` was
removed 2026-12-11: the files are always used.)

**Softer damage on the car you drive** (`pog_lib/hit_tuning`): a round that is not the player's own and hits
the player's car gets a profile, setting `weapons.policeDamage`:

| | light | normal (default) | full |
|---|---|---|---|
| Tyre | slow leak, 6x as long | slow leak, 3x as long (about 75 s per 9 mm hole) | as other cars |
| Radiator, oil pan, oil cooler | leak from the 4th hit | leak from the 2nd hit | leak at once |
| Engine | 15 % of the damage | 30 % (about 9 solid hits) | 100 % (about 3) |
| Fuel tank | leak: full tank in 15 min per hole, at most 2 holes | leak: 7 min per hole, at most 3 | vanilla: all fuel gone in 60 s |

Glass, lights, mirrors, dents and holes are never softened. The counts live in the car's VM and reset with
the car. The driver gets one short line per kind of hit that matters (`weapons.playerHitMessages`), and
`weapons.playerHit { vehId, shooterId, weapon, lines, effects }` is emitted for other systems.
`pog_weapons_main.policeTest({ rounds, weapon })` (POG Weapons app: "Police volley at my car") fires police
rounds at the player's car from 15 m off its left side without needing a police car.

Engine calls added: `veh.color` read in GE (verified in game Lua: `core/vehicle/colors.lua` reads it, the
value is linear), `storage.currentLeakRate` written in the VM (verified in game Lua: `energyStorage/fuelTank.lua`
drains it every frame). Neither has run in game yet. Run sheet: `docs/RUN_SHEET_ALL.md` section K.

## First run of the 2026-12-09 build: parts stay on, tougher side windows, new flash, gun away in third person (2026-12-10, unit-tested only)

Greyson's notes after about ten minutes with the build (2026-12-09 evening), and what changed.

**"Mirrors, taillights and headlights fall off after one bullet" (the lens shattering is good).** Cause: a hit
on a light or a mirror asked for `beamstate.breakBreakGroup` on the part's breakGroup, and in vanilla jbeam that
group is the part's mounting beams (`roamer_headlights.jbeam`: mounts `breakGroup "headlight_R"`, lens beams
`deformGroup "headlightglass_R_break"` on the same nodes). Now `pog_lib/vehicle_hits`:
- finds each light's lens group (`model.lens[breakGroup]` = the light deformGroup that shares the most nodes
  with the mounting group) and a hit triggers only that (`deformGroup` effect, as trunk lights already did);
- a light part without a lens group (`taillight_R_supportBeams`, light guards) and every mirror get no
  mechanical effect: the round leaves its hole, sound and debris;
- dent kicks skip "fragile" nodes (`model.fragile`): the nodes of light and mirror mounting groups, so a hit on
  the fender next to a headlight cannot snap its mounts.

**"One bullet breaks a window; make it a lot harder, even if it's not realistic. The windshield is fine."**
Two causes. The rule itself: a rifle round carried more than the pane's 900 J budget. And the dents: brittle
side-glass beams are weak (`roamer_glass.jbeam`: `beamStrength` 9100 N, `deformationTriggerRatio` 0.02) and run
from the window frame to the door's belt-line nodes, so the 14 m/s dent kick of a hit on the upper door could
break the whole pane. Now:
- a hit adds at most `1 / weapons.sideGlassHits` (default 6) to a side pane's damage, whatever the gun, and
  the default energy budget `weapons.sideGlassJ` is 3000 J;
- the first rounds only leave their holes, the spiderweb material shows from 45 % damage (the third round),
  the pane breaks the vanilla way at 100 % (the sixth);
- the nodes that hold brittle side glass are fragile too (no dent kick);
- the windshield rule is unchanged. The player's own closed window still breaks when they fire through it.
`weapons.sideGlassHits = 1` with `weapons.sideGlassJ = 900` is the old behaviour.

**"The first-person muzzle flash is too much and looks like a yellow triangle."** The old flash was a 22 cm cone
of four opaque triangles plus five petals, fixed in the world for 60 ms, an arm's length from the eye.
`pog_lib/muzzle_flash` builds a small star burst that always faces the camera: a faint glow disc, seven thin
slivers of different lengths (orange with a pale inner sliver), a white-hot core, and in side views a thin
tongue along the shot. It shows for 32 ms (two frames at 60 fps), shrinks and cools while it does, is never
wider on screen than `MAX_TAN` (about 30 px of a 1080p view from the centre to the longest sliver), and rides
along with the car instead of staying behind at speed. Setting `gun.muzzleFlashSize` (1).
Before / after picture (rendered from the module's triangles, not a game screenshot):
`/mnt/project-files/builds/first-run-fixes/muzzle_flash_before_after.png`.

**"In third person the reticle shows and it's annoying; force the gun away in the orbit view."** Setting
`gun.firstPersonOnly` (default on): while the camera is outside the car (camera name `orbit`, or any camera
`core_camera.isCameraInside` puts outside) a gun that is out is put away with a short message and comes back
out when the camera returns to first person; it cannot be taken out or fired there. A gun the player put away
stays away. On foot nothing changes. **Future work (Greyson): a separate third-person shooting system.** The
old third-person aiming code (raised crosshair, window choice by side) is still there behind the setting.

**Found on the way: the mod never knew the camera had left the car.** `core_camera.isCameraInside` returns 1 or
0 (game Lua 0.40.6), and `pog_adapter.cameraInside` read the 0 as a Lua truth value, so every view counted as
first person: the third-person crosshair was never raised, gunshots and impacts always used their cabin
versions. Fixed in the adapter; `tests/support/fake_engine.lua` now answers 1 / 0 like the game.

Self-test: the `light` step expects the lens group to trigger and `light.game` also fails when beams of the
light's mounting group broke; a car whose lights have no lens group skips the step. The side window step gets
`sideGlassHits` rounds plus spare.

Run sheet: `docs/RUN_SHEET_ALL.md` section L.

## Police lightbars stay on, no spark particle (2026-12-10, unit-tested only)

Greyson: police lightbars "physically drop and tumble off the roof" when shot, and "does it also make a
little spark? remove that". The lightbar mount nodes were already spared by the first-run fix, but a dent
kick on the lightbar's own shell nodes (tied to the mount nodes by plain beams) still tore its 12 kN mounts
(`bastion_police.jbeam` "lightbar_break"); the trunk antenna (3200 N, "antenna_trunk") was not covered at all.
`markBoltOns` now finds bolt-on pieces by structure: nodes joined by beams without a breakGroup, held to the car
only by light/mirror/antenna/siren breakGroups, not the car's largest piece, at most 40 nodes. Bumpers, fenders
and hoods carry headlight groups too but are held by their own groups, so they still dent. On the police Bastion
this adds the antenna and two taillight nodes; the lightbar part itself lives in common.zip and was not read.
The car VM no longer adds the game's BNGP_1 spark particle on metal hits; the drawn paint chips stay.

## Car bullet holes removed; POG Weapons app cleaned up (2026-12-10, unit-tested only)

Greyson's run: with `carHoleShapes` + `carHoleRing` + `holes` on, 10 shots into his own car took the game from
90 to 50 fps and **Clear holes** fixed it at once (weapons.draw avg 1.5 ms / max 17 ms in Lua; the rest is the
render cost of `utils/debugDraw` triangles, which are not batched like real meshes). With shooting debug off,
many holes were missing, misplaced, or a white window-style hole sat on a metal panel about 30 cm from the hit;
holes did not sit flush. Causes found in the code: holes are flat triangles placed on the **physics** triangle
(nodes 10-30 cm apart, a flat chord of the curved visible body), so a hole sinks into the paint or floats off it
by up to a few cm; every crossing of a round adds a hole, including its exit and inner crossings, and triangles the
hit model files under a window pane (side glass box rule) draw the glass look (white halo, 7x the round) on what
is really a door or quarter panel. No code path differs with the debug view on; why holes looked better there is
not known (not reproducible outside the game).
Verdict: holes drawn this way cannot be made flush, correctly placed and cheap at once, so car holes are gone:
no recording, no drawing, no settings (`carHoleDecals`, `carHoleShapes`, `carHoleRing`, `carHoleMaxDrawn`,
`carHoleDrawDistance`, `carHoleOffset`, `maxHolesPerCar`), no window holes, and the Decal test / Car decal test
buttons and the car hole textures are removed. Wall and road holes (real decals) stay. The way to real car holes is
the painted-in route (livery engine, `docs/spikes/paint.md`), which bakes holes into the car's own paint texture:
no per-frame cost, on the visible surface. Its test build is installed; it needs Greyson's run first.

## Tracers that show; gun stays out when you look out of the window (2026-12-10, unit-tested only)

Greyson: "MAKE tracers work for guns". Why nothing showed: `weapons.tracers` was off by default and only rifle
tracer ammo (every 4th round) glowed; with it on, a streak was hidden for the first 15 m, the first frame of a
round drew nothing (no "last position" yet), a round waiting for a car's trace drew nothing, and a round that hit
ended without its last segment. A pistol round that hits within 20 m lives one or two frames, so it never drew.
The streak was also a 1-pixel debug line that is not depth tested (seen through walls, run 8).

Now (`pog_lib/tracers`): `weapons.tracers` is **on by default** and glows on every round, the player's and the
police's (off = the old realistic rule). Each round in the air draws a camera-facing sliver (two solid, depth-tested
triangles, pointed at the tail, about two pixels wide at any distance) from where it is back by one frame of
flight, starting 2 m past the muzzle and full brightness from 6 m. While a car traces the round, the streak waits
at the car's box. When a round ends (wall, stopped in a car, spent) its last streak glows on for 60 ms, fading, so
a round that hits 8 m away in the first frame still shows. A ricochet leaves the incoming leg glowing and starts
a new streak at the wall. Cost: 2 triangles per round in the air, 60 streaks a frame at most (the car holes that
cost fps were hundreds of triangles kept on screen for good).

Gun put away when looking far left: the gun decided "first person" with the game's `isCameraInside` (camera in
the car's box and within 0.6 m of an inside camera's eye); turning the head out of the window fails that test.
Now `adapter.firstPersonView` decides by the active camera mode when the game names one: `driver` and the seat
cameras `occupant.*` are first person, every other mode (orbit, onboard.hood, chase, relative, gap cam) is not;
only without a mode name does the position decide. The cabin/outside sound mix of impacts uses the same answer.

## Third-person cursor aim (2026-12-10, unit-tested only)

Greyson asked for the separate third-person shooting system he had parked on 2026-12-09, after a review of
Gemini's ideas (free-cursor drive-by aiming as in GTA-style games). It replaces "gun away in third person" as the
default; `gun.firstPersonOnly` brings that rule back.

- **Why the old third-person aiming felt janky.** Since the run-4 gun (commit c647f19) `adapter.cameraInside`
  read the game's 1/0 answer as a Lua truth value, so every view counted as first person until PR 42. The
  run-4/5 third-person cursor aim never ran in game: orbit view drew the first-person centre crosshair.
- **How it aims.** In third person the crosshair is the mouse cursor. `adapter.cursor()` reads the cursor the
  way the game's own car-trigger aiming does (`Canvas` `getCursorPosXY`, `getWindowClientSizeXY`,
  `clientToScreenXY(Point2I(0,0))`, `core/vehicleTriggers.lua` 0.40.6); `drive_aim.cursorRay` turns it into a ray
  with the camera's position, forward/right/up and vertical field of view (the inverse of that file's
  world-to-screen math). The ray goes through the same `aimPoint` (castRayStatic + boxes of other cars, own car
  ignored) and `drive_aim.solve` window rules as first person: arm out of the driver window, across the cabin and
  out of the passenger window, out of the rear glass; white / yellow / red.
- **Swinging the camera.** Holding right mouse swings the orbit camera (vanilla). While the game reports the
  mouse locked (`onMouseLocked` hook) or the mouse turned the camera within `drive_aim.ORBIT_QUIET_S` (0.25 s,
  `core_camera.timeSinceLastRotation` + `getLastCameraMovementType` "relative"), the crosshair hides and the
  trigger holds (`fire()` answers "turning camera", stat `orbitHeld`). A cursor that moved after the last turn
  always counts as pointing (a locked mouse cannot move the cursor), so the crosshair cannot blink off by mistake.
  The POG Gun app hides the page's arrow pointer under the crosshair.
- **Pad / keys.** A camera turned by a pad or keys ("absolute") after the mouse last moved switches to the fixed
  crosshair a little above the centre (`gun.crosshairRaise`), like the game's own trigger aim; moving the mouse
  brings the cursor back. `gun.cursorAim` off = always the fixed crosshair. No cursor report at all = fixed.
- **Hidden cursor.** When the game hides the cursor the last known position keeps aiming.
- **HUD.** `PogGunAim` carries `cursor = { x, y }` (fractions of the view) and `hidden`; the POG Gun app puts
  the crosshair on the page's own mousemove position when it has a fresh one (smooth), else on the reported
  fraction. The app's view line reads "3rd person, cursor" / "turning camera".
- **Self-test** row `gun.cursor`: the cursor and the camera-turn timer can be read.
- Engine calls `[unverified]` in game: the Canvas cursor calls, `onMouseLocked`, the turn timer. Run sheet M.
- **Auto-centring** (Greyson 2026-12-10: "it should stop auto centering for sure"). Read in the game's
  `core/cameraModes/orbit.lua` (0.40.6): the orbit camera has no timer that turns the view back. A yaw set with
  the mouse stays, relative to the car's direction of travel (`camRot` on top of the trailing direction; past
  10 degrees of manual yaw `lockCamera` also keeps it through a change to reverse). What does move the view by
  itself: the speed-based pitch 1 s after the last manual turn (game option `cameraOrbitMaxDrivingPitch`), and a
  vehicle reset, which puts the camera back to its default. Nothing to switch off found, so nothing was built;
  run sheet M10 checks it in game.
- Not built yet (after Greyson's first try): edge-panning near the screen sides (he decides after testing), a
  "target under the cursor" crosshair state, per-zone accuracy.

## Firing squad test (2026-12-10, unit-tested only)

Greyson asked for a bigger test than the police volley (10 rounds from one point off the left side, one row):
`pog_weapons_main.firingSquad(opts)` / POG Weapons > Test tab > **firing squad**. A line of shooters (2.5 m
apart, taking turns) stands on one side of the car he drives, or all around it, and fires at random points over the
face of the car each one sees (85 % of its width and height), plus extra spread. Positions are worked out at each
shot, so a moving car is followed. Settings (also the console options): `squadSide` left/right/front/back/around
(`side`), `squadWeapon` any gun (`weapon`), `squadRounds` 40 (`rounds`), `squadRate` rounds per minute for the
whole squad, 0 = the gun's own rate (`rpm`), `squadSpreadDeg` 2 (`spreadDeg`), `squadDistanceM` 15 from the car's
body (`distanceM`), `squadShooters` 5 (`shooters`). **Stop squad** / `stopSquad()` calls off rounds not fired yet.
Each shot plays the gun's recorded outside gunshot (a random variant, +-3 % pitch) at its shooter through
`adapter.playSoundAt` (`Engine.Audio.playOnce('AudioGui', file, {position})`, the call the vanilla SFX previewer
makes; whether that channel is placed in 3D is unverified, so the volume also falls off with distance from the
camera: full to 25 m, then 25/d). Off with `weapons.shotSound`, louder/quieter with `weapons.shotVolume`. Useful
for gun audio tuning: pick a gun and distance and listen. The rounds get the softer damage rules for rounds that
are not his own (`weapons.policeDamage`), like the volley. Geometry in `pog_lib/firing_squad`.

## Sounds from where they happen (2026-12-10, unit-tested only)

Greyson: "all volume for all guns every time they are fired should originate from point of firing. impact noises
should originate from point of impact." Before: a car's gunshot (player, police, test turrets) played at its
reference node; a hit on a car at the hit car's reference node; a round hitting a wall or the road played at the
player's car (volume by distance). Now:
- Gunshots from a car: the outside version plays at the car's corner node nearest the muzzle (`pog_lib/sound_anchor`:
  reference node + the node furthest toward each of the car's 8 corners; sources are pooled per node, because a
  car's sound source is fixed to its node). The inside version (camera in the shooter's car) stays at the
  driver's head, which is where the gun is fired from.
- Firing squad shots and wall/road hits: GE `adapter.playSoundAt` at the exact point (Engine.Audio.playOnce with
  `position`, the vanilla SFX previewer's call; whether that channel is placed in 3D is unverified, the volume also
  falls off with distance).
- Hits on a car: at the corner node nearest the hit (cabin version at the driver's head when he sits in that car).
  Glass breaking keeps the game's events at the broken pane's nodes.
- The near-miss snap still plays at the listener: it is the round passing him.

## Fixes from Greyson's 2026-12-10 evening run (2026-12-11, unit-tested only)

- **Laggy third-person crosshair ("looks like its at 10 fps").** Cause: the HUD page drew it; the game paints
  that page a few frames behind and at its own rate, and without a fresh mousemove it only had the 30 Hz aim
  event. Now the game draws it (`pog_lib/crosshair` shapes, `adapter.drawScreenShapes` on imgui's background
  draw list) every frame at the pointer, read that same frame; imgui's own mouse position is used when it has
  one. `gun.gameCrosshair` off, or a failed draw, hands it back to the HUD app (`PogGunAim.drawn`). The reload /
  low-ammo text beside the crosshair is first person only for now.
- **I-beam over HUD apps.** Cause: the page hid its arrow by a style on the body, which app elements override
  with their own cursor. Now `adapter.mouseOverUi()` (`getCEFFocusMouse`, the game's own test) stands the gun
  down over an app: no crosshair, no shot (`fire()` answers "over HUD"), and the page hides its arrow only while
  the mouse is over the game itself.
- **Passenger window, front part.** `drive_aim.WINDOW_FWD` 0.55 -> 0.90 m ahead of the driver's eye (about 40
  degrees ahead of straight across instead of 27).
- **Shot origin.** `drive_aim.ARM_OUT` 0.35 -> 0.17 m beyond the car's side.
- **Centre dot** back (HUD and game-drawn), `gun.centreDot`.
- **Edge panning:** not built, and stays out (Greyson: none with the gun out).
- **Crosshair height:** first person = exact screen centre. Third person = the pointer. Only the fixed fallback
  (pad / cursor aim off) sits above the centre on purpose (`gun.crosshairRaise`).
- **"3rd person" on foot.** Cause: only the car cameras `driver` / `occupant.*` counted as first person; the
  game's walking camera is `unicycle`. On foot that name now decides, and the app says "on foot, ...".
- **Right-click pan delay:** nothing in the mod sits between the button and the camera (the game locks the mouse
  in the engine and reports it through `onMouseLocked`); not changed. Open: compare with the gun put away.
- **Seat-swap prompt in orbit:** not changed. The hover, outline and click are done in the engine for all of a
  car's triggers at once (`be:triggerRaycastClosest`, `VehicleTrigger.enabled`); the Lua side
  (`core/vehicleTriggers.lua`, `gameplay/seatOccupants.lua`, 0.40.6) has no per-trigger switch. Needs an
  in-game look at what a trigger object offers before anything is built.
- **Ricochets.** World ricochets were played at full level inside 6 m. `impact_sound.nearGain`: 0.3 of the level
  inside 8 m, rising to all of it at 35 m; base volume 0.8 -> 0.55. New `ricochet_heavy` files (4, synthesized:
  crack, lower clang, longer and deeper howl) for rounds from 900 J (rifles, slugs); pistols, SMGs and
  buckshot keep the ping. `tools/make_impact_sounds.py` now seeds each sound by a fixed number, so adding one
  leaves the other files alone. Nobody has listened to the new files in game yet.
- Run sheet `docs/RUN_SHEET_ALL.md` section N.

## Final weapons fixes (Greyson's 2026-12-11 test)

- **Gun hand.** `drive_aim.armHand` puts the hand `HAND_OUT` (0.15 m) beyond the driver's door glass, level
  with the eye (`HAND_FWD` 0, `HAND_DOWN` 0.05). The car's VM reports the glass in `eyeInfo` (`glassR`: the
  driver pane's centre across the car); without it the glass is taken `GLASS_INSET` (0.25 m) inside the box
  side. The old hand sat 0.17 m beyond the box side, which the mirrors widen, and 0.30 m ahead of the eye.
  `drive_aim.armBox` trims the driver side of the own-car box to `HAND_CLEAR` inside the hand so the firing
  zone stays as approved.
- **Glass.** One round is one hit on a pane: vanilla side glass has a collision triangle on each face, so a
  round crossing a window counted twice (the in-game self-test showed two `glass:penetrate` per round). The
  rear window's vanilla name is "backlight", which `groupKind` read as a lamp ("light"), so it cracked on the
  first round; it is glass now, flagged `rear`. Side windows stand `weapons.sideGlassHits` (3), the rear
  window `weapons.rearGlassHits` (4); `weapons.sideGlassJ` is 900 so every gun reaches the per-round cap.
- **Seat-swap prompt.** The game finds the trigger under the pointer in C++; its Lua has no per-trigger
  switch. `adapter.seatTriggersReachable` moves each `enterSeat_*` trigger's box 500 m down through
  `veh:getTrigger(cid).translationOffset` (Greyson ran this in the console on 2026-12-11: prompt gone, doors
  still work) and puts the saved offset back. `gun.checkSeatPrompt` does it for every car within 40 m while
  the camera is outside his car, at the HUD rate, re-applying after resets; first person, on foot, out of
  range and `pogStop` restore it. Setting `gun.orbitSeatPrompt` (default off) keeps the prompt.
  `visibleDistance` was tried first: it only controls the marker's draw distance.
- **Muzzle flash.** The 2026-12-09 star was about 2 cm wide in first person and lived 32 ms (one or two
  frames). Now spikes 6-16 cm, `MAX_TAN` 0.06, 60 ms and at least `MIN_FRAMES` (3) drawn frames, and every
  triangle is drawn from both faces (whether the game culls back faces of these triangles is unverified).
- Run sheet `docs/RUN_SHEET_ALL.md` section O.

## Draw cost in long chases (2026-12-11, unit-tested only)

From Greyson's 2026-12-11 log (258 rounds, 132 car hits, 168 world hits): `weapons.draw` went over its 0.8 ms
budget 7,862 times, logged frames 0.8-14 ms. The over-budget count rose in shooting bursts (1500-2100 s) and stalled
when shooting stopped; logged frame times did not trend upward over the hour, and every per-shot list is capped
(wall/road holes 150, hits 30, debug trails 24, tracer afterglows 60, debris bits). So the cost follows how much is
flying at once, not how many shots were fired in total. The step peak (32 ms) was the first car hit building its hit
model (11 ms) plus first-use loading. Changes: effect triangles (tracers, then sparks, then debris) are limited to
240 a frame (`fxTrisSkipped` counts what was left out), debris bits 320 -> 160, each draw part is timed
(`drawTracersMs`, `drawSparksMs`, `drawDebrisMs` next to holes/debug, shown in POG Weapons > Perf), and a frame over
3 ms logs "slow draw" with the time of each part and the counts (once per 10 s), so the next log names the culprit.
The debug view (`weapons.debug`) costs about 2.5 ms a frame by itself; it was on at some point in that session.

## Any weapon from a dropdown (2026-12-11, unit-tested only)

Greyson: "MAKE THE DROPDOWN ON POG WEAPONS LET YOU PICK ANY WEAPON FRM A DROPDOWN".

- The gun in your hand can be any weapon: `ballistics_data.GUN_ORDER` = street guns, then police duty guns, then
  test guns (.50 BMG). `gun.weapon`, the POG Gun dropdown, `selectWeapon`, `nextWeapon` (keys and arrows) and the
  per-car memory all use it. `selectWeapon` refuses only unknown ids ("unknown weapon: ...").
- POG Weapons, Test tab: a "your gun (in your hand)" dropdown (calls `pog_weapons_gun.selectWeapon`; shown when
  the gun runs, from `uiState().gunWeapon`) and the test weapon of the key binding as a dropdown with the chosen
  round's speed / energy under it (was a clickable list).
- Every choice setting in POG Weapons (squad side, squad gun, Tune tab enums) is a dropdown now instead of a
  button that cycles; weapon ids show their names.

## Pointer only over HUD apps, shot origin from the driver's head on every car (2026-12-11, unit-tested only)

Greyson: "the normal mouse icon still shows when gun out in orbit. it should only show on mouseover HUD apps" and
"the origin of shooting is inconsistent across cars - develop a way to have it consistent across all cars, maybe
based on location of human dummy".

- **Pointer.** Only the HUD page hid its own arrow (CSS); the game's pointer over the 3D view was never touched.
  `adapter.cursorHidden(hide)` (Canvas `setCursorVisible`, as `client/canvas.lua` and the editor's
  `setInteractionCursorHidden` do) hides it every frame the crosshair is the pointer (third-person cursor aim, gun
  out, not over a HUD app, setting `gun.hidePointer`, default on) and shows it again over a HUD app, with the gun
  away, in first person, on foot and when the gun stops. It only shows a pointer the mod hid, and leaves it alone
  while right mouse swings the camera. If the window reports -1, -1 for a pointer the mod hid, `adapter.cursor`
  reads imgui's mouse instead (the editor does the same while it hides the pointer). All unverified in game.
- **Shot origin.** Root cause: 0.40.6 jbeam (`lua/common/jbeam/sections/camera.lua`) renames `camerasInternal` to
  `cameras.onboard` and deletes the old key; the mod read `v.data.camerasInternal` (as vanilla `sounds.lua` still
  does), found no driver's head on ANY car, and placed the gun hand from a guess on the car's box (box centre
  +0.38 m across, +0.40 m up; door glass 0.25 m inside the mirror-wide box). Different boxes gave different
  origins. Now `pog_lib/driver_camera.find(v.data)`: `cameras.driver` (the game's driver seat entry), else the
  occupant seat with `defaultPermissionMode = "driver"`, else the onboard camera named "driver", else the old
  `camerasInternal`. The driver camera sits at the driver dummy's eyes on every vanilla car, so the hand is
  measured from the dummy's head and that car's own door glass (the glass choice used the guess too). The cabin
  gunshot / hit sounds play at that node too (were at the reference node).
- Log: `car N: driver's head from cameras.driver at f .. r .. u .. m, driver glass ..` once per car, or a warning
  "no driver camera ... guessed". Self-test row `gun.eye` (take the gun out once first).

## Report write and crack-past sounds (2026-12-11, unit-tested only)

Greyson's 2026-12-11 perf log (night chase with the helicopter): `weapons.report` in the perf line's "top" climbed
from 0.16 to 1.55 ms over 30 minutes.

- **Finding:** that number is the task's average cost per run (`scheduler.stats().avgMs`), and the task runs once
  every 30 s, so it was about 0.002 ms per frame, not an fps cost. The average climbed as more runs wrote the file
  (31 writes, a few ms each = one short hitch every 30 s while shooting). His report.json was 33 KB: hits 16 KB,
  settings 7 KB (every weapons setting with its description, through `uiState`).
- **Change:** autosave every 120 s (was 30), the newest 15 hits (`REPORT_HITS`), at most 8 car hit models, and
  only the weapons settings changed from their defaults (a `{ key = value }` map); built directly, not through
  `uiState`. Each write is timed (`stats.reportMs`, `reportMaxMs`); a write of 5 ms or more logs
  "slow report write" (at most every 5 minutes). Still written at level end and mod stop.
- **Crack-past:** the crack already existed but was measured from the camera (4 m), so in orbit view rounds
  passing right beside the car (metres from the camera) made no sound. Now a supersonic round passing within
  2.5 m of the player's car box (`NEAR_MISS_CAR_M`, inflated-box test) cracks too, once per round, and the
  player's own rounds never crack (shooter check, besides the 12 m travel rule). Subsonic rounds (the .40 duty
  pistol at 300 m/s, .38) make no crack, as in real life.


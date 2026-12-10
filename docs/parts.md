# POG parts menu

Every car gets a **POG** slot in the vanilla parts editor (Vehicle Config > Parts), with one dropdown per POG
item. Works on vanilla cars, mods built on them and custom mod cars, because no car file is touched.

Status: slot + gap camera (universal mount, sliders, breakable, model) built and unit-tested (2026-12-08). **Not run in game yet**
(`docs/parts/RUN_SHEET.md`). The gun is picked in the HUD, not here: swapping a part respawns the car and
resets its motion (Greyson, 2026-12-08).

## How the slot gets onto every car

Read from the vanilla 0.40.6 Lua (mirror `github.com/wlkmanist/BeamNG_lua`, tag 0.40.6.0.312033):

- Jbeam is loaded only in the GE VM (`jbeam/loader`); the vehicle VM gets the finished data through `jbeam/stage2`.
- The parts editor shows `config.partsTree`, built by `jbeam/slotSystem.findParts`, which walks the `slots2` list
  of every part it gets from `jbeam/io.getPart`, starting at the main part (`slotType: "main"`).
- `slotSystem`, `loader` and `core/vehicle/partmgmt` all call `jbeamIO.getPart(...)` through the module table,
  so wrapping `require("jbeam/io").getPart` reaches all of them. `getPart` decodes a fresh copy each call, so
  editing the returned part never touches the cache.
- `loader.loadVehicleStage1` always adds `/vehicles/common/`, so our parts in `vehicles/common/pog/` are found
  for every car.
- Slot labels come from `getAvailableParts()[part].slotInfoUi` (cached at file parse time), so that call is
  wrapped too; the cached entries are copied, never edited.
- The loader keeps an in-memory bundle cache keyed by config; `loader.onFileChanged` clears it, so a reload of an
  unchanged config picks the slot up.

Pieces: `pog_adapter.installJbeamPartHook` / `uninstallJbeamPartHook` / `clearVehicleBundleCache` /
`vehicleParts` (engine side), `pog_parts_kit` (pure: slot row, labels, catalogue, loadout, jbeam text),
`pog_parts_main` (subsystem: hook on start, off on stop, reads the player car's picks at 2 Hz).

Rejected alternatives: overriding each car's main part file or generating `<car>_mod` files (General Mod Slot
Generator style) conflicts with other mods and misses new cars; hanging the slot under a common part (e.g. the
licence plate) needs a vanilla file override and puts POG in an odd place.

## Items

Generated into `mod/vehicles/common/pog/pog_kit.jbeam` by `luajit tools/make_pog_parts.lua` from
`pog_parts_kit.items()`; `tests/spec/parts_kit_spec.lua` fails while the file is stale.

Greyson's list (2026-12-08; all free for now; only "no plate" gives cops a reason to stop you). On 2026-12-10,
after his first run with the items fitted, he cut the list: window tint (did not show at all), beadlock wheels,
drag pack, dash cams, radar detector, laser jammer, police scanner and Dragy box are gone. Police radio messages
now always show on screen (they needed the scanner before). What is left:

| Item | Notes |
| --- | --- |
| Gap camera | Built (unit-tested): `pog_gapcam_pole` part, 6 Tuning sliders, nodes/beams added by `pog_parts_mount`, meshes from `tools/make_pog_meshes.py`. Camera view `core/cameraModes/pog_gapcam.lua` (wide 115 deg from the pole tip, tipped down 14 deg, mouse look), offered only on cars whose jbeam `cameras` has the `pog_gapcam` entry the part adds. |
| Strobes | Built (unit-tested): choices rear (brake + reverse lights flash 3x left, 3x right) and all (headlights too); key "POG lights: strobes". The vehicle extension `pog_lights` writes the electrics light values each frame after vanilla electrics and before the lights are drawn (`lua/vehicle/main.lua` order). `pog_parts_lights.dazzle(pose)` gives the mild effect on a police driver close behind (0..0.35, within 90 m, facing you); the chase does not use it yet. |
| Blackout switch | Built (unit-tested): key "POG lights: blackout switch" zeroes every outside light value (the list vanilla electrics clears with the ignition off), brake lights included; wins over the strobes. The chase passes it to perception: at night a blacked-out car is seen from 70 m instead of 140 m. |
| Plates | Built (unit-tested): stock, none, QUIET. "None" drops the flexbodies of every part whose slot type contains `_licenseplate` (the test vanilla `licenseplatesSkins.lua` uses), noted as `jbeam/io` hands parts out, matched by each row's `partOrigin` (`pog_parts_plates`). QUIET calls `core_vehicles.setPlateText` after every spawn (spawn = new vehicle data table). Stop reason: the chase reads `pog_parts_main.loadout().plate == "none"` (not wired into the chase yet). Flip plates (unit-tested): the plates stay on the car; while loading, `pog_parts_plates.flipMeshes` stores their mesh names in `pogPlates.meshes`, and the key "POG plates: flip" fades those meshes out/in with `setMeshAlpha` (`pog_parts_flip`, no respawn). Flipped counts as no plates for the chase. Street plates (unit-tested): "QUIET plates" now use our own designs, Lone Star white, blackout and yellow, laid out like Greyson's references (Texas plate picture and Corvette photo: accent-colour frame around a black field, big star cut off at the left, small spaced TEXAS with the state outline, tall plate text, small LONE STAR STATE, four mounting slots), each with the text from setting `parts.plateText` (default QUIET, 8 characters). Designs are 0.40 plate design files (`*.sktemplate.json`, version 3, US 30-15 and EU 52-11) generated from `pog_lib/plate_design` into `mod/vehicles/common/licenseplates/pog/`, star and state outline images `pog_star_<colour>.png` / `pog_texas_<colour>.png` from `tools/make_pog_meshes.py`; applied with `core_vehicles.setPlateText(text, vehId, designPath)`. Decorations dropped (Greyson, 2026-12-09). |
| Plate cover | Built (unit-tested): Smoked / Dark smoked. A glossy box in `#rrggbbaa` is added on top of every format of the car's current plate design (a POG street design, the car's own design, or the level's default) and written to `settings/pog/plates/<level>_<file>_<cover>.sktemplate.json`, then set with setPlateText. Cosmetic: only "no plate" gives the police a reason to stop you. Unverified in game: alpha on a box fill (vanilla uses an alpha colour only in a shadow) and image nodes from a mod path. |
| Run-flat tyres | Built (unit-tested): Tyres "Run-flat tyres". The vehicle extension `pog_runflat` learns each tyre's normal pressure and, once one drops below half of it (bullet leak, vanilla spike-strip puncture, one-beam `deflateTire`), holds it at half for 16 km (counted double above 80 mph), then lets it go flat (`pog_lib/runflat`). Runs after vanilla `wheels.updateGFX`, so it wins each frame. A torn tyre (`deflatePressureGroup`) may not hold air [unverified]. |

## Models

The gap cam model is scripted (`tools/make_pog_meshes.py`, shapes in `tools/pog_mesh_lib.py`): rounded boxes, lathed profiles (lenses, suction cups, knobs, bolts), spheres and tubes with smooth normals; about 1-4.5k triangles per item (2026-12-09, Greyson asked for higher quality). Preview: `/mnt/project-files/parts/previews/pog_models_v2.png`.

## Universal mount (gap cam)

The gap cam needs its own nodes and beams tied to the car's nodes, and jbeam node names differ per car, so this
happens in Lua during loading: after `unifyPartJournal` + `tableSchema.process` (nodes known by name and position)
and before `jbeamOptimization.assignCIDs` ("items cannot be added or deleted afterwards"). `pog_parts_mount` +
`pog_adapter.installJbeamPartHook({ table = ... })`; the part declares a `pogMounts` section (variables resolved by
the loader); new rows start from `vehicle.options` like vanilla `addNodeWithOptions`, beams use link keys
`id1:` / `id2:`, and each mesh's group has 3+ nodes not in a line (flexbody "VX node not found" otherwise).

Layout: a tri-cup suction mount (pair 22 cm apart on the rear edge of the roof, third cup 30 cm ahead on the roof),
a knuckle, the pole tip and a side node by the tip (6 nodes, 15 pole beams). Each cup and the knuckle is tied to
3 car nodes; the tip and side node each get 3 invisible stays to car nodes picked so they pull from different
directions (largest |det| of their directions among the 16 nearest).

Why items fell and spun off in Greyson's run (2026-12-10), and what changed:
- Unstable physics. BeamNG steps physics explicitly at 2000 Hz. The first mounts used 0.1-0.3 kg nodes on
  300-400 kN/m springs with damping 12-15, i.e. 1.2e7-1.6e7 N/m of spring per kg of node, while vanilla's Barstow
  mirror runs at about 8e6 (0.3 kg nodes, 301 kN/m, damping 60). In a small solver of the same kind
  (`tests/support/spring_sim.lua`) every item blew apart; in game the 2.5 kN ties then snapped. Now: nodes
  0.3-0.5 kg, springs 80-150 kN/m, damping 50-60, at most 4e6 N/m per kg (`MAX_SPRING_PER_KG`, checked by a spec).
- Ties to moving parts. Ties went to the nearest car nodes of any part; his log shows the scanner tied to a door
  node (`d14l`). Car nodes whose part name (`partOrigin`) or flexbody group names a moving or detachable part
  (door, hood, trunk, hatch, tailgate, mirror, bumper, glass, lights, wheels, ...; `LOOSE_PART_WORDS`) are never
  used for the spot, the ties or the stays. A car whose names match nothing keeps all its nodes.
- Floppy pole. Held only at its foot, the pole bent with (foot/length)^2 of its springs and almost no damping, so
  the tip swung for seconds after a bump. The third cup and the stays fix that: in the solver the tip moves under
  2 mm at rest and under 1 cm on a hard bumpy road (2 cm at 8 Hz), at every slider setting the spec tries.
- Strength: ties break at 8 kN, stays at 6 kN, about vanilla mirror-to-door strength, so the cam comes off when
  that part of the car is crushed, not from its own weight.

Still unverified in game: the jbeam axis convention (-Y forward), the flexbody rotation order, and that the
solver stand-in matches BeamNG closely enough.

Event: `parts.loadoutChanged` `{ vehId, loadout = { kit = bool, <item> = choice } }`. Setting: `parts.slot`.

Other mods looked at: Beamstick 360 (rear-glass camera mount, 120 deg view, per-car backlight parts for ~10 cars,
no licence stated), Enhanced Dashboard (live RenderView camera feeds, warns about FPS). Their files are not reused
without the authors' permission.

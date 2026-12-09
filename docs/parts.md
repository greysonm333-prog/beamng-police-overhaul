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

Greyson's list (2026-12-08; all free for now; only "no plate" gives cops a reason to stop you):

| Item | Notes |
| --- | --- |
| Gap camera | Built (unit-tested): `pog_gapcam_pole` part, 6 Tuning sliders, nodes/beams added by `pog_parts_mount`, meshes from `tools/make_pog_meshes.py`. Camera view `core/cameraModes/pog_gapcam.lua` (wide 115 deg from the pole tip, tipped down 14 deg, mouse look), offered only on cars whose jbeam `cameras` has the `pog_gapcam` entry the part adds. |
| Dash cam + rear dash cam | Built (unit-tested): `pog_dashcam_front` / `pog_dashcam_both` parts, 2 Tuning sliders per cam, single-node mounts behind the top of the windshield / rear glass (3 breakable ties each). View `core/cameraModes/pog_dashcam.lua` (75 deg, tipped 9 deg, 16 deg while split). With the rear cam, `pog_parts_dashcam` renders the rear cam into texture `#pog_rearcam` (RenderView) only while the dash cam view is active and draws it over the bottom half with imgui, top edge faded in 12 bands (`pog_lib/dashcam_view`). Settings `parts.dashcamSplit`, `parts.rearcamQuality`, `parts.rearcamFovDeg`, `parts.rearcamMirror`. A failed render turns the rear view off for that car until the next respawn. |
| Radar detector | Built (unit-tested): windshield unit (`pog_detector` mesh, mount kind `detector`, 2 sliders). `pog_parts_detector` scans every active, shown pool police car at 10 Hz (`pog_lib/radar_detector`: inside a unit's 25 deg front/rear radar beam it alerts out to 2.2 x the radar range, outside it only weak reflections to 0.9 x) and pushes `PogDetector` to the **POG Radar Detector** app: speed, arrow front/rear/side, Ka band + GHz (stable per unit), 8 bars, beeps from 1.2 s down to 0.09 s apart (WebAudio in the app, unverified in BeamNG's UI). Settings `parts.detectorVolume`, `parts.detectorMute`, `parts.detectorCity` (ignore under 3 bars). |
| Laser jammer | Model only (unit-tested): two heads on the front bumper (`pog_jammer`, mount kind `jammer` = front bumper top). Police use radar only so far; the jammer gets an effect once police laser guns exist. No reference picture yet. |
| Police scanner | Built (unit-tested): handheld on the dash (`pog_scanner`). `pog_parts_scanner` forwards every `chase.radio` call to the **POG Police Scanner** app (frequency, last 6 calls, urgent in red). Greyson (2026-12-09): the chase's on-screen radio messages show only with the scanner fitted; testing switch `chase.radioWithoutScanner` (POG Control: "Radio without scanner (test)"). No reference picture yet. |
| Dragy box | Model only (unit-tested): small box on the dash (`pog_dragybox`); the meter itself is the POG Dragy app. No reference picture yet. |
| Strobes | Built (unit-tested): choices rear (brake + reverse lights flash 3x left, 3x right) and all (headlights too); key "POG lights: strobes". The vehicle extension `pog_lights` writes the electrics light values each frame after vanilla electrics and before the lights are drawn (`lua/vehicle/main.lua` order). `pog_parts_lights.dazzle(pose)` gives the mild effect on a police driver close behind (0..0.35, within 90 m, facing you); the chase does not use it yet. |
| Blackout switch | Built (unit-tested): key "POG lights: blackout switch" zeroes every outside light value (the list vanilla electrics clears with the ignition off), brake lights included; wins over the strobes. The chase passes it to perception: at night a blacked-out car is seen from 70 m instead of 140 m. |
| Plates | Built (unit-tested): stock, none, QUIET. "None" drops the flexbodies of every part whose slot type contains `_licenseplate` (the test vanilla `licenseplatesSkins.lua` uses), noted as `jbeam/io` hands parts out, matched by each row's `partOrigin` (`pog_parts_plates`). QUIET calls `core_vehicles.setPlateText` after every spawn (spawn = new vehicle data table). Stop reason: the chase reads `pog_parts_main.loadout().plate == "none"` (not wired into the chase yet). Flip plates (unit-tested): the plates stay on the car; while loading, `pog_parts_plates.flipMeshes` stores their mesh names in `pogPlates.meshes`, and the key "POG plates: flip" fades those meshes out/in with `setMeshAlpha` (`pog_parts_flip`, no respawn). Flipped counts as no plates for the chase. Street plates (unit-tested): "QUIET plates" now use our own designs, Lone Star white, blackout and yellow, laid out like Greyson's references (Texas plate picture and Corvette photo: accent-colour frame around a black field, big star cut off at the left, small spaced TEXAS with the state outline, tall plate text, small LONE STAR STATE, four mounting slots), each with the text from setting `parts.plateText` (default QUIET, 8 characters). Designs are 0.40 plate design files (`*.sktemplate.json`, version 3, US 30-15 and EU 52-11) generated from `pog_lib/plate_design` into `mod/vehicles/common/licenseplates/pog/`, star and state outline images `pog_star_<colour>.png` / `pog_texas_<colour>.png` from `tools/make_pog_meshes.py`; applied with `core_vehicles.setPlateText(text, vehId, designPath)`. Decorations dropped (Greyson, 2026-12-09). |
| Plate cover | Built (unit-tested): Smoked / Dark smoked. A glossy box in `#rrggbbaa` is added on top of every format of the car's current plate design (a POG street design, the car's own design, or the level's default) and written to `settings/pog/plates/<level>_<file>_<cover>.sktemplate.json`, then set with setPlateText. Cosmetic: only "no plate" gives the police a reason to stop you. Unverified in game: alpha on a box fill (vanilla uses an alpha colour only in a shadow) and image nodes from a mod path. |
| Window tint | Built (unit-tested): None / Light (35%) / Dark (20%) / Limo (5%). Vanilla flexbody rows name each window's glass material (`deformGroup` like `doorglass_FL_break`, `deformMaterialBase` like `pickup_glass`; read from the 0.40.6 game files: pickup, barstow, roamer). `pog_parts_tint` adds `materialOverride { base -> pog_tint_<level> }` to the outer glass of every window row while loading (not lights, not `_int` inner glass, windshield only with `parts.tintWindshield`). Our materials copy vanilla's own tint skin setup (PreMulAlpha, metallic 1, roughness 0.07) with flat textures. Which way the engine honours is unverified: `parts.tintMethod` override / base (`deformMaterialBase`) / both. |
| Drag pack | Built (unit-tested): cosmetic chute bag on a tube frame off the top of the rear bumper (4-node tetrahedron, 3 breakable ties per mount node), 2 Tuning sliders, meshes `pog_dragpack_frame` / `pog_dragpack_bag`. |
| Run-flat tyres | Built (unit-tested): Tyres "Run-flat tyres". The vehicle extension `pog_runflat` learns each tyre's normal pressure and, once one drops below half of it (bullet leak, vanilla spike-strip puncture, one-beam `deflateTire`), holds it at half for 16 km (counted double above 80 mph), then lets it go flat (`pog_lib/runflat`). Runs after vanilla `wheels.updateGFX`, so it wins each frame. A torn tyre (`deflatePressureGroup`) may not hold air [unverified]. |
| Drag beadlock wheels | Built (unit-tested): not in the POG slot but in the normal **Rear Wheels** list of every car with 5-lug rear wheels (`slotType wheel_R_5`): "POG Beadlock Dragger Rear Wheels" 15x10 / 15x12 / 15x14. Each part is the vanilla Alder Dragger rear (`wheel_09a_*_R` in `wheels_R_5.jbeam`, read from common.zip 0.40.6) with the same hub nodes, beam, pressureWheels hub and drag tyre slot, plus a `pog_beadlock_ring` flexbody (machined ring over the tyre bead, r 168-224 mm, 24 hex bolts) whose back face sits on the measured rim lip, and 1 kg more per hub node. Data in `tools/beadlock_wheels.lua`, written by `luajit tools/make_pog_parts.lua` to `pog_wheels.jbeam`; preview `/mnt/project-files/parts/previews/beadlock_15x10.png`. No vanilla wheel is a beadlock, and BeamNG models no bead slip, so the ring is looks plus weight. |

## Models

All item models are scripted (`tools/make_pog_meshes.py`, shapes in `tools/pog_mesh_lib.py`): rounded boxes, lathed profiles (lenses, suction cups, knobs, bolts), spheres and tubes with smooth normals; about 1-4.5k triangles per item (2026-12-09, Greyson asked for higher quality). Preview: `/mnt/project-files/parts/previews/pog_models_v2.png`.

## Universal mount (gap cam, drag pack, dash cams)

To be flush, adjustable and breakable on every car, the item needs its own nodes and beams tied to the car's
nodes near the mount spot. Jbeam node names differ per car, so this has to happen in Lua during loading:
after `unifyPartJournal` + `tableSchema.process` (nodes known by name and position) and before
`jbeamOptimization.assignCIDs` ("items cannot be added or deleted afterwards"). The `onJbeamLoadingPhase1` hook is
too late for that. Plan: wrap `jbeam/tableSchema.process` the same way as `jbeam/io.getPart`, find the mount spot
from the car's nodes (e.g. top of the rear glass), add nodes + breakable beams to the nearest structural nodes,
and set the flexbody `pos` / `rot`. Tuning sliders come from jbeam variables. R&D, unverified.

Built as `pog_parts_mount` + `pog_adapter.installJbeamPartHook({ table = ... })`. The item part declares a
`pogMounts` section (variables resolved by the loader); new node and beam rows start from `vehicle.options` like
vanilla `addNodeWithOptions`. Gap cam: cups 22 cm apart, knuckle, pole mid and tip nodes (10 pole beams, 18 kN), each
cup and the knuckle tied to up to 3 car nodes within 0.6 m (2.5 kN, so the pole snaps off in a crash). Assumptions
to check in game: -Y forward, flexbody rotation order, nodes this light being stable.
In game 2026-12-09 two load bugs showed up and are fixed. First, new beams must use the link keys `id1:` / `id2:`. Plain names reached the vehicle VM unresolved and crashed it in stage2 `processBeams`. Second, each mesh's group needs at least 3 nodes that are not in a line (flexbody "VX node not found"), so the gap cam has a side node at the tip and each dash cam has 3 helper nodes.

Event: `parts.loadoutChanged` `{ vehId, loadout = { kit = bool, <item> = choice } }`. Setting: `parts.slot`.

Other mods looked at: Beamstick 360 (rear-glass camera mount, 120 deg view, per-car backlight parts for ~10 cars,
no licence stated), Enhanced Dashboard (live RenderView camera feeds, warns about FPS). Their files are not reused
without the authors' permission.

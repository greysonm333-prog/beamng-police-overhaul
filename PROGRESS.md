# PROGRESS

## Done
- **Cops no longer spawn in his way (2026-12-11 evening run, unit-tested only):** after the squad test every refill
  had gone in line 29 m behind him at his speed (one off the road into a wall, one standing 5 m ahead of him at
  80 mph); now only while the squad forms, in-line spots must be on the road, fallback only behind a moving player.
  A fresh car placed ahead goes in his lane and leads (drives on ahead at 0.8x his speed) until he catches it,
  instead of taking a cutoff and stopping in his lane (he hit one at 80 mph). Side-road spots dropped.
- **Right-click panning with the gun out + quieter cases (2026-12-11 night, Greyson's playthrough, unit-tested
  only):** the gun hid the game's pointer in orbit (PR 70) and right mouse no longer swung the camera; the pointer is
  now shown while right mouse is down (`adapter.rightMouseDown` = ui_imgui.IsMouseDown(1) [unverified], probe added)
  so the game can take the mouse. `gun.hidePointer` off is the fallback. Case sounds half as loud and after every
  other shot (`CASE_VOLUME`, `CASE_EVERY` in gun.lua). Car hit debris: a round that goes in (or stops) no longer
  throws fast sparks back (they read as ricochets): 1-3 m/s sparks living 0.06-0.13 s, slower paint flakes; the fast
  spray stays for real ricochets (`pog_lib/impact_fx` KINDS.sparkRicochet). Run sheet section T.
- **Gun audio overhaul (2026-12-11, Greyson: "implement everything you said in the doc", unit-tested only; not
  heard in game):** hits sound per car part (`pog_lib/impact_sound` PART map: panel, block, radiator, tank, rim,
  tire, plastic; `_ext` outside, `_int` sitting in the hit car) with follow-ups (`followUps`: the next part a
  round reaches, a cabin hit when it comes through into the car you sit in, glass raining after a shatter, a fuel
  drip; played late from the car VM's pending queue). Your gunshot inside the car: `cab` (all windows up, decided by
  the VM's `passPanes` when fired) or `int` (one open/broken), own loudness `weapons.cabinShotVolume`. New
  subsystem `pog_weapons_audio`: far sounds heard distance/343 s late (`pog_lib/sound_travel`,
  `weapons.soundDelay`; gunshots via the shooter VM's `shot(..., delay)`, car hits via `settings.soundDelay`,
  world hits and squad shots via `playWorld`); ringing ears (`pog_lib/hearing`: whine `hit_ring`, our sounds
  ducked, the game's `g_GameAudioBlur` written every frame by a scheduler render task, which core main now runs
  from `onDrawDebug` = after every extension's `onPreRender`, so after core_sounds' own write; `weapons.earRing`,
  `weapons.earRingStrength`); muzzle light at night (`pog_lib/muzzle_light`, pool of 3 shadowless PointLights,
  60 ms, 7 m, `weapons.muzzleLight`, `weapons.muzzleLightBrightness`); `weapons.worldSound` ui / channel3d /
  emitter (one-shot SFXEmitter, adapter `spawnSoundEmitter{looping = false}`) and the "Sound direction test" tool.
  Gun handling: real CC0 recordings (`tools/import_gun_mech.py`, `pog_lib/gun_mech`): magazine out/in, slide only
  after running dry, shell-by-shell pump loading, pump after each shotgun shot, revolver cases on reload, cases per
  shot, dry trigger, rack on switch; `weapons.handlingVolume`. New adapter call `setAudioParam` [unverified, probe].
  POG Weapons > Test has a "sound" section. Run sheet `docs/RUN_SHEET_ALL.md` section S (S1-S11).
- **Engine-call check + car check (2026-12-11, Greyson's ask, unit-tested only, 2067 tests with PR 72; not run in game):**
  the self-test now runs every adapter function still marked unverified (65 of them; `pog_selftest_calls`, about
  40 probes) and judges each: pass (a readback agreed), ran (no error, nothing to read back), fail, skip. Results
  in `settings/pog/selftest/engine_calls.json`, `selftest calls` lines in beamng.log and the self-test rows
  `engine.unverified` / `engine.<fn>`; POG Control > Tools > Reports > **Check engine calls** runs only that part.
  `tests/spec/selftest_calls_spec.lua` fails when an unverified function has no probe. **Car check**
  (`pog_selftest_carcheck`, Tools > Cops): finds the level's longest near-straight road, spawns each distinct pool
  car there in turn and drives it flat out (vehicle extension `pog_carcheck`, `pog_lib/car_check`: pure pursuit,
  lifts for curves, stops before the end), timed with the Dragy meter (0-60, 0-100 km/h, 1/4 mile) plus top speed
  (reached when it stops rising at full throttle, else a lower bound), then checks the tier order; report
  `settings/pog/selftest/carcheck.json`, self-test row `police.carCheck`. After his run: turn the passed calls'
  markers into `[verified in game 2026-12-..]` from engine_calls.json. Docs: `docs/selftest.md`.
- **Smarter swaps for the 6 cars (2026-12-11, Greyson's ask, unit-tested only):** in a pursuit with eyes on him,
  a fresh car (backup, a straggler's replacement, a respawn) joins ahead of the suspect on his predicted road,
  ~7 s of his driving ahead (150-450 m), facing his way and rolling, or from a side road leaving it, out of view
  (`pog_lib/swap_spots`, `pog_chase_fleet.placeAhead`). A straggler's replacement is asked for at once. Settings
  `chase.swapAhead`, `chase.swapLeadS`; log "fresh car placed N m ahead"; status `placedAhead`. `docs/chase.md`.
- **Chase recorder (2026-12-11, Greyson's ask, unit-tested only):** every chase is saved as a tape
  (`pog_chase_recorder`, format `pog_lib/chase_tape`) to `settings/pog/chase/tapes/chase_NN.json`: 5 Hz player
  pose + throttle/brake/steering/gear, every police car's pose, driver outputs, role, mode, tactic, lights, the
  chase state/level/picture, events (radio, state, gunfire, 911, marks, outcome) and the roads within 400 m of the
  path. `tools/replay_chase.lua` and `tests/support/chase_replay.lua` replay a tape through today's chase code on
  the fake engine (open loop) and report states, role changes, outcomes and log lines, so an in-game bug becomes a
  spec (`tests/fixtures/chases/`). POG Control > Tools "Save chase tape"; settings `chase.recordTapes`,
  `chase.tapeKeep`. Unverified in game: the player-input query and compact JSON writes. `docs/chase.md`.
- **`chase/main.lua` split (2026-12-11, behaviour unchanged, all 1999 tests pass as before):** main was at Lua's
  200-locals limit (2432 lines). Main keeps the tick, the brain's inputs and outputs, outcomes, radio pump, test API
  and lifecycle (913 lines); its state table is the one state object, shared through `pog_chase_ctx` (bound at
  pogStart, plus the small helpers). Glue moved to `pog_chase_fleet` (pool cars in/out), `pog_chase_drive` (one
  unit's driving and lights), `pog_chase_team` (backups, rolling box, commander, police fire), `pog_chase_shots`
  (player gunfire, 911) and `pog_chase_report` (HUD, POG Cops push, pogStatus). New chase logic goes in these or a
  new module, never back into main.
- **Apps and dev tools audit (2026-12-11, Greyson's ask, unit-tested only; untested in game):** POG Control is the
  hub (Home / Settings / Tools): a browser for every setting (grouped tabs, search, changed marked, reset one or a
  tab; `pog_lib/settings_view`) and every test button in one registry (`pog_ui_devtools.register`, groups shown in
  POG Cops too). POG Debug is a live readout whenever it is open (`pog_lib/debug_digest`: fps, Lua memory, cars,
  chase, every unit's role/driver/distance/speed, PIT, race driver, box, helicopter, bullets, costliest tasks,
  warnings); the overlay keeps only its 3D markers. Perf recorder for the long-chase fps drop (`pog_lib/perf_log`,
  `debug.perfLog` chase | always | off, `[perf]` lines in beamng.log, `settings/pog/perf.json`, hints on what
  grew) and a "POG dev: mark this moment" key (`=== MARK n ===`). POG Weapons Tune changes are saved now. Cut with
  Greyson's OK: POG Weapons camera/mouse test fire and the "nearest car" turrets, `weapons.gunSoundFiles` /
  `weapons.impactSoundFiles`, `chase.pursuitDriver` (M2 `aiFollow` / `trail` drivers), 11 finished run sheets moved
  to `docs/archive/run-sheets/`. Run sheet `docs/apps/RUN_SHEET.md` (U4: check typing in Search does not drive
  the car).
- **Police helicopter "Air-1" (2026-12-10, unit-tested only, 39 tests; PR open, not merged):** launched at heat 4
  with a radio call and an alert, ETA 35-55 s, appears out of view, follows beside the car (left-hand orbit when
  it is slow), relays the car into the police picture (`pog_chase_main.airSighting`) and on the radio, searchlight
  of real Nightsun size at night, eight loudspeaker lines, cover breaks its view (25 s hidden loses it), 8 min
  fuel. Not a vehicle: three TSStatic models, a SpotLight, sounds. Vanilla has no helicopter, so the model, livery
  and sounds are generated (`tools/make_heli.py`, `tools/make_heli_sounds.py`). Subsystem `pog_police_heli`,
  logic `pog_lib/heli_crew` + `pog_lib/heli_flight`, settings `heli.*`, self-test row `heli.engine`, POG Cops
  buttons. Design, sources and engine calls: `docs/heli.md`; run sheet `docs/heli/RUN_SHEET.md`.
- **Cop cars by wanted level (2026-12-10, Greyson's picks, unit-tested only, 1804 tests):** no SUVs, no Sunburst,
  no unmarked cars. Patrol (0-2 stars): police Bastion V8 AWD + our `etk800/pog_patrol` (844 Police with the stock
  stage 1 ECU and heavy internals); 3 stars: `bastion/pog_sportgt` (Sport GT drivetrain, limiter off, police
  equipment and Belasco livery); 4-5 stars: `bastion/pog_battlehawk` and `etkc/pog_kc8x` (black, highway lightbar,
  no US livery exists). Configs in `mod/vehicles/<model>/pog_*.pc` built by `tools/cop_configs/make_cop_configs.py`
  and slot-checked against the game's jbeam. Pool 9 (3/3/3), new units come from the best tier the heat allows
  (`pog_police_configs.tiersFor`); stragglers (>350 m, not closing 15 m per 10 s, 12 s, out of view) go back to the
  pool (`pog_chase_straggler`). Self-test `police.fleet`. Design `docs/fleet.md`, run sheet `docs/fleet/RUN_SHEET.md`.
- **POG Cops fleet test tools (unit-tested only):** wanted-stars stepper (`pog_chase_main.setStars(n)`), "car
  behind me" by tier or exact car (`spawnBehind(choice)`, joins as a pinned backup the backup count keeps),
  `solo(choice)`, pool car list and each unit's car/tier in the app. `heat.setLevel`, `pool.slotOf`.
- **Report write and crack-past (2026-12-11, unit-tested only):** the weapons report autosaves every 2 min with the
  last 15 hits and changed settings only (`weapons.report` in the perf line was cost per 30 s run, not per frame);
  supersonic rounds passing within 2.5 m of the player's car crack (was: camera only). Run sheet R1-R4.
- **Pointer and shot origin (2026-12-11, unit-tested only):** the game's pointer hides while the crosshair is the
  pointer in third person (`adapter.cursorHidden`, `gun.hidePointer`); the gun hand is measured from the driver
  camera on every car (`pog_lib/driver_camera`: 0.40.6 has no `camerasInternal`, so every car used a box guess).
  `docs/weapons.md`; run sheet Q1-Q5.
- **Any weapon from a dropdown (2026-12-11, unit-tested only):** the player's gun can be every weapon
  (`ballistics_data.GUN_ORDER`: street, police, test); POG Weapons gets a "your gun" dropdown, the test weapon and
  every choice setting become dropdowns. `docs/weapons.md`; run sheet P1-P3.
- **Firing squad test (2026-12-10, unit-tested only):** `pog_weapons_main.firingSquad` / POG Weapons Fire tab:
  shooters in a line on any side of the player's car (or around it), gun, rounds, rate, spread, distance, shooters
  (`weapons.squad*`), `pog_lib/firing_squad`. Run sheet L17-L19.
- **Tracers + first-person camera fix (2026-12-10, unit-tested only):** `pog_lib/tracers` camera-facing
  depth-tested slivers on every round by default (afterglow on impact, 2 m muzzle cut), replacing the 1-pixel
  debug line that never showed for pistol rounds; gun first person decided by camera mode (`driver`,
  `occupant.*`) via `adapter.firstPersonView`, so looking out of the window keeps the gun. Run sheet L13-L16.
- **M0 (merged, PR 1 + 2):** in-game probe spikes. Key findings in `docs/spikes/RESULTS.md`: cold spawn freezes
  0.4-0.9 s (so police come from a hidden pre-spawned pool), own steering controller is precise (vanilla AI only
  navigates), Vue HUD apps work, remote spike strips work, raycasts are cheap, routing is expensive.
- **M1 core (branch `m1/integration`, unit-tested only):** `pog_core_main` entry point with on/off switch and
  subsystem lifecycle; log, events, config (validated, saved to `settings/pog/config.json`), scheduler (rates,
  budgets, cost stats), seeded rng; `pog_adapter` engine gateway; police config/fleet selection.

- **M1 complete on `m1/integration` (unit-tested only, 511 tests incl. a whole-mod boot test):** hidden police pool
  (activate, then teleport, then verify placement), vanilla police off incl. traffic police, police driver
  (`pog_driver` + `pog_police_drivers`: follow, holdBeside, matchSpeed, stop, aiTraffic), Dragy meter + store +
  PogDragy/PogControl apps, debug overlay + PogDebug app, perf spike (`pog_spike_runner.run("perf")`),
  `pog_core_main.dumpStatus()` -> `settings/pog/status.json`, M0 spike bugs fixed.

- **First in-game M1 run (2026-12-07, PR 3 merged):** mod boots, vanilla police off, pool built 6/6 then 8/8,
  4 Dragy runs recorded, vanilla-police/traffic/OOBB capabilities present. The perf spike ended in a GPU hang
  (D3D12 "GPU stopped responding", DXGI device hung, then 0xC0000374) about 27 s after the pool was ready. No Lua
  error before it; earlier sessions with more spawns did not hang. Treated as a driver/renderer hang; rerun asked
  with a clean NVIDIA driver, `-gfx d3d12 breadcrumbs`, BeamMP off.
- **Fixes from that run (branch `m1/fixes-crash`):** pool waits up to 20 s for the road graph (it is not loaded at
  level ready, so the pool parked next to the player); spike log lines mirror live to beamng.log (a crash lost
  them); Dragy history write moved out of the sample task (22 ms frame), sample budget 1 ms.

- **Perf spike passed in game (2026-12-07, Borderless):** baseline 13.9 ms/frame, about 0.57 ms per active police
  car (r2 0.60, noisy), 8 cars measured, recommended unit cap 6 for a 4 ms budget. Pool placement error <0.1 mm
  over 9 placements (M0: 58-126 m). Driver follow mode drives straight into barriers (no obstacle handling yet).
- **Driver fixes from the in-game Run 5 (branch `m1/follow-trail`, unit-tested only):** follow now tracks the
  target's trail (it aborted on "lateral" ~5 s in, the target frame swings sideways by gap x turn angle in curves);
  pool cars send the size measured at spawn (the spawn box stays where the car spawned, so parked cars sent
  "badDims"); a lateral abort logs its error numbers in beamng.log.
- **Bullet system R&D (branch `claude/project-thread-sfam8a`, unit-tested only, standalone):** GE projectile
  flight (drag + gravity), world hits by raycast, car hits traced in the car's VM against collision triangles with
  a penetration/ricochet model, realistic damage through vanilla paths (slow tyre leaks, glass/light break groups,
  windshield after N hits, fuel tank, radiator/oil pan, engine, tiny dents with a scale slider), node-anchored
  bullet-hole decals, POG Weapons app (Fire/Tune/Hits/Perf), key bindings, report file. Design:
  `docs/weapons.md`; run sheet: `docs/archive/run-sheets/weapons.md`.

- **Run 5 retest fixes (branch `m1/run5-fixes`, unit-tested only):** follow ran 54 s in game before a 13.7 m
  "lateral" abort (likely the trail projection jumping) and a second start began 20 m off the trail. Now:
  windowed trail projection, smooth Hermite start leg from the police car, curve speed cap on true speed, more
  steering lock at low speed, stuck detection. debugDrawer works (ColorF/ColorI are callable objects in game).

- **M2 first chase slice (branch `m2/chase`, unit-tested only):** one patrol unit placed out of view near the
  player; eyes + moving radar; police picture (knowledge); heat/offenses/supervisor; unit brain (patrol, stop,
  pursuit, lost, search, clear, disabled; ticket/arrest/surrender/escape/terminated); simulated radio as
  toasts + PogRadio; vanilla AI goto/follow driver modes and light bar; stuck watchdog and replacement;
  scorecards in `settings/pog/chase/history.json`. See `docs/chase.md`; run sheet `docs/archive/run-sheets/m2.md`.

- **First M2 in-game run (2026-12-07):** patrol spawn, radar stop, failure to yield, pursuit with lost/regained,
  arrest after 72 s (level 3) all worked. Bug: a stuck unit was never replaced (no spot out of view near the last
  known position) and the chase froze in "lost" without a car. Fixed (branch `m2/respawn-fix`): the brain runs
  blind while no car is on the map, failed placements widen the ring, fall back to the player and are logged.
- **POG parts menu (branch `claude/project-thread-s84qln`, unit-tested only):** every car gets a POG slot in the
  vanilla parts editor without overwriting car files (`pog_adapter.installJbeamPartHook` wraps `jbeam/io.getPart`;
  read from the 0.40.6 game Lua). Items so far: gap camera (universal breakable mount added during jbeam loading,
  Tuning sliders, pole-tip camera view) and dash cams (front view; with the rear cam a split screen, rear render
  fading in below the hood), plates (stock / none / QUIET) and a cosmetic drag pack. Tint and the rest are next. The gun stays out of it (a part swap respawns the car), it goes in a HUD dropdown instead. See `docs/parts.md`; run sheet `docs/archive/run-sheets/parts.md`.
  Side fix: `adapter.vehicleSetup` read `config.parts`, which the 0.40.6 loader sets to nil after loading (only
  `partsTree` stays), so Dragy setup keys never included parts; it now flattens `partsTree` (existing Dragy bests
  are keyed under the old setup).
  First in-game run (2026-12-09, etkc) crashed every mount item; fixed in PR 23 (beam link keys `id1:`/`id2:`,
  three non-collinear nodes per mesh group). Overnight 2026-12-09 (unit-tested only): radar detector with the
  POG Radar Detector app (bars, arrow, beeps), police scanner with the POG Police Scanner app (police radio feed),
  blackout switch and strobes (keys "POG lights: ...", vehicle extension `pog_lights` writes the electrics light
  values; chase perception sees a blacked-out car at night from 70 m), models for laser jammer and Dragy box.
  Flip plates: removed 2026-12-11 (Greyson); "no plates" is the only stop reason.
  Police radio messages show only with the scanner fitted (test switch chase.radioWithoutScanner).
  Run-flat tyres hold half pressure for about 10 miles after a puncture.
  Run sheet steps R1-R6, S1-S4, L4-L5, T1-T3.
  Window tint on every car (2026-12-09, unit-tested): Light/Dark/Limo via materialOverride on each window's
  outer glass row (names read from the game files); run sheet W1-W5.
  Beadlock drag wheels (2026-12-09, unit-tested): "POG Beadlock Dragger Rear Wheels" 15x10/12/14 in the Rear
  Wheels list of 5-lug cars (vanilla Dragger physics + a bolted beadlock ring); run sheet B1-B4.
  Street plates and plate cover (2026-12-09, unit-tested): QUIET plates in three own designs (Lone Star white,
  blackout, yellow, like his Corvette photo; text setting parts.plateText) and a Smoked / Dark smoked cover over any plate design;
  run sheet Q1-Q5. Decorations dropped (Greyson).
  **2026-12-10, after Greyson's first run with items fitted** ("they all fall off, spin off, look like crap";
  tint did not show at all): removed window tint, beadlock wheels, drag pack, dash cams (and the split-screen
  rear view), radar detector (and its app), laser jammer, police scanner (and its app) and Dragy box. Police
  radio messages now always show (setting chase.radioToasts; the scanner gate and chase.radioWithoutScanner are
  gone). Kept: gap cam, plates, plate cover, strobes, blackout, run-flats (flip plates removed 2026-12-11). Gap cam mount rebuilt
  (unit-tested + spring solver stand-in, not yet in game): root cause was light nodes on stiff, lightly damped
  springs (about 2x vanilla mirror stiffness per kg) that shook apart in the 2000 Hz solver, plus ties to doors
  and hatches. Now heavier nodes, damping 50-60, a third suction cup, invisible stays from the tip, and no ties
  to moving parts (docs/parts.md "Universal mount"). The older notes above on removed items are history.

- **M3 pursuit AI (branch `m3/pursuit-ai`, unit-tested only, 865 tests):** fast modern fleet (Bastion V8,
  interceptors, Roamer SUVs; slow/odd configs excluded, fastest-config fallback by 0-60/top speed); headlights at
  night (high beams in a chase); road prediction and intercept points (`predict.lua`); per-unit tactics
  (`tactics.lua`: intercept hot at aggression 0.9, race-aggression follow, off-road trail, realistic PIT with
  telemetry results, fallback to vanilla AI when our controller gives up); backup dispatched by radio and placed
  ahead (`squad.lua`), three-car rolling box (lead squeeze), pulling in behind a stopped car offset left;
  driver modes `pit`, `boxLead`, `offset`/`box` flags. See `docs/chase.md`; run sheet `docs/archive/run-sheets/m3_1_pursuit.md`.

- **Mod slimmed down (2026-12-08, unit-tested):** the M0 spikes and probe apps (about 10,000 lines) moved from
  `mod/` to `devmod/`, built as a separate developer zip (`tools/package.py --dev`); the mod zip no longer ships
  or loads them. To re-run a spike or the perf run, install `pog_dev_<version>.zip` next to the mod.
- **Self-test (2026-12-08, unit-tested only, 920 tests):** `pog_selftest_main` + the **Self-test** button in POG
  Control: checks the mod's health, borrows a target car, fires real rounds at door, glass, tyre, light, radiator,
  tank and engine along rays the car confirms on its own hit model, and compares what the game reports before
  and after (tyre pressure, broken glass beams, deform groups). Report: `settings/pog/selftest/report.json` and
  `beamng.log`. See `docs/selftest.md`. New `pog_adapter.resetVehicle` (vanilla reset calls, unverified in game).
- **Moving-car accuracy (2026-12-08, unit-tested only, 936 tests):** `pog_lib/gun_steadiness`; the player's
  spread grows with speed and jumps on bumps, the crosshair gap shows it; setting `gun.movingAccuracy`.
- **Cops react to gunfire (2026-12-08, unit-tested only, 954 tests):** `pog_chase_gunfire`: units that see the
  shooter pursue, units that hear it (by weapon, less with siren) drive hot to a rough position and search, a
  round in a police car is shooting at police; violent offenses (level 3+/5), no call-off, +1 backup at once,
  radio calls. Setting `chase.gunfireReactions`. See `docs/chase.md` "Gunfire".
- **Shot-up cop cars drop out (2026-12-08, unit-tested only, 960 tests):** damage points per round by what it
  broke; at 150 (about four rounds in the engine bay, never tyres alone) the unit pulls over and is replaced;
  hit pool cars are reset before parking. Settings `chase.shotUnitsDropOut`, `chase.unitToughness`.
- **Cops shoot back (2026-12-08, unit-tested only, 973 tests):** `pog_chase_shooting`: only within 20 s of a
  shot the police perceived, eyes on, in range (pistol 45 m, rifle 150 m), clear line of fire, and (Greyson's
  choice) only from a stopped car; pairs, pauses, stress spread. Settings `chase.policeShoot`,
  `chase.policeFireMode` (realistic | action), `chase.policeAccuracy`.
- **Bystanders and 911 calls (2026-12-08, unit-tested only, 984 tests):** `pog_chase_witness`: traffic near
  shots flees / pulls over / honks (vanilla role actions via `pog_adapter.trafficReact`), witnesses call 911
  20-50 s later; a described car books the offense and sends units. Setting `chase.witnesses`.
- **Bullet holes on cars (2026-12-08, unit-tested only, 988 tests):** drawn as small shapes (dark hole, chipped
  ring / glass crack halo) with `utils/debugDraw.drawTriSolid`, node-anchored; settings `weapons.carHoleShapes`,
  `weapons.carHoleOffset`. Research notes in `docs/weapons.md`.
- **Gun picker, one gun per car, wanted row (2026-12-08, unit-tested only, 994 tests):** POG Gun app dropdown
  (`pog_weapons_gun.selectWeapon`, no car reset), per-car gun memory `settings/pog/gun/cars.json` (setting
  `gun.perCar`), wanted stars / ARMED / police state from `pog_chase_main.wanted()`. Run sheet step P13.
- **No-plates stop (2026-12-08, unit-tested only, 997 tests):** a patrol unit within 35 m pulls over a car whose
  POG plates are "No plates" (`pog_parts_main.loadout()`, PR 20; nothing happens without it). Setting
  `chase.noPlateStops`. Run sheet step P14. Test runner failures now name the spec line.

- **Gun run-7 fixes (2026-12-09, unit-tested only, 1077 tests):** arm-out-the-window firing zone (Greyson's markup;
  forward along the car is in, passenger side across the cabin), car asked which windows it has (no glass = clear),
  gunshots rebuilt from near + mid mic tracks with thump and outdoor tail. Run sheet G-A..G-C.
- **Gun run-8 fixes (2026-12-09, unit-tested only, 1086 tests):** tighter front zone + rear-glass shots, inside/
  outside shot cross-fade by lean, louder; 4-line kick crosshair with white/red hit X; windshield shots off target
  fixed (on foot = fire from the camera; aim converges 1 m inside the target car); solid muzzle flash both views;
  depth-tested sparks; range 600 m; lighter car holes (no ring, 40 nearest, 30 m). docs/weapons.md "Run 8",
  run sheet G-D.
- **"1 cop behind me" placement (2026-12-10, unit-tested only):** the test cop came out 140-230 m away on another
  road (in game: the 120 m out-of-view spot never passed, so the 120-240 m fallback ring was used). Now placed in
  line ~3 m behind the player's bumper, same heading, at the player's speed; 10/13/17/22 m if a car is in the
  way; nearest road node within 40 m if a wall is behind. Log: "solo: unit placed X m behind the player".

- **Smarter police shooting (2026-12-10, Greyson's picks 1, 2, 4 + officers in the cars; unit-tested only,
  1723 tests with main merged):** use-of-force ladder (`chase/force.lua`: holstered for traffic, drawn at heat 3, fire after
  shots, a hard ram or two rams, or heat 5; rams on units are now detected and booked; backup arrives with two
  officers and a rifle), aim that starts loose and settles on a held line and is thrown off by swerving
  (`chase/marksman.lua`), fire positions per seat with a safe-line rule that scales with the spread and a
  partner who pulls alongside to fire (`chase/firepos.lua`), all run by `chase/gunfight.lua` (the old police
  fire code left `chase/main.lua`). Driver and partner sit in the police cars as figures (the game's seat
  system). Test button POG Cops > **Officer steps out (test)**: one officer leaves a stopped unit as the game's
  walking figure and fires from cover behind it (`chase/dismount.lua`, vehicle extension `pog_walker`).
  Settings `chase.weaponsFreeLevel`, `forceOnRam`, `alongsideShooter`, `officerFigures`. Self-test check
  `police.officers`. Docs `docs/chase.md` "Smarter police shooting", run sheet `docs/m3/RUN_SHEET_SHOOTING.md`.
  Not built: roadblocks (none exist yet), officers stepping out by themselves, a gun model, tire/engine
  targeting and crack-past sounds (not picked).
- **PIT and close following after Greyson's 2026-12-10 run (unit-tested and simulated only, 1594 tests):**
  first in-game evidence for the race driver and the PIT, from his `beamng.log` / `beamng.1.log`:
  - What ran in game: the race driver drove the lead unit (corridors, gap), PITs started twice, the blockade
    took cover after shots. What went wrong: (1) no PIT in chase 1: `chase.pitNeedsBackup` on (lone unit waits
    120 s), then his saved `chase.armedResponse` was "cautious"; (2) chase 2: "pit pushed" (no spin) and "pit
    alignTimeout" at about 55 mph: `pit` mode was capped at `drivers.maxSpeed` 25 m/s with 4 m/s of closing, so
    the car braked when the PIT began and could not line up, and pushed for 1.2 s at +1 m/s; (3) "slows down
    with me": the gap law's emergency rule braked gently from far back; (4) "no race corridor (noRoute)" 35
    times in two sessions, also 8 m behind him in line: 3 s of game AI each time (cause not found).
  - Fixes: PIT up to 40.3 m/s (90 mph; 45 after shots), from 20 s of pursuit, 8 s cooldown, 8 per pursuit;
    `chase.pitNeedsBackup` default off; `pit` mode fast (`drivers.raceMaxSpeed`), 8 m/s closing, wider line-up
    window, 10 s to line up, push 2.5 s at +2.5 m/s and never on the brake. Gap law by aggression (headway
    0.35 .. 0.12 s, closing share 0.4 .. 0.9), lead gap 4.5 m, emergency only beyond the plan, brake-check
    handling (suspect's braking estimated and fed forward: 2.6-3.8 m kept at 5-8 m/s2 in simulation).
  - Off-road, found by the simulated chase with the closer unit: follows from the road's edge when the suspect
    darts off, told with the next tick (road lookup every tick in a pursuit, corridor at once), "sweep"
    corridor for a unit that is past the turn-off, no corridor back to a crumb it has passed (2.9-3.8 m wide
    of the tracks over 21 timings; before 12-27 m in some).
  - No road route: the unit follows the suspect's tracks (`race.fallback`), and the log lines say where the
    cars were. "PIT ended (...)" log line with speeds and how far the unit was from its place.
  - Run sheet `docs/m3/RUN_SHEET_4.md` (7 runs, 12 min). Not done here: lightbars and small parts falling off
    police cars under fire (bullet damage).
  - Brake-check swerve (2026-12-10, unit-tested + simulated, not run in game): `pog_lib/race_driver` goes
    round a suspect it cannot stop behind, on a side with room and no other car, holds beside it and drops
    back when it drives on (`docs/driver.md`, "Swerve"; `out.swerve`; run sheet 4, run 2).

- 2026-12-11 final weapons fixes (unit-tested only; run sheet RUN_SHEET_ALL section O): gun hand 0.15 m outside the
  driver's door glass the car reports (eyeInfo glassR), level with the head; one hit per window per round
  (vanilla glass has a triangle on each face, so a round counted twice); vanilla rear window "backlight" was
  classified as a lamp lens (cracked on round 1), now glass with weapons.rearGlassHits 4, side 3, sideGlassJ 900;
  seat-swap prompt off on every car within 40 m in outside views (enterSeat_* trigger translationOffset moved
  500 m down, console-tested by Greyson on his car; setting gun.orbitSeatPrompt); muzzle flash about twice the
  size, 60 ms, at least 3 frames, drawn from both faces.
- **Police rounds start at the officer's window (2026-12-11, unit-tested only):** Greyson saw police rounds
  start "in strange places, not close to the driver window". Found in `chase/firepos.lua`: a stopped unit fired
  from a point a metre ahead of the seats, 0.45 m outside the car and above the roof line (an officer standing
  in an open door, but the figures stay seated), and a moving one from 0.25 m past the mirrors. Now every seated
  officer fires from his own window opening (only a partner leaning out to fire ahead is further out); the
  "firing" log line gives the muzzle's place relative to the car. His log was not read (no folder access in
  that thread), so other causes are not ruled out. Note: with a partner aboard, rounds also come from the
  right window, and in realistic mode a driver does not fire while driving.

- **Cops wait, then roll their windows down before firing (2026-12-11, Greyson's run notes; unit-tested only):**
  after the ladder clears them for heat or rams they wait `chase.openFireDelayS` (4 s +/- 1) before the first
  shot; no wait when he shot first. Each seated officer rolls his window down first (pane opened in
  `pog_ballistics.setWindow`, glass faded over 1.5 s; the game has no roll-down animation); up again when guns
  are holstered or the car returns to the pool. Log lines "cleared to fire (...)" and "unit N driver window down".

- **Cop driving after Greyson's 2026-12-11 run (unit-tested and simulated only; run sheet `docs/m3/RUN_SHEET_5.md`):**
  PIT holds the slot behind the target's rear axle (`pitAlong` 0.6) and turns its nose into the quarter
  (`pog_driver_control.pitPushWheel`; contact-model sim spins a counter-steering driver 40-89 mph); spun is judged by
  the target's yaw rate or its heading change since contact. Roles stick: 2.5 s grace before "lost", cutoffs keep
  their node 5 s / 150 m, followers keep their chain. Responders, cutoffs and posts race to their road node on the
  race driver (`pog_chase_racing.driveTo`, at most 2 corridor builds per tick). Squad test
  `pog_chase_main.soloSquad(n)` (POG Cops "4 cops behind me"). U-turn in one sweep where the road is wide enough
  (`pog_chase_corridor.uTurn`, kept until it points back). Off-road and out of sight, the lead races along the
  suspect's tracks to the believed position (`racing.drive` env.blind). Chase "perf:" log line every 15 s from the
  scheduler's frame window (`pog_core_scheduler.frameWindow`, status `framePerf`).
- **Rams, call-offs, roles and arrests after Greyson's 2026-12-11 evening run (unit-tested only; run sheet
  `docs/m3/RUN_SHEET_6.md`):** a ram on a police car is booked only when it is the suspect's fault: not when the
  unit drives into him at more than 3 m/s, or pulls out across his path ahead of him (`pog_chase_force.rams`). The
  supervisor calls off only 1-2 star chases, only after three checks in a row over a much higher tolerance (0.9 /
  0.95), never at 3+ stars, and not at all with `chase.supervisorCallOff` off. Roles: the primary changes only for
  a unit 60 m closer for 6 s, and a loss of sight under 6 s keeps every role (`pog_chase_command`); the brain waits
  4 s (was 2.5) before "lost". Arrest and surrender need an able unit (`pog_chase_arrest`): not crashed (lost 6 m/s
  or more at over 20 m/s2, until it has driven on at 4 m/s for 2 s), not on its side or roof, and not over
  `chase.arrestMaxDamage` (game damage number, `pog_adapter.vehicleDamage` [unverified], 0 = off until the scale
  is measured; logged at every crash and arrest). A forced pursuit (wanted-level button) now starts its episode, so
  the outcome no longer says "after 0.0 s". Self-test row `chase.crashDamage`.
  PIT traffic check loosened (Greyson: "loosen it"; two pushes in his run ended "bystanders" at 85-90 mph):
  `chase.pitBystanders` "loose" (default) counts only a car within 5 m to the side (his lane or the next) and
  about 1 s ahead (at least 12 m); a push under way stops only for one within 4 m and 0.5 s (at least 8 m).
  "strict" is the old rule (3 s ahead across 24 m), "off" ignores traffic.
- **Turn-rounds, PIT data, learned grip, catch-up, off-road ground after Greyson's 2026-12-11 evening list
  (unit-tested / simulated only; run sheet `docs/m3/RUN_SHEET_7.md`):** `corridor.uTurn` no longer refuses
  one-way roads (the router takes them the wrong way when the suspect is behind; 90 "uTurn, oneWay" hand-overs in
  his log); "road index ready" counts one-way roads and those with lanes both ways. Narrow roads: own three-point
  turn (`pog_lib/kturn`, driver mode `kturn`, gear via `controller.mainController.shiftToGearIndex`
  [unverified]; arcade pedal swap guessed and corrected) instead of the game's AI. `pit.contactTrack` logs every
  PIT contact ("PIT contact: ..."). `race_driver` keeps its learned grip scale across stints and raises it toward
  measured cornering; command `catchUp` (util 1.0, full brake share) when a unit is over 80 m behind (off at
  50 m). Off-road: `corridor.groundRoom` narrows the trail corridor beside ditches, drops and steep banks from
  downward rays (`adapter.groundZ`, cached per 1 m cell, 60 new rays per build), setting `chase.raceGroundCheck`.
  Rubber band (Greyson's pick, medium): `pog_lib/rubber_band`; a race-driver unit with sight more than 60 m
  behind (full by 160 m) gets corridor `boost` = setting `chase.rubberBand` (integer 0-100, slider, default 50)
  x ramp; the car is pushed forward on the throttle (up to 2 m/s2 at 100) and down (0.3 g at 100) with
  `thrusters.applyAccel` [unverified] every frame, and the race driver plans on `gripGain`. Settings rows may
  now be sliders (`slider = true` with min and max).
- **Cops crashing into teammates that turn round (Greyson's 2026-12-11 playthrough, unit-tested only; run sheet
  `docs/m3/RUN_SHEET_8.md`):** replaying chase tape 3 showed every cop-on-cop crash was a racer at 20-36 m/s
  hitting a teammate turning round across the road (U-turn sweep, three-point turn or the game's AI). Two root
  causes, no extra spacing (his call): (1) the race driver saw each car as `width` wide with only its
  along-road speed, so a car broadside (about 5 m across) looked 1.9 m wide and a pass 0.8 m off it was planned
  into it. `corridor.obstacles` now turns the footprint by the car's heading (`hx`, `hy` from `pose.dir`) and
  widens it by 1 s of the car's sideways motion, shifted the way it moves. (2) A unit turned round without
  looking. `corridor.turnTraffic` finds a moving car that will be within 10 m in under 4 s (200 m look); the unit
  stops in its lane (`r.kind = "waitTurn"`, log "waiting for car N (D m, S s away) to pass before turning
  round"), looks again every 0.5 s and turns anyway after 10 s. Both `drive` and `driveTo`.
- **12 fps spike in the same run:** not our Lua (1.6 ms a frame, max 6.1) and not physics (sim time kept pace).
  Frame-locked 30 fps windows start each time a helicopter arrives (news heli, police heli); suspected render
  cost of the helicopters, handed to the helicopter thread to confirm.
- HUD app dropdowns and typing (2026-12-11, Greyson: "the dropdowns dont work, and i cant type/edit values" in
  every POG app; unit-tested + headless jsdom click/typing checks, untested in game). Causes: a native `<select>`
  never opens in the game's off-screen browser, and text/number boxes get no keys unless the app calls the
  engine's `setCEFTyping(true)` on focus (what the game's own `bngLinkInput` / `BngTextInput` do); also, live
  re-renders wrote the old value back into a box while typing. Each app (PogControl, PogWeapons, PogGun) now has
  `makeFields`: `dropdown` (button + rows, one open at a time, closes on a press outside) and `box` (keyboard via
  new `adapter.setTyping` [unverified, self-test probe], draft kept while focused, commit on Enter/blur, Escape
  reverts, lets go on `CEFTypingLostFocus`). The settings slider keeps its dragged value too. Run sheet
  docs/apps/RUN_SHEET.md U4-U4c.

## Next
- **Aiming and gun FX fixes from the 2026-12-10 evening run (2026-12-11, unit-tested only, 1822 tests):** the
  third-person crosshair is drawn by the game every frame at the pointer (`pog_lib/crosshair`,
  `adapter.drawScreenShapes`, `gun.gameCrosshair`); normal pointer and no shots over HUD apps
  (`adapter.mouseOverUi`); centre dot back (`gun.centreDot`); passenger window reaches further forward
  (`WINDOW_FWD` 0.90); shots start closer to the door (`ARM_OUT` 0.17); "on foot" view label; ricochets held down
  close up and a `ricochet_heavy` sound for rifles. Not changed: right-click pan delay (not the mod's), seat-swap
  prompt in orbit (no per-trigger switch in the game's Lua; needs an in-game probe). `docs/weapons.md` last
  section, run sheet section N.
- **Third-person cursor aim (2026-12-10, unit-tested only, 1776 tests):** in third person the crosshair is the
  mouse cursor and rounds go at whatever is under it, with the first-person window rules (`drive_aim.cursorRay`,
  `drive_aim.thirdPersonMode`, `adapter.cursor` / `cameraTurn`, `gun.cursorAim`); right mouse swings the camera
  and hides the crosshair; `gun.firstPersonOnly` now defaults off. Root cause found for the old "janky"
  third-person aim: every view counted as first person since run 4 (1/0 bug). Self-test row `gun.cursor`.
  `docs/weapons.md` last section, run sheet `docs/RUN_SHEET_ALL.md` section M.
- **Car bullet holes removed, POG Weapons app cleaned up (2026-12-10, unit-tested only):** the drawn car holes
  (debugDraw triangles on the physics mesh) cost ~40 fps after 10 shots, floated or sank, and showed window halos on
  panels; they are gone with their settings, the decal test buttons and textures. Wall/road holes stay. Real car
  holes = painted-in route (`docs/spikes/paint.md`). Details at the end of `docs/weapons.md`. Run sheet L11-L12.
- **Police lightbars and small bolt-on parts stay on; no spark particle on metal hits (2026-12-10, unit-tested
  only):** `pog_lib/vehicle_hits.markBoltOns` marks every node of a bolt-on piece (nodes joined by beams
  without a breakGroup, held only by light/mirror/antenna/siren breakGroups, not the car's largest piece,
  <= `BOLT_ON_MAX_NODES` 40) as fragile, so dent kicks never tear its mount. The car VM no longer adds the
  game's BNGP_1 spark particle where a round hits metal (Greyson: "remove that"); drawn debris stays.
  Checked on the police Bastion/Roamer jbeam (lightbar itself is in common.zip, not read). Run sheet L9-L10.
- **Fixes from Greyson's first run of the 2026-12-09 build (2026-12-10, unit-tested only, 1611 tests):**
  rounds no longer break lights and mirrors off (lens deformGroup only, `model.lens`; dent kicks skip fragile
  nodes); side windows stand `weapons.sideGlassHits` (6) rounds, holes first, spiderweb from the third;
  new muzzle flash (`pog_lib/muzzle_flash`, 32 ms star burst, `gun.muzzleFlashSize`); the gun is put away
  outside first person (`gun.firstPersonOnly`) and comes back in first person; `pog_adapter.cameraInside`
  now reads the game's 1 / 0 answer (it was always "inside"). Details in `docs/weapons.md` (last section),
  run sheet `docs/RUN_SHEET_ALL.md` section L. **Planned later (Greyson): a separate third-person shooting
  system.**
- **Bullet damage overhaul, picks 5 and 6 (2026-12-09, unit-tested only, 1576 tests):** impact feel = debris
  off car hits (`pog_lib/impact_fx`: paint flakes in the car's colour, sparks, glass bits; `weapons.carImpactFx`)
  and the mod's own synthesized impact sounds (`pog_lib/impact_sound`, `tools/make_impact_sounds.py`, 21 files;
  cabin version inside the car that is hit; `weapons.impactSoundFiles`). Police rounds on the player's car get
  softer damage rules (`pog_lib/hit_tuning`, `weapons.policeDamage` light/normal/full: slow tyre leaks, slow
  fuel leak, radiator and oil pan hold one hit, engine 30 %), hit lines for the driver, event
  `weapons.playerHit`, test volley `pog_weapons_main.policeTest()`. Self-test row `car.impactSounds`.
  Run sheet `docs/RUN_SHEET_ALL.md` section K. The sounds have not been listened to by a person yet.
- **Bullet damage overhaul, step 1 (2026-12-09, Greyson picked "painted into the car's paint"):** holes are to be
  baked into the body paint texture with the game's livery engine (C++ `DecalProjection`, the Dynamic Textures
  paint design every vanilla car ships). Throwaway test tool `pog_spike_runner.run("paint")` (devmod spike,
  unit-tested only, every engine call `[unverified]`): stamps hole rows and clusters on the player car and a
  sheriff Roamer, times bakes and frame cost, saves `spike_results/paint.json`. Run sheet `docs/spikes/paint.md`.
  Waiting on Greyson's in-game run; the real feature gets a design doc after the numbers are in. Engine limits
  found: no runtime mesh cutting, dents only at jbeam node spacing, no vanilla body damage texture, livery has
  no dynamic normal map and covers painted panels only (glass, lights, trim need another kind of mark).
- Greyson runs `docs/archive/run-sheets/m3_1_pursuit.md`; tune PIT/box/aggression from the log.
- **Pursuit commander (2026-12-09, unit-tested only, 1084 tests):** after Greyson's run (cops matched his speed,
  traced his path, crashed into each other; his saved `pursuitDriver = "trail"` had disabled the pro driver):
  `chase.pursuitDriver` is session-only (`spec.session`, never saved, dropped from old files); `pog_chase_command`
  gives roles (primary presses with vanilla chase mode, secondaries follow police cars in a chain, cutoffs to
  intercept nodes on other likely routes from `predict.routes`, posts on exits in a search); aggression 0.75.
  Run sheet `docs/archive/run-sheets/m3_2_commander.md`.
- **Cop test tools, siren delay, silent approach (2026-12-09, unit-tested only, 1093 tests):** POG Cops app
  (one-on-one sedan behind you with no backup, spawn/remove cops, wanted, backup/aggression/PIT/box switches,
  unit list); lights/siren after 0.8-2.2 s; units sent to unseen gunfire approach dark until contact; hearing
  ranges cut (handgun 500 -> 300 m); commander intercepts cached per route refresh. Lag with several cops close
  is mostly the cars' own physics/AI (our chase tick stayed ~1 ms with rare 4-9 ms spikes in his log).
- **Race driver for police cars (2026-12-09, unit-tested only, 1240 tests):** the primary and secondary units
  no longer use the game's ramming `chase` mode or speed-matching `follow`. `pog_chase_corridor` gives each of them
  the road (route to the suspect, its predicted road beyond, widths, walls, other cars, speed caps at junctions
  the suspect could still turn off at; its tracks when off-road); the car plans a racing line through it and
  drives it at the grip limit (`pog_lib/raceline`, `pog_lib/race_driver`, driver mode `race`, inputs like the
  game's AI). Game AI remains the fallback (turn-rounds, no road, intercept/cutoff/post/search legs).
  `chase.raceDriver` (on) switches it. End-to-end town chase spec on a simulated tyre-limited car
  (`tests/spec/race_chase_spec.lua`). Run sheet `docs/archive/run-sheets/m3_3_race_driver.md`. Docs: `docs/chase.md` "Race driver",
  `docs/driver.md` "Race mode".
- **Boxing in a slow or stopped car (2026-12-09, unit-tested only, 1288 tests):** `pog_chase_contain` predicts
  whether the car will go forward or back (movement, walls, where the police are, "just backed up") and gives
  units slots: across the nose, rear bumper, driver's side, cover; head-on units stop nose to nose; units crossing
  its side stop instead of driving into the door; an armed suspect gets the same box (cover at 22 m only under the
  cautious armed response). Slots are approached
  at 2.5 m/s at most (driver command `closing`); `boxLead` can now pull round a standing car and stop angled across
  its nose. `chase.containEnabled` (on). Docs: `docs/chase.md` "Boxing in".
- **Police shooting logic, round two (2026-12-09, unit-tested only, 1301 tests):** fire team (the two nearest
  officers who can shoot; the rest cover), no shots at a car that drives away once it has stopped shooting,
  magazines and reloads; units hold cover 22 m back when an armed suspect stops.
  `chase.policeFireTeam` (2). Greyson's rule kept: `chase.policeFireMode = realistic`.
- **Armed response (2026-12-09, unit-tested only; Greyson: cops that back off after a shot are less fun):**
  `chase.armedResponse = aggressive` (default): after shots units stay on the bumper, PIT sooner (up to 70 mph,
  no wait for backup) and may still form the rolling box. `cautious` = the first design (30/45 m back while the
  suspect drives, no rolling box, no ramming chase mode), under which a PIT never started.
  Stopped and armed (Greyson: "block in my car then while I'm trapped they shoot"): the normal box, the two
  nearest units fire from their slots while the suspect is a threat (shot perceived in the last 20 s), and no
  arrest or surrender during that time (before, a stopped shooter was "arrested" after 5 s). Police rounds pass
  police cars (`ignoreIds`), and a police car blocks a line of fire only where the line goes through it.
  Greyson plans player damage from police rounds later (idea 4).
- **PIT only when it is realistic (2026-12-09, unit-tested only):** `pog_chase_pit` allows a PIT only with room
  to spin on the side of the push (level rays now and ahead), no bystander's car near, a vehicle a patrol car can
  turn, 18-45 mph (70 mph after shots), a suspect that is not weaving, and a second unit within 200 m to pin the
  car (`chase.pitNeedsBackup`, not needed after 2 min). It picks the side (room; else the right, so the car spins
  to the roadside). A running PIT is called off for a wall, a bystander, or a car that slows to a crawl. After a
  spin the blockade boxes the car in at once, even while it slides. `pogStatus().pit`. Run sheet 3, runs 13-15.
- **Off-road chase (2026-12-09, unit-tested and simulated only):** three simulated field chases
  (`race_chase_spec`: cutting a corner across a field, open country, a cop that starts 140 m away at 70 mph)
  found and fixed: the cop overshot the place where the suspect left the road by 80 m (now it takes the tracks
  as soon as the car is clear of the road and heading away), swung 13-33 m wide of the tracks (shallow merge),
  spun when it turned onto tracks at speed (eased caps; stays on the road or runs straight on until slow
  enough), and had no way to tracks that begin in a field (road to where it passes them, then a slow leg
  across). New: `pog_chase_predict.exits` tells the cutoff units which road an off-road suspect is heading for.
  Run sheet 3, runs 5 and 16.
- Greyson runs `docs/archive/run-sheets/m3_2_commander.md` (commander roles); tune from the log ("role:", "tactic:").
- Greyson runs `docs/archive/run-sheets/weapons_polish.md` (self-test, moving accuracy, car holes, gunfire reactions,
  shot-up units, police return fire, bystanders/911, gun picker); tune from the log. Later: felony-stop distance (units
  keep back from an armed suspect), player injury (idea 4, not picked yet).
- Still open from his M2 notes: honking reaction / sound-based detection; stop triggers for red lights and
  off-road driving (speeding exists).
- Later: roaming simulated units, rolling roadblocks and spike strips deployed ahead, radio HUD app, chase
  scorecard popup, near-miss/wrong-way risk, lights-off perception, learned tuning (research).

## Greyson's notes from the first M2 run (2026-12-07, to finalize in the next planning thread)
- Bug: the police car never showed lights during stop/pursuit. Fixed in PR 12 (wrong function name).
- At an arrest the car should pull over to the side of the road / position itself, not just stop. (M3: pulls in
  7 m behind, 1 m to the left; unit-tested only.)
- Honking gets no reaction. Later: sound-based detection (noise makes nearby officers glance your way, then spot).
- Stop triggers: not signalling should NOT trigger a stop. Speeding, running red lights, driving off the road
  (and similar serious offenses) should lead to a stop/chase.

## Greyson's wishes (2026-12-07, planned, not built)
- **Police AI quality is the top priority** of the project.
- **Fast, modern police cars** (Charger-style sedans, fast SUVs; no slow 2010s fleet): M2/M3 unit roster work picks
  the fastest vanilla police configs (check which exist in 0.40.6 via the config list) and tunes them; the
  pursuit speed caps rise once the drivers are validated at speed.
- **Neural-network chase AI:** research item after M3. Plan: rules/utility AI with tunable parameters now, record
  chases (telemetry), then consider learned tuning or a learned policy from the recordings.

## Ideas from Greyson's Gemini review (2026-12-10, noted, not built)
- **Armored / armed SWAT interceptors** at the top heat levels (4-5): heavier weapons, much more aggression.
- **Two gadget categories:** realistic and arcade (trunk spike dispenser, RPGs, slippery liquid ...); arcade is a
  possible Patreon selling point.
- **Free "Lite" vs paid "Full" builds** from one codebase (feature flags, two zips): parked by Greyson until the
  mod works; the gameplay split itself is undecided.
- Next aiming steps after cursor aim: per-zone accuracy and open-top cars for the window rules; bullet holes stay
  on the painted-in route (Gemini's node-pinned quads = the drawn holes removed in PR 44).

## Decisions
- Teleport pool cars only while active: M0 showed `setPosRot` on an inactive car does not stick (58-126 m off);
  the 10-15 m "errors" on other paths were the car driving away before measurement.
- Vanilla traffic police: our hook `onTrafficSpecialVehiclesProviders` runs after `gameplay_police` (hooks run
  in name order) and unregisters the "police" provider; plus a sweep removing any traffic car with role police.
- Bullets: hitscan-style GE projectiles + per-car triangle tracing instead of physical jbeam bullet nodes (gun mods
  that use nodes lag at a few hundred rounds); default damage "Realistic" (Greyson), `weapons.dentScale` to exaggerate.
- Dragy: mph first, km/h second; compact meter + timeslip popup; bests per car setup (model + parts + vars hash).

## Known bugs / unverified
- Gun audio (2026-12-11, unverified in game): whether a partial `g_GameAudioBlur` muffles partly (it may be 0/1
  only); whether GE `playOnce` accepts the "AudioDefault3D" description and places it; whether one-shot file
  SFXEmitters play at all (the heli's looping ones are also unproven); PointLight lumens for the muzzle light.
- Helicopter, first in-game run 2026-12-10 evening (log read 2026-12-11): the self-test row `heli.engine` PASSED in
  game three times (model, rotors, searchlight and a sound were created, moved and removed). It launched 11 times
  but reached him only once and was removed 5 s later by "remove all cops", so the loudspeaker never spoke. Fixed
  (unit-tested only): a disabled lead car no longer calls it off and relaunches it with a new ETA, a chase must
  stay over 6 s before it goes home, and a loudspeaker line that played was logged as "loudspeaker sound failed:
  <length>" (the sound's length taken for an error). Every line is now logged ("loudspeaker: pullOver ..."), and
  the POG Cops "Loudspeaker (test)" button plays a line even with no helicopter in the air.
- Helicopter, Greyson's feedback 2026-12-11 ("GREAT work"): the searchlight trailed him at highway speed (he
  was at the front edge of the spot). Now it aims at where the car will be (position carried forward every frame,
  plus speed x the operator's lag and 0.1 s more): about 5 m ahead of the car's centre at 78 mph instead of 13 m
  behind (unit test). The rotor fades in over 4 s after it appears and out over 6 s as it leaves; a leaving
  helicopter is only removed once quiet. Unit-tested only.
- Helicopter sound, Greyson 2026-12-11 11:44 AM CT: "police heli sound too quiet". Files about 7 dB (rotor) and
  5 dB (loudspeaker) louder at the same peak (smooth limiter in `tools/make_heli_sounds.py`), full volume within
  220 m / 260 m instead of 130 m / 150 m, `heli.volume` default 1 (was 0.7, max now 2), first person x0.85 (was
  x0.7). Beside the car: about 12 dB louder rotor, 8 dB louder loudspeaker. Not heard in game yet.
- Helicopter frame rate at night, Greyson 2026-12-11 ("fps really bad at night with heli and lights"): his log
  shows about 55 fps before the searchlight and 22-30 fps from the moment it came on (our Lua stayed at 0.8 ms a
  frame, so the cost is rendering). The light cast shadows (a shadow map rendered every frame) out to 1500 m.
  Now: no shadows by default (`heli.lightShadows`), range 450 m (2.5 x the stand-off when flown higher). Expected
  to remove most of the drop; not measured in game yet.
- Helicopter: every engine call is read from the 0.40.6 game Lua but none has run in game: the mod's materials
  loading (`loadJsonMaterialsFile`), TSStatic + `setPosRot` with `quatFromDir`, SpotLight fields and aiming,
  flares, `playOnce` source ids (`setVolume`, `stop`). Unknown: whether trees block its sight ray; how the model,
  the searchlight brightness and the synthesized voice come across in game.
- Helicopter rotor SILENT in game 2026-12-11 evening (PR 76 SFXEmitter fileName mode: created, no error, no
  sound; the loudspeaker played). Fix (unit-tested only): default `heli.rotorSound = auto` = a 3D SFXSource from
  `Engine.Audio.createSource("AudioDefaultLoop3D", file)`, moved with setTransform 6 m from the camera towards the
  helicopter (engine pans, our volume model), isPlaying checked after 1.5 s, else the proven 2D chunks. Engine-call
  probe for createSoundSource / moveSoundSource / soundPlaying / deleteSoundSource. Weapons' optional "emitter"
  world-sound mode uses the same silent emitter path.
- Helicopter launch stall (his 12-11 evening log: "heli.crew took 79 ms" / "news.crew took 79 ms" at each launch =
  "Importing COLLADA: pog_heli.dae" etc.; the shape was imported again for every flight because the models were
  deleted after each one). Now both helicopters build their models hidden 3-4 s after the level is ready and only
  hide them (and switch their lights off) between flights; they are deleted at level end. Unit-tested only.
- Helicopter fps by day (his 12-11 evening run, another thread's reading): fps dropped to a 30 fps lock within
  seconds of each helicopter arriving, Lua 1.6 ms. Suspect only. Change: the position lights (3 PointLights with
  flares per helicopter) are switched on only at night. Unmeasured; next run: compare fps with and without
  helicopters by day (POG Cops buttons), `news.enabled` off.
- Helicopters, Greyson 2026-12-11 12:38 PM CT ("ADD direction to rotor sound high priority" + "a news helicopter
  at high heat that never helps the police"), unit-tested only: (1) rotor sound with a direction is now the
  default (`heli.rotorSound = emitter`): an SFXEmitter in its file mode moved onto the helicopter every frame, the
  way vanilla `core/audioForest.lua` / `core/audioRibbon.lua` move theirs (read in his game Lua; the file mode
  itself is used by no vanilla code, so it may be silent: fallback `chunks`, self-test row notes a failure).
  (2) TV news helicopter "Sky 24 News" (`pog_police_news`, `pog_lib/news_crew`, settings `news.*`): heat 5 held
  15 s, arrives 50-90 s later, films from 230 m up off the car's left, one low-priority dispatch call, never
  relays, no light or loudspeaker; white/blue livery from `tools/make_heli.py`. Shared aircraft code moved to
  `pog_police_aircraft`. Run sheet H14, H16, H17.
- 2026-12-11, ROOT CAUSE of "no race corridor (noRoute / uTurn)" right behind the suspect (in his logs since
  2026-12-10; 25 times + 14 "no way by road" in the two sessions of the evening of 12-10): the game's road
  graph keeps every link on one side only (`map.lua` `convertToSingleSided()`, checked in game Lua 0.40.6;
  his log: 8482 nodes with 9227 link entries, about one per road instead of two). `pog_chase_roads` read
  them as two-sided, so every road could be followed in one direction only: routes, predicted paths,
  cut-off points and spawn headings were all built on half a graph. Fix: the index fills in the missing
  side (`mirrorLinks`; log "road index ready: N nodes, M roads between them (K stored on one side only)").
  Unit-tested (the corridor test fails without it in one direction of a road, as in game); NOT run in game.
- 2026-12-11: "the cop always falls super far behind" in the same car (Greyson, in game). His PC could not be
  reached for the log, so the cause is from simulation and code, NOT confirmed in game: race driver never on
  full throttle and capped at 60 m/s; on tracks beside the map's road (his highway lane) capped near 40 m/s
  by the corridor's end and sent to the map's road 45 m behind; the 25 m/s follow controller behind a faster
  off-road suspect. Fixed and simulated (`docs/driver.md`, "Keeping up"). Still open: time on the game's AI
  after "no race corridor" (3 s each) and "driver gave up" (8 s); the new "dropping back" log line shows
  which of these it is in his next run.
- 2026-12-10, in game: Greyson heard a siren for a split second when units came to his shots on a silent
  approach. His log shows no light bar switching on for the lead unit in those moments, so it was not the
  silent-approach logic. Cause found in the code (NOT confirmed in game): a car going back to the hidden pool
  was deactivated in the same frame it was told "lights off", and a deactivated car runs no Lua
  [unverified engine behaviour], so a siren left on sounded again when the car was next taken out, until the
  command ran. Fix (unit-tested): `pog_police_pool` keeps a parked car active for 3 frames after
  `adapter.lightbarOff`, and checks again when a car comes out, before it is shown. If a car still comes out
  lit, beamng.log says "came out of the pool with its light bar still at N" (`pogStatus().wokeLit`).
- 2026-12-10, in game (main + PR 46): a cop placed 8 m behind the player on the West Coast highway swerved
  right into the wall at every speed (8 spawns in his beamng.log, each ended turned round 6-7 m off his
  tracks). Cause, reproduced in `tests/spec/race_chase_spec.lua`: his lane lay outside the road as the map
  knows it (logged "suspect off-road"), the unit got a corridor along the map's road and the race driver
  went for it at full lock, across to its far side. Fix (unit-tested + simulated, NOT run in game): a unit in
  line right behind a suspect that drives beside the map's road or along its edge gets the suspect's own
  line as its corridor (`pog_chase_corridor` "in its wheel tracks", log line "in the suspect's wheel
  tracks"). Still open: the race driver's line planner swings a car that starts outside its corridor's
  driving width across to the far side (4 m from 0.5 m outside, more from further out); why the map's road
  does not cover that highway lane (edge positions `inPos`/`outPos` in map.lua are not read by our index).
- Police shooting rework (2026-12-10): nothing has run in game. The seat figures use
  `gameplay_seatOccupants` and the officer on foot uses the vehicle `unicycle` with its `playerController`;
  both were read in the installed game's Lua (0.40.6) and never called by us in game. The aim and ladder numbers
  are first guesses to tune from a run. While an officer is on foot his walking figure is a vehicle to the rest
  of the mod (the self-test may pick it as its target car; the player's rounds hit it without effect).
- Off-road chase: simulated on flat ground only. The cops know nothing about ditches, slopes, water or rocks
  beside the suspect's tracks: they keep within 3 m of the tracks, and the one leg across unknown ground (to
  tracks that begin in a field) is driven at 10 m/s after one level wall ray.
- Race driver: ran in game once (Greyson, 2026-12-10, before the fixes above; nothing after them has run in
  game). A brake check harder than the patrol car can brake ends in a swerve round the suspect where a side is free
  (simulated only), else in a touch. Why the
  game's road graph gives `noRoute` for a unit right behind the suspect is unknown (it follows the tracks
  meanwhile). Known limits: the line at a junction does not swing fully out-in-out; the gap
  behind a hard-braking suspect shrinks to about 3 m.
- Stuck cars abort to stop and report ("stuck"); there is no recovery manoeuvre (reversing is unverified in
  game). The chase replaces a stuck unit out of view instead.
- Display: alt-tabbing out of exclusive Fullscreen (D3D12) hung the GPU on Greyson's PC twice; use Borderless.
- Every vehicle spawn logs `Camera switched to "orbit"`; check in game that the player's camera/vehicle focus is
  not moved by pool spawns. Renderer logs "bindless material cbv array exhausted (8192 slots)" with many cars
  (also seen in sessions without the mod's pool; watch it if hangs repeat).
- Unverified in game: `getAllVehicles`, `removeTraffic`, `unregisterSpecialVehicleProvider`, debugDrawer
  signatures, `core_vehicle_manager.getVehicleData`, `be:getObjectOOBBHalfExtentsXYZ` axis order,
  `ai.setMode("traffic")`, siren audio. Driver validated only up to 18 m/s in M0 (cap 25 m/s).
- Bullet system, first in-game run (2026-12-07): flight, world hits, world FX and the report work in game. Car hits
  crashed in the vehicle VM (module path clash, fixed: `lua/common/pog_lib/`), the draw task died on a bad colour
  argument (fixed), tracers were off and there was no gunshot (fixed, placeholder sound). Not re-tested yet; decal
  visibility unconfirmed (Decal test button). See `docs/weapons.md`.
- Bullet refinements (2026-12-08, unit-tested only): pooled world FX emitters, impact/ricochet/near-miss sounds
  (non-positional, distance-scaled), recoil bloom, holes removed with broken glass/lights, penetration calibration
  spec.
- Bullet run 2 (2026-12-08, in game): car hits, world decals (test decal), sounds and tracers work. Bugs found and
  fixed (unit-tested only): hidden emitters kept emitting (now stopped + parked), windows never broke (vanilla
  side glass is beams on the door, now detected; splinter then shatter by energy), same impact sound for all
  surfaces (vanilla glass events), holes too big, no dents (new `smallDents`), report only at level end
  (autosave 30 s). Open: whether decals draw on cars at all (Car decal test button, run sheet step 0a).
  Decisions: tyres keep the realistic slow leak; player shooting/police integration is brainstorm only.
  Next: Greyson's retest of `docs/archive/run-sheets/weapons.md` (step 0a first).
- Bullet run 3 (2026-12-08, in game, PR 15 build): small dents work; decals do not draw on cars (car holes need
  another approach: livery bake or vehicle `addDecal`, open). ETK 800 doors/roof rails acted as glass and tore
  apart, windows never crazed, trunk taillights indestructible. Fixed (unit-tested only): panes from brittle glass
  beams only (node cap fallback), no beam breaking for glass (crazed material via `triggerDeformGroup`, shatter =
  meshes hidden with `setMeshAlpha`), deformGroup-only lights are components. See `docs/weapons.md`.
- Player gun from the car (2026-12-08, unit-tested only): `pog_weapons_gun`, `pog_lib/aim`, POG Gun app, keys.
  Centre aim with a dynamic reticle (recoil moves the reticle), own-car line-of-fire colours, window fade
  buttons, ammo/reloads, muzzle flash, quiet brass. Not built: camera kick, ear ringing (both off per Greyson),
  police heat jump (chase can use `weapons.shot` with the player's `shooterId`). Run sheet: "Gun from your car".
- Bullet run 4 (2026-12-08, in game, PR 16 build): doors fixed, side glass breaks, per-mesh `setMeshAlpha` and
  `cameraMouseRayCast` work in game. Reworked (unit-tested only, 803 tests): vanilla-looking glass (windshield
  spiderweb material on the first hit, `breakBreakGroup` shards on the second), line-of-fire rules in both views
  (windshield = grey, no shot), gun out/away key with left-click fire, one fire path with ammo and rpm limit, car-owned
  window state, third-person cursor aim from lean positions out of the driver window, path tracers fading in with
  distance (off by default), snappier reticle, synthesized gun sounds (inside/outside, `tools/make_gun_sounds.py`),
  car hole decals off by default. Run sheet: "Gun from your car (run 5)". Follow-up: Battlehawk (Bastion) rear
  windows break (glass triangles found by the glass-beam node box), unit-tested.
- Bullet run 5 (2026-12-08, in game, PR 17 build): aiming too janky, synthesized sounds bad. Rebuilt (unit-tested
  only, 800 tests): fixed HUD crosshair, aim where the camera looks (`pog_lib/drive_aim`), hidden muzzle outside the
  aimed side window, zones (windshield cone / own car = red, closed window breaks first = yellow), spread gap and
  hit marker; real CC0 gunshots with variants (`tools/import_gun_sounds.py`, credits `docs/weapons/SOUNDS.md`);
  gun pools (`ballistics_data.POOLS`: police kit, player street guns incl. Glock, auto Glock, SMG, AK, AR,
  sawed-off) with next / previous weapon keys. Run sheet: "Gun from your car (run 6)". Police shooting back with
  the police pool is not built yet.

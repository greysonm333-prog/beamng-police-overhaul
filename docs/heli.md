# Police helicopter ("Air-1")

Status: **unit-tested only** (39 tests); nothing here has run in the game yet. Run sheet: `docs/heli/RUN_SHEET.md`.

Greyson's spec (2026-12-10): at four stars a helicopter is "launched" (you hear it on the radio), arrives in under
a minute, appears somewhere in the sky out of view, locks on and follows from the side like the helicopters in
real chases, tells the ground units where the car is going and how fast, lights it with a searchlight of real
size, and calls "pull over" on a loudspeaker, not too often. Black, POLICE. It is not a vehicle: a model with no
collision and no damage. His pick for getting away from it: **cover breaks its view, and it has a fuel limit**.

## What happens

| Moment | What you get |
|---|---|
| Heat reaches `heli.launchLevel` (4) in a chase | Radio: Dispatch launches Air-1, Air-1 reports "airborne and en route, ETA n seconds". Alert on screen: "POLICE HELICOPTER LAUNCHED - ETA n s". The model is loaded now, hidden. |
| ETA (35-55 s) minus 14 s | It appears about 870 m away at a random bearing the camera is not looking at, 70 m above its working height, flying at 120 kt towards you. |
| Within 320 m | "Air-1, overhead, I have the vehicle, northbound at 85. Ground units, I'll call it." |
| On station | It flies beside and a little behind you (95 m to your right, 45 m back, 110 m up), so you are off its left door. If you slow under 12 m/s it eases into a left-hand orbit round you (120 m radius, 70 s a turn). |
| Every 12-18 s | Radio: direction and speed. All the time (10 Hz): its sighting goes into the police picture, so units that cannot see you keep driving at you instead of searching. |
| At night | Searchlight on you, 8 degree beam: a circle about 21 m across. |
| 5-9 s after it has you, then every 30-50 s | One loudspeaker line with a subtitle, only within 300 m. Different lines for a moving car, a stopped car and an armed driver. |
| Its view is cut for 3 s (tunnel, bridge, garage, tall building) | "Lost visual". It orbits where it last saw you with the light on that spot. Come out within `heli.loseAfterS` (25 s) and it has you again at once. |
| Hidden for 25 s | "Negative visual, I've lost it. Sweeping the area." The light sweeps a widening spiral. It finds you only within 90 m of where it is looking, or when a ground unit sees you. |
| 8 minutes on station (`heli.fuelMin`) | "Low on fuel, returning to base." It does not come back in the same chase. |
| Chase over | Only after 6 s with no chase (`endGraceS`; a disabled lead car counts as chase). It flies away and is removed once it is 700 m off and not on screen (or 1.9 km away, or after 60 s). |

## Real-world numbers used

| What | Real | In the mod | Source |
|---|---|---|---|
| Searchlight | Spectrolab SX-16 Nightsun: 1600 W xenon, 30 million candlepower minimum (40 typical), beam focus 4 to 20 degrees, about 1 km range, 70 m wide at 1 km (which is the 4 degree focus) | `heli.beamDeg` 8 (4-20), intensity `30e6 x (4 / beam)^2` candela, range 450 m (2.5 x its stand-off if raised higher), no shadows by default: range 1500 m with shadows halved the frame rate at night in game (2026-12-11). At the 152 m the helicopter stands off, 8 degrees is a 21 m circle with about 325 lux in the middle (street lighting is 10-20 lux); the real 4 degree spot would be 10.6 m and about 1,300 lux | [Spectrolab SX-16 data sheet](https://www.spectrolab.com/searchlights/pdfs/SX-16.pdf), [AOPA, "The A-Team"](https://www.aopa.org/news-and-media/all-news/2000/august/pilot/the-a-team) |
| Where it flies | Observer in the left seat, left-hand orbit, 60 kt and 500 ft above ground over a scene | Car kept off the left door; left-hand orbit round a slow car | AOPA, "The A-Team" (LAPD Air Support) |
| Height | 500 ft (Baltimore patrol, LAPD scene work), 600 ft (Long Beach), 1,500 ft by day and 2,000 ft late at night (San Diego) | 110 m (360 ft): lower than real so it reads on screen. `heli.altitudeM` goes to 400 m | [NIJ, "Helicopters in Pursuit Operations"](https://www.ojp.gov/txtfiles/171695.txt), [Long Beach PD](https://longbeach.gov/insidelb/blogs/lbpd-air-support-unit-force-multiplier-at-600-feet/), [San Diego PD air support FAQ](https://www.sandiego.gov/sites/default/files/legacy/citycouncil/cd3/pdf/faqairsupport.pdf) |
| What it tells ground units | The suspect's direction and location, what it is doing; it can take over as the "eyes" so cars back off | Direction and speed on the radio, position into the police picture | NIJ report, [Officer.com, "Tracking Pursuits From the Air"](https://www.officer.com/home/article/10249270/tracking-pursuits-from-the-air) |
| Loudspeaker | 400 W (LAPD), 700 W aimed out of the left side (San Diego) | Lines only within 300 m | AOPA, San Diego FAQ |
| The aircraft | Airbus H125 class: 10.69 m rotor, fast cruise 136 kt | 10.7 m three-blade rotor at 390 rpm, top speed 80 m/s (155 kt), appears at 62 m/s (120 kt) | [Airbus H125 technical information](https://www.airbus.com/en/products-services/helicopters/civil-helicopters/h125/h125-technical-information). The 390 rpm and 155 kt are from memory, not from a source read for this work |

Not from a source: the 95 m side offset and 45 m trail (chosen so it looks like chase footage), the ETA, the fuel
time, the 25 s to lose it.

## The model, livery and sounds

Vanilla 0.40.6 has **no helicopter**: of 74,714 file names in the install the only "helicopter" hit is a helipad
building, and there is no helicopter or loudspeaker sound. So the mod ships its own, all generated by scripts in
this repo, with nothing copied from anyone's files (nothing to license):

- `tools/make_heli.py` builds an original light single-turbine helicopter of the police size class (not a copy of
  a maker's model): cabin pod, engine cowling, tail boom, fins, skids, searchlight and camera turret
  (7,800 triangles), main rotor and tail rotor as two more models that spin. The livery is one image holding both
  side views and the belly: black, white POLICE on the boom, the doors and the belly, AIR-1, a gold star badge
  and line, N911PG. `--preview` renders `docs/heli/preview_*.png` with a small software renderer.
- `tools/make_heli_sounds.py` synthesizes the rotor (blade-pass thump at 19.5 Hz, whop, tail rotor, turbine)
  and makes the eight loudspeaker lines with the open-source Flite speech synthesizer (CMU, BSD-style licence,
  voice "rms") pushed through a model of a PA horn (band-limited, clipped, horn resonances, ground echo). The
  voice is a stand-in: any `heli_pa_<line>.ogg` can be replaced by a recording.

Nobody has looked at the model in the game or listened to the sounds in the game yet.

## Engine calls (all in `pog_adapter`, all read in the 0.40.6 game Lua, none run in game yet)

| Need | Call | Vanilla example |
|---|---|---|
| Materials of a mod's `/art` model | `loadJsonMaterialsFile(path)` before creating it. The game's own scan of `art/` runs before mods are mounted | `main.lua` loadDirRec, `core/vehicle/manager.lua:44` |
| Model with no collision | `createObject('TSStatic')`, `shapeName`, `collisionType`/`decalType` "None", `dynamic`, `useInstanceRenderData`, `canSave = false`, `registerObject(Sim.getUniqueName())` | `ui/arrowGPS.lua:76-88` |
| Move it every frame | `obj:setPosRot(x, y, z, q.x, q.y, q.z, q.w)` with `quatFromDir(dir, up)` unchanged (model nose = +Y) | `ui/arrowGPS.lua:173-175`, `core/groundMarkerArrows.lua:285` |
| Searchlight | `createObject("SpotLight")`; `range`, `innerAngle`, `outerAngle` (full cone, degrees), `color`, `intensity` (candela for spotlights), `castShadows`, `isEnabled`; `postApply()` | `util/photomodeFlash.lua:159-187`, `editor/toolUtilities/siteLights.lua` |
| Aim it | `setPosition` + `rotation` field from `quatFromDir(dir, up):toTorqueQuat()`; the beam is the light's +Y | `util/photomodeFlash.lua:96-100, 214-218` |
| Light glare, position lights | `flareType = "BNG_LightFlare_1"`, `flareScale` on Spot/PointLights | shipped level lights carry these fields; no vanilla Lua sets them |
| Rotor, loudspeaker | `Engine.Audio.playOnce('AudioGui', file, {volume, pitch})` returns `{sourceId, len}`; `findObjectById(id):setVolume(v)`, `:stop(-1)`, `:delete()` | `ui/ambientSound.lua:52`, `editor/audioEventsList.lua:26-29, 151`, `freeroam/bigMapMode.lua:1064` |
| Rotor as a 3D loop (default since 2026-12-11) | `createObject("SFXEmitter")`, `Sim.upcast`, `setTransform(MatrixF(true))`, fields `fileName`, `isLooping`, `is3D`, `referenceDistance`, `maxDistance`, `volume`, `canSave = false`, `registerObject(unique name)`, `play()`; then `setPosition(vec3)` every frame; `scenetree.findObjectById(id):delete()` | `core/audioForest.lua:194-204, 373-378` and `core/audioRibbon.lua:93-105, 471-480` move emitters this way with FMOD events (`track`); the file mode is in the engine's field help ("with fileName, is3D and isLooping apply; referenceDistance/maxDistance apply unless useTrackDescriptionOnly") but **no vanilla code uses it** |

Rotor sound with a direction (Greyson 2026-12-11, high priority). First try (PR 76): an SFXEmitter in its
fileName mode on the helicopter. In game that evening it was created without any error for both helicopters and
stayed SILENT (no rotor at all; his log, no "failed to create sound" line). Vanilla only ever gives emitters FMOD
events, and no shipped level has an emitter, so that mode has no working example.
Now `heli.rotorSound = auto` (default): a looping 3D SFXSource made from our file with
`Engine.Audio.createSource("AudioDefaultLoop3D", file)` (the description vehicle Lua plays its .ogg loops with,
vehicle/sounds.lua:110; vanilla GE moves createSource sources with `setTransform`, fuel.lua:241), moved every frame
with a `MatrixF(true):setPosition(pos)` transform (core/vehicles.lua:2763-2765). It is placed 6 m from the camera
in the helicopter's direction, so the engine pans it (the direction) while our own distance model sets its volume
(the built-in rolloff of that description is unknown). 1.5 s after it starts, `isPlaying()` is asked; if the source
cannot be made or moved, or the game says it is not playing, auto switches to the 2D chunks and logs "rotor 3D
sound ...: playing the rotor without direction instead". `source` = 3D only (no fallback, to test), `emitter` = the
PR 76 emitter (now with `sourceGroup = AudioChannelEnvironment` and an explicit play()), `chunks` = 2D, proven:
a 4.1 s rotor file started every 3.9 s (it overlaps itself exactly), volume from the distance, no direction.
Still unproven: whether a playing 3D source is really heard (isPlaying true but silent would not fall back).
The loudspeaker always plays the 2D way. Levels (raised 2026-12-11, Greyson: too quiet): files about -10 LUFS (rotor) and
-9 LUFS (loudspeaker) peaking near 0 dB; full volume within 220 m (rotor) and 260 m (loudspeaker), 1/distance
beyond; x0.85 in first person; setting `heli.volume` default 1 (up to 2, untested above 1).

## TV news helicopter ("Sky 24 News")

Greyson 2026-12-11: "A news helicopter at high heat that never helps the police, just for atmosphere."
`pog_police_news` + `pog_lib/news_crew`: once the heat has been at `news.launchLevel` (5) for 15 s, a news
helicopter is on its way (50-90 s, later than Air-1, like a real crew hearing it on the scanner). It appears out of
view, then flies off the car's LEFT (Air-1 keeps the right), 120 m behind, `news.altitudeM` (230 m) up and
`news.sideM` (240 m) out, and circles a stopped car 320 m wide. On reaching it, dispatch says once, at the lowest
radio priority: "be advised, a news helicopter is over the pursuit". It never relays, has no searchlight and no
loudspeaker. It leaves 8 s after the chase is over and comes back only for the next big chase. White with a blue
band and red pinstripe, "SKY 24" and "NEWS" (fictional station), same model, same rotor sound settings.
Test buttons: POG Cops / POG Control > Tools > "News helicopter now", "News helicopter go home".

## Code

- `pog_lib/heli_crew.lua` (pure): the crew's decisions: launch, ETA, tracking / searching / lost, radio calls,
  loudspeaker timing and lines, fuel, going home.
- `pog_lib/heli_flight.lua` (pure): the station beside the car, the left-hand orbit, flight with speed,
  acceleration and braking limits, bank and pitch, quaternions.
- `pog_police_aircraft` (library extension): one aircraft in the world: model, rotors, position lights, rotor sound
  (3D emitter or chunks, fade in/out), spawn point out of view, "gone" test. Used by both helicopters.
- `pog_police_heli` (subsystem): reads `pog_chase_main.wanted()`, casts the sight line, runs the crew at 10 Hz and
  the flight every frame, flies the aircraft, aims the searchlight, plays the loudspeaker.
- `pog_police_news` (subsystem) + `pog_lib/news_crew` (pure): the TV news helicopter (above).
- `pog_chase_main.airSighting(r)` puts the crew's sighting into the police picture (`pog_chase_knowledge`) while
  the chase is in pursuit, lost or search; a search turns back into a response. `pog_chase_main.radioSay(...)` puts
  the crew's calls on the same radio channel as the units'. Templates `heli*` in `pog_chase_radio`.
- Self-test row `heli.engine` (`pog_police_heli.probe()`); POG Cops app: helicopter status, "Helicopter now
  ", "Helicopter go home", "Loudspeaker line", switch "Helicopter at 4 stars".

Settings (`heli.*`): `enabled`, `launchLevel`, `altitudeM`, `sideM`, `spotlight` (night / always / off),
`beamDeg`, `lightPower`, `lightShadows`, `navLights`, `megaphone`, `megaphoneGapS`, `coverBreaksSight`,
`loseAfterS`, `fuelMin`, `volume`, `rotorSound`.

## Known limits

- It has no collision: it can fly through a mountainside or a tower that is higher than it flies (it keeps 45 m
  over whatever is right under it).
- Its view is one ray to the car against static geometry. Whether trees block that ray is not known yet.
- It does not move to get its view back; it orbits the last sighting.
- The 3D rotor sound (default) is untested in game; the fallback `chunks` has no direction (above).
- The rotor is a spinning model, no blur disc; at 60 fps a three-blade rotor at 390 rpm may look like it turns
  slowly or flickers.
- The spotlight has no visible beam in the air, only the lit ground and the glare at the lamp.

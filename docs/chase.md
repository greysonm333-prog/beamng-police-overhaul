# Chase (M2 first slice + M3 pursuit AI)

One police unit patrols near the player, enforces speed with its radar, makes traffic stops, pursues,
loses the player, searches, and gives up. In a serious pursuit dispatch sends backup, units drive for an
intercept point ahead of the suspect, track it off-road, PIT it or box it in when that is realistic.
Everything the police act on comes from what a unit saw ("information, not omniscience").
M2 parts were run in game (2026-12-07); the M3 pursuit AI is unit-tested only (`docs/m3/RUN_SHEET.md`).

## Modules (`mod/lua/ge/extensions/pog/chase/`)

| Module | Kind | Job |
|---|---|---|
| `main.lua` (`pog_chase_main`) | subsystem | Senses (rays, radar), runs the brain at 10 Hz, drives the car, spawns/replaces the unit |
| `brain.lua` | pure | One unit's state machine; decides driving, lights, radio, offenses, outcomes |
| `knowledge.lua` | pure | The police picture: last sighting, dead reckoning, growing uncertainty, "lost" |
| `perception.lua` | pure | Eyes (range, cone, line of sight, hysteresis) and moving radar |
| `heat.lua` | pure | Offense points, response level 0-5, smoothed risk, supervisor (terminate when risk > tolerance) |
| `radio.lua` | pure | Phrase templates, one voice at a time, priorities, stale messages dropped |
| `roads.lua` | pure | Compact road index (built over several frames), speed limits, spawn spots, off-road distance |
| `predict.lua` | pure | Where the suspect is going on the road graph (straightest branch, biased by its turn), intercept point, curvature ahead |
| `tactics.lua` | pure | Per unit: intercept / follow / trail (off-road) / PIT, with hysteresis and PIT rules |
| `squad.lua` | pure | Backup dispatch and the rolling box (lead, side, rear; form, squeeze, pinned) |
| `gunfire.lua` | pure | Which of the player's shots and hits the police perceive (seen, heard, a round in a police car) and what follows |

## States

`patrol` (vanilla traffic AI, radar on) -> `stop` (lights and siren, follow at 15 m) -> `ticket` after 4 s
pulled over near the unit, or `pursuit` on failure to yield (12 s grace, or fleeing/out of sight).
`pursuit` -> `lost` when sight is lost (1.2 s hysteresis): drive hot (30 m/s cap) to the road node nearest
the believed position. `lost` -> `search` when the picture is lost (25 s, or 300 m uncertainty): roam road
nodes 60-250 m around the last sighting at 16 m/s. `search` -> `escape` after 180 s with no sighting.
Arrest: stopped for 5 s with the unit within 14 m (surrender if within 60 m). The supervisor terminates a
pursuit whose risk exceeds the level's tolerance (level 1: 0.35 ... level 5: never).
A wanted player (level 2+, e.g. after an escape) is pursued on sight.

## Driving

| Brain asks | Car does |
|---|---|
| patrol | `aiTraffic` (vanilla traffic mode, legal speeds) |
| pursue, traffic stop | `aiFollow`; once the car stops within 60 m, our `follow` pulls in 7 m behind it, 1 m to the left |
| pursue, pursuit | `chase.pursuitDriver = "pro"` (default): the tactic below. `"aiFollow"` / `"trail"` = M2 drivers |
| goto | `aiGoto` to the road node nearest the position (route changes at most every 3 s) |
| hold | `stop` |

### Pro pursuit tactics (`tactics.lua`, decided at 10 Hz, prediction every 0.5 s)

| Tactic | When | Car does |
|---|---|---|
| intercept | farther than 80 m (back to follow under 45 m) and a node on the predicted road can be reached first | `aiGoto` hot: no speed limit, whole road (`driveInLane off`), aggression `chase.pursuitAggression` (0.9) |
| follow | otherwise | `aiFollow` at the same aggression (vanilla race lines) |
| trail | suspect or unit more than 6 m outside the road edge (back under 2 m) | our `follow` on the suspect's tracks (works off-road) |
| pit | heat 3+ or 60 s pursuit, suspect 8-22 m/s, unit within 25 m behind, lined up (20 deg), next 80 m straight (radius > 150 m), 3 s of steady follow, 20 s cooldown, 3 per pursuit, `chase.pitEnabled` | our `pit` mode: align at the rear quarter, push, break off; result (spun / pushed / alignTimeout) read from telemetry |

Each choice is kept 2 s (no flapping); going off-road switches to trail at once and an unsafe PIT (faster than
25 m/s, sight lost, off-road, 16 s without a result) is called off at once. When our controller gives up in
trail or PIT (not stuck), vanilla AI follows for 8 s instead of the unit being written off.

### Backup and the rolling box (`squad.lua`)

Heat 2+ or a 30 s pursuit: dispatch sends up to `chase.maxBackups` (2) more units, placed out of view about
300 m ahead on the suspect's predicted road (fallback 200-350 m from it). Backups have their own callsign,
lights and siren, their own tactics (no PIT), and their eyes count: a sighting by any unit keeps the pursuit
going and the closest seeing unit gives the arrest distance. In lost/search they converge on the believed
position. When the chase ends (or fewer are wanted) they switch to traffic, lights off, and go back to the
pool once out of view.

Rolling box (`chase.boxEnabled`): heat 2+ or 45 s, suspect 3-20 m/s on road, straight ahead, no PIT running,
three units within 60 m. Most-ahead unit = lead (our `boxLead`: in front, 3 m bumper gap), next = side
(`holdBeside` on the side it is on), last = rear (`follow` at 5 m). Slots held 1 s -> squeeze (lead drives
1.5 m/s slower than the suspect) -> pinned below 1 m/s -> arrest by the usual rule. Broken off when the
suspect goes faster than 25 m/s or off-road, a unit is lost or its driver aborts, forming takes over 30 s,
squeezing over 45 s, or a pinned car breaks out; 30 s cooldown, 2 per pursuit.

### Stuck units

A unit that stops moving for 8 s while it should drive, or whose driver aborts outside the cases above, is
"stuck": the brain goes `disabled` for 5 s, then the car returns to the pool and a car is placed 120-250 m
from the last known position, out of the player's view. A stuck backup is released and replaced by dispatch.
A patrol unit more than 700 m away for 15 s is moved closer.
Spawn spots: paved road nodes (drivability >= 0.6), 150-300 m from the player, outside the camera's view
cone + 15 degrees or behind static geometry; one-way roads in their direction.

### Lights

Light bar 2 (lights and siren) in stop/pursuit/lost/search. Headlights at night (`core_environment`
`getLightState().isNight`): low beams on patrol, high beams in an active chase, off by day.

## Gunfire (unit-tested only, 2026-12-08)

`pog_chase_main` listens to `weapons.shot` and `weapons.hit`. Only the player's own rounds count (self-test
rounds tagged `selftest:` and the camera test bench are ignored), and only what a unit perceived:

| Who | Knows | Radio |
|---|---|---|
| a unit with eyes on the shooter | who and exactly where; brain goes to `pursuit` | "shots fired, shots fired! Driver of ... is shooting" |
| a unit within hearing range (pistol/SMG 500 m, shotgun 700 m, rifle 900 m, .50 1500 m; x0.6 with its own siren on) | roughly where (off by up to 15 % of the distance, at least 10 m; confidence 0.6 near .. 0.15 at the edge), put in the police picture only when it has nothing fresher; brain goes to `lost` = drives hot there, then searches | "I'm hearing shots fired close by, responding" |
| the unit whose car a round hit | shooting at police; roughly where from (confidence 0.5) | "I'm taking fire!" |

Dispatch adds "all units, shots fired, suspect is armed" (at most once a minute; units repeat a call at most
every 12 s). Offenses `shotsFired` (12 points: level 3 on its own) and `shootingAtPolice` (20) are violent:
the supervisor never terminates that pursuit, backup comes at once with one car more than
`chase.maxBackups`, and the record stays (pursued on sight) until an arrest. A patrol, stop, clearing or
searching unit responds; a unit in pursuit or lost just gets the better picture. Unheard shots change nothing
(witnesses calling it in come next). Setting `chase.gunfireReactions`.

**Shot-up units drop out** (Greyson: "don't make it too easy to kill cops"). Each of the player's rounds in a
police car adds damage points by what it broke: engine 40, radiator 30, fuel tank 30, tyre 30, oil pan 25,
glass 4, anything else 3. At 150 x `chase.unitToughness` the unit radios "I'm hit, my vehicle is disabled",
stops with its lights on (no siren) and stays there while the player can see it; once out of view and 80 m
away (or after 180 s) the car is reset and parked back in the pool. That is about four rounds in the engine
bay; tyres alone never do it, bodywork only after ~50 rounds. The chase goes on: a shot-out primary is
replaced near the last known position under a new callsign, a backup slot is refilled. The physical damage
of the rounds comes on top and can stop a car earlier (then the usual "stuck" replacement applies). Any pool
car our rounds hit is reset before it is parked, so it comes back undamaged. Settings
`chase.shotUnitsDropOut`, `chase.unitToughness`.

## Settings

`chase.enabled`, `chase.pursuitDriver` (pro | aiFollow | trail), `chase.pursuitAggression` (0.9),
`chase.pitEnabled`, `chase.maxBackups` (2), `chase.boxEnabled`, `chase.spawnMinM`, `chase.spawnMaxM`,
`chase.relocateM`, `chase.responseSpeed`, `chase.searchSpeed`, `chase.pursuitSpeedCap` (0 = AI decides),
`chase.radioToasts`, `chase.gunfireReactions`, `chase.shotUnitsDropOut`, `chase.unitToughness`. Fleet: `pool.fleetMode` (pursuit = fast modern configs | all), `pool.suvShare` (0.34).

## Unverified in game

- `ai.setMode("follow")` with `setTargetObjectID` as a pursuit driver (atlas notes a suspicious id comparison
  in `setTargetObjectID`); `ai.setSpeedMode("legal")`; `ai.setTarget(node)` routing over long distances.
- Road edge fields `speedLimit`, `drivability`, `oneWay`, `inNode` in `map.getMap()` (defaults used if absent).
- M3: `ai.setAggression`, `ai.setAvoidCars`, `driveInLane("off")` with speed mode `off` (hot goto); whether vanilla
  follow at aggression 0.9 takes good lines; our PIT and box modes against a real car (contact physics, tuning of
  `pitPush`, `boxSqueezeSpeed`); `core_environment.getLightState`; `electrics.setLightsState`; node radius as half
  road width (off-road detection).
- Shot-up units: `pog_adapter.resetVehicle` right before the pool parks the car (same order as the
  self-test); whether the damage points match how fast a car really dies from our rounds.
- `ui_message` toasts for radio calls. No night, weather or lights-off detection yet; traffic does not block
  line of sight (static rays only). The chase clock is the scheduler's real time, so a paused game keeps
  counting search time.

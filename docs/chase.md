# Chase (M2, first slice)

One police unit patrols near the player, enforces speed with its radar, makes traffic stops, pursues,
loses the player, searches, and gives up. Everything the police act on comes from what a unit saw
("information, not omniscience"). Unit-tested only until the M2 run sheet has been run in game.

## Modules (`mod/lua/ge/extensions/pog/chase/`)

| Module | Kind | Job |
|---|---|---|
| `main.lua` (`pog_chase_main`) | subsystem | Senses (rays, radar), runs the brain at 10 Hz, drives the car, spawns/replaces the unit |
| `brain.lua` | pure | One unit's state machine; decides driving, lights, radio, offenses, outcomes |
| `knowledge.lua` | pure | The police picture: last sighting, dead reckoning, growing uncertainty, "lost" |
| `perception.lua` | pure | Eyes (range, cone, line of sight, hysteresis) and moving radar |
| `heat.lua` | pure | Offense points, response level 0-5, smoothed risk, supervisor (terminate when risk > tolerance) |
| `radio.lua` | pure | Phrase templates, one voice at a time, priorities, stale messages dropped |
| `roads.lua` | pure | Compact road index (built over several frames), speed limits, spawn spots |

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
| pursue | `aiFollow` (vanilla follow mode, setting `chase.pursuitDriver = "aiFollow"`, default) or our trail `follow` with the brain's gap (`"trail"`) |
| goto | `aiGoto` to the road node nearest the position (route changes at most every 3 s) |
| hold | `stop` |

A unit that stops moving for 8 s while it should drive, or whose driver aborts, is "stuck": the brain goes
`disabled` for 5 s, then the car returns to the pool and a car is placed 120-250 m from the last known
position, out of the player's view. A patrol unit more than 700 m away for 15 s is moved closer.
Spawn spots: paved road nodes (drivability >= 0.6), 150-300 m from the player, outside the camera's view
cone + 15 degrees or behind static geometry; one-way roads in their direction.

## Settings

`chase.enabled`, `chase.pursuitDriver` (aiFollow | trail), `chase.spawnMinM`, `chase.spawnMaxM`,
`chase.relocateM`, `chase.responseSpeed`, `chase.searchSpeed`, `chase.pursuitSpeedCap` (0 = AI decides),
`chase.radioToasts`.

## Unverified in game

- `ai.setMode("follow")` with `setTargetObjectID` as a pursuit driver (atlas notes a suspicious id comparison
  in `setTargetObjectID`); `ai.setSpeedMode("legal")`; `ai.setTarget(node)` routing over long distances.
- Road edge fields `speedLimit`, `drivability`, `oneWay`, `inNode` in `map.getMap()` (defaults used if absent).
- `ui_message` toasts for radio calls. No night, weather or lights-off detection yet; traffic does not block
  line of sight (static rays only). The chase clock is the scheduler's real time, so a paused game keeps
  counting search time.

# Chase (M2 first slice + M3 pursuit AI)

One police unit patrols near the player, enforces speed with its radar, makes traffic stops, pursues,
loses the player, searches, and gives up. In a serious pursuit dispatch sends backup, units drive for an
intercept point ahead of the suspect, track it off-road, PIT it or box it in when that is realistic.
Everything the police act on comes from what a unit saw ("information, not omniscience").
M2 parts were run in game (2026-12-07); the M3 pursuit AI is unit-tested only (`docs/archive/run-sheets/m3_1_pursuit.md`).

## Modules (`mod/lua/ge/extensions/pog/chase/`)

| Module | Kind | Job |
|---|---|---|
| `main.lua` (`pog_chase_main`) | subsystem | The 10 Hz tick: senses (rays, radar), runs the brain, books its outputs; outcomes, radio pump, test API |
| `ctx.lua` | shared | The chase's one state object (main's, bound at pogStart) and the small helpers the glue modules share |
| `fleet.lua` | glue | Pool cars in and out: the unit, backups ahead of the suspect, solo tests, wrecks, keeping one unit out |
| `drive.lua` | glue | One unit's driving: tactics, race driver, roles, box/park/trail commands, light bar, headlights, stuck |
| `team.lua` | glue | Backups' eyes and driving, the rolling box, the commander's roles and routes, police fire |
| `shots.lua` | glue | The player's gunfire and 911 calls as the police perceive them |
| `report.lua` | glue | HUD state (PogChase), POG Cops push (PogCops), pogStatus |
| `recorder.lua` | glue | Chase tapes: every chase sampled 5 times a second to `settings/pog/chase/tapes/` (format `pog_lib/chase_tape`) |
| `brain.lua` | pure | One unit's state machine; decides driving, lights, radio, offenses, outcomes |
| `knowledge.lua` | pure | The police picture: last sighting, dead reckoning, growing uncertainty, "lost" |
| `perception.lua` | pure | Eyes (range, cone, line of sight, hysteresis) and moving radar |
| `heat.lua` | pure | Offense points, response level 0-5, smoothed risk, supervisor (terminate when risk > tolerance) |
| `radio.lua` | pure | Phrase templates, one voice at a time, priorities, stale messages dropped |
| `roads.lua` | pure | Compact road index (built over several frames), speed limits, spawn spots, off-road distance |
| `predict.lua` | pure | Where the suspect is going on the road graph (straightest branch, biased by its turn), intercept point, curvature ahead |
| `tactics.lua` | pure | Per unit: intercept / follow / trail (off-road) / PIT, with hysteresis and PIT rules |
| `pit.lua` | pure + measuring | Is a PIT realistic here, and from which side: room to spin, bystanders, backup, speed for the force justified |
| `squad.lua` | pure | Backup dispatch and the rolling box (lead, side, rear; form, squeeze, pinned) |
| `lightbar.lua` | pure | When lights and siren really come on: reaction delay, silent approach to unseen gunfire |
| `command.lua` | pure | The pursuit commander: one role per unit (primary, secondary, cutoff, respond, search, post) from the shared picture |
| `shooting.lua` | pure | One officer's trigger: draw, controlled pairs, reloads, the fire team, which weapon |
| `force.lua` | pure | The use-of-force ladder (holstered, drawn, free), rams on police cars, what backup carries |
| `marksman.lua` | pure | How well an officer aims right now: loose first, settling on a held line; juking, speed, distance, night |
| `firepos.lua` | pure | Seats and where each officer fires from, angles, safe lines, the pass alongside, the way on foot round a car |
| `gunfight.lua` | glue | Crews and their figures in the seats, books rams, runs the ladder, fires the rounds, sends the unit alongside |
| `dismount.lua` | glue | Test: one officer steps out as the game's walking figure and fires from cover behind his car |
| `corridor.lua` | pure | The road ahead of a racing unit: route, predicted road, widths, junction caps, tracks, obstacles |
| `racing.lua` | glue | Keeps racing units fed with corridors; fallback timers; the suspect's tracks |
| `contain.lua` | pure | Boxing in a slow or stopped car: which way it will go, who takes which slot |
| `blockade.lua` | glue | Measures the suspect and its room, commands the slots |
| `witness.lua` | pure | Traffic reactions to gunfire (flee, pull over, honk) and 911 calls from witnesses |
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
No plates (POG parts kit, "License plates > No plates", PR 20): a patrol unit with eyes on within 35 m makes a
traffic stop for it (offense "no license plates", 1 point; radio "... with no plates, I'll be making a stop").
Once per unit per 5 minutes, so a finished stop does not start the next one. Read from
`pog_parts_main.loadout().plate == "none"` each brain tick; without that module nothing happens. Greyson: plates
are the only POG item that gives the police a reason to stop you (tint and strobes do not).

## Driving

| Brain asks | Car does |
|---|---|
| patrol | `aiTraffic` (vanilla traffic mode, legal speeds) |
| pursue, traffic stop | `aiFollow`; once the car stops within 60 m, our `follow` pulls in 7 m behind it, 1 m to the left |
| pursue, pursuit | the commander's role (below); primary and secondary drive with the **race driver** (below), the game's AI is the fallback. (The M2 test drivers `aiFollow` / `trail` and `chase.pursuitDriver` were removed 2026-12-11.) |
| goto | `aiGoto` to the road node nearest the position (route changes at most every 3 s) |
| hold | `stop` |

### Race driver (`corridor.lua`, `racing.lua`; `chase.raceDriver`, default on; unit-tested only)

Why: the game's `chase` mode rams on purpose (target speed = suspect + 10 m/s), `follow` matches speed by
design and our trail driver traces the suspect's path. A racing unit instead gets **the road** and drives it on
its own racing line (`docs/driver.md`, "Race mode").

- `corridor.lua` (pure) builds the corridor twice a second per racing unit:
  - **Route** unit -> suspect over the road graph (A*, one-way roads cost double against the flow, turning round
    costs 200 m; a way that starts behind the unit is refused as `uTurn`).
  - **Road corridor**: the stretch the unit came along, the route, then the suspect's **predicted road**
    (`predict.lua`) for `horizon` m (80 m + braking distance x 1.2, 120-400 m). Room left/right = node radius,
    narrowed by two wall rays per node (`chase.raceWallCheck`, cached per node).
  - **Ready for a turn the suspect could still make**: at a junction ahead of the suspect (within 4 s or 60 m)
    that it is slow enough to turn off at, the corridor caps the speed so the unit can take that turn too.
  - **Trail corridor** (suspect or unit off the road): the suspect's tracks (6 m spacing, 3 m room each side,
    speed cap 1.15 x what the suspect drove there + 2 m/s). Unit-tested and simulated only:
    - The suspect counts as off the road 8 m outside the road's edge, or already 2.5 m outside it when it is
      heading away from the road at 1.5 m/s or more (a car that turns off is followed on its tracks at once; a
      car on the verge alongside the road is not), or 0.5 m outside it when it darts off (4 m/s or more away
      from the road and at least 14.5 degrees off its direction; a car running wide out of a bend is shallower).
    - A unit beside the tracks joins them 2 m further along per metre beside (at most 40 m); a unit that has
      not reached their start goes to their first crumb.
    - A unit that is faster than the tracks' cap gets caps it can meet at 5 m/s2 of braking (no flat-out
      braking while it turns onto them).
    - A unit that is beside the tracks and too fast to turn onto them where it is (turn angle above 5 / speed
      rad, any angle under 6 m/s) stays on the road corridor to where the road passes the tracks (`toTrail`; it
      ends there, so the unit arrives slowly); in open country it first runs straight on for its braking
      distance, then turns.
    - **Sweep** (2026-12-10): a unit right behind the suspect (within 45 m, suspect ahead of it, no wall on a
      level ray towards it) that is too fast to turn onto the tracks is not sent the careful way. It was told
      of the turn-off up to half a second late and is past it; its corridor runs from where it is straight to
      the suspect's line at least 1.5 s of its speed ahead. In the simulated chase it is 3-4 m wide of the
      tracks for a moment, in the wedge between them and the road, keeps 8-15 m/s and is back on the tracks
      within 2 s (before: braked to walking pace or ran 12-27 m wide, depending on the timing).
    - **Told at once**: a unit on a road corridor gets a new corridor with the chase's next tick when the
      suspect leaves the road (`pog_chase_corridor.leftRoad`), not with the next regular one up to 0.5 s
      later; and in a pursuit the suspect's road is looked up every tick (0.1 s; it was every 0.5 s, so in
      the game the news could be a full second old). Simulated over 21 timings of the turn-off: 2.9-3.8 m
      wide; with the half second of delay it was up to 7.5 m.
    - Crumbs a unit has already passed are never the way on (a corridor back to one was a hairpin).
    - **No way over the road graph** (`noRoute` / `noRoad`; in Greyson's 2026-12-10 logs 35 times in two
      sessions, also for a unit 8 m behind him in line; cause in the game's graph not found yet): a unit near
      the suspect's tracks with the suspect ahead of it drives the tracks (`meta.fallback`, log "no way by
      road (noRoute); following the suspect's tracks (...)"), not the game's AI for 3 s.
    - Tracks further than 60 m away (they begin out in a field): by road to where the road passes them, then
      a slow leg straight across (10 m/s, at most 200 m, not through a wall: one level ray).
  - **Where an off-road suspect comes out** (`pog_chase_predict.exits`): the roads its heading, and 25 degrees
    to either side of it, meets within 16 s of driving (at least 150 m). The commander's cutoff units get those
    as routes, so they wait where the suspect will reach a road instead of on the road it left. Roads nearer
    than 25 m are ignored (it is driving beside that road; the road routes cover it).
  - **Obstacles**: the nearest 8 cars on or beside the corridor (police, wrecks, traffic).
- `racing.lua` (glue) sends command `race` (`gap` 4.5 m for the lead, 25 m for a secondary; plus the driver's
  headway, see driver.md "Gap to the suspect") and the corridors. The log line for a missing corridor says where
  the cars were ("suspect 12 m away, unit on a-b, suspect on c-d, tracks 3 m away"). When
  there is no corridor (`uTurn`, `noRoute`, `noRoad`, `noTrail`, `short`, `headOn`, `far` > 700 m) or the car's
  driver gave up (`driver`), the unit is driven the old way (game AI / trail) for 3-8 s, then racing is tried
  again. `pogStatus().race` = `{on, kind, reason, corridors, length, wallsProbed, trail}`; log lines
  "no race corridor (reason)".
- Still the game's AI: intercept legs, cutoff, post, search, respond, and every turn-round.
- Cost on a 6400-node grid: 0.04-0.2 ms per corridor, about 1 ms for a route that fails at its search limit.

### Pro pursuit tactics (`tactics.lua`, decided at 10 Hz, prediction every 0.5 s)

| Tactic | When | Car does |
|---|---|---|
| intercept | farther than 80 m (back to follow under 45 m) and a node on the predicted road can be reached first | `aiGoto` hot: no speed limit, whole road (`driveInLane off`), aggression `chase.pursuitAggression` (0.75) |
| follow | otherwise | vanilla `chase` mode on the player (`chase.pressMode = "chase"`, default: aims ahead of the car and presses, does not match speed) or `aiFollow` (`"follow"`), aggression `chase.pursuitAggression` (0.75) |
| trail | suspect or unit more than 6 m outside the road edge (back under 2 m) | our `follow` on the suspect's tracks (works off-road) |
| pit | heat 3+ or 20 s pursuit, unit within 25 m behind, lined up (20 deg), next 80 m straight (radius > 150 m), 3 s of steady follow, 8 s cooldown, 8 per pursuit, and `pog_chase_pit` allows it (below) | our `pit` mode: align at the rear quarter, push, break off; result (spun / pushed / alignTimeout) read from telemetry |

Each choice is kept 2 s (no flapping); going off-road switches to trail at once and an unsafe PIT (3 m/s over
its speed limit, the car slowing under 6 m/s before the push, sight lost, off-road, 16 s without a result, or
`pog_chase_pit` withdrawing it) is called off at once. When our controller gives up in
trail or PIT (not stuck), vanilla AI follows for 8 s instead of the unit being written off.

### Pursuit commander (`command.lua`, 10 Hz, routes every 0.5 s)

Greyson's run on 2026-12-08: every unit chased the player the same way, so they matched his speed, drove his
exact path and crashed into each other. All units already shared one picture (`knowledge.lua`: last sighting,
dead reckoning, uncertainty); now a commander also gives each unit a job (always since the M2 drivers and
`chase.pursuitDriver` were removed 2026-12-11); the rolling box, parking at a stop and off-road trail still take
priority.

`predict.routes` gives the main predicted road (16 s ahead) plus up to 3 branch routes that leave it within
250 m. For every unit and route, `predict.intercept` says whether the unit can reach a node on it first.

| Role | Who | Car does |
|---|---|---|
| primary | closest unit; changes only when another is 40% closer and 40 m+ closer for 2 s | the pro tactics above (chase / intercept / trail / PIT) |
| cutoff | a free unit that can reach a route first; one unit per route, nodes 60 m+ apart; kept while it can still get there first (2 s grace), joins the chase within 40 m of the suspect | `aiGoto` to the intercept node, in lane, 32 m/s cap, aggression 0.7; radio "I'll cut it off ahead" |
| secondary | everyone else | `aiFollow` the unit ahead in a chain (primary, then the previous secondary) at aggression 0.6; off-road: our trail driver 30 m back |
| respond | primary and secondaries when sight is lost | drive to the believed position |
| search | the searching unit (kept while the search lasts) | roam around the last sighting |
| post | other units in a search | `aiGoto` to a node 300 m out on a free exit route (both directions); radio "I'm posted on an exit route" |

Cutoffs stay put through a short loss of sight. Role changes are logged (`role: Adam-36 cutoff n5`) and listed in
`status.json` (`chase.roles`).

### Backup and the rolling box (`squad.lua`)

Heat 2+ or a 30 s pursuit: dispatch sends up to `chase.maxBackups` (2) more units, placed out of view about
300 m ahead on the suspect's predicted road (fallback 200-350 m from it). Backups have their own callsign,
lights and siren, a commander role (their own tactics, no PIT, only if they end up primary), and their eyes count: a sighting by any unit keeps the pursuit
going and the closest seeing unit gives the arrest distance. In lost/search they converge on the believed
position. When the chase ends (or fewer are wanted) they switch to traffic, lights off, and go back to the
pool once out of view.

Rolling box (`chase.boxEnabled`): heat 2+ or 45 s, suspect 3-20 m/s on road, straight ahead, no PIT running,
three units within 60 m. Most-ahead unit = lead (our `boxLead`: in front, 3 m bumper gap), next = side
(`holdBeside` on the side it is on), last = rear (`follow` at 5 m). Slots held 1 s -> squeeze (lead drives
1.5 m/s slower than the suspect) -> pinned below 1 m/s -> arrest by the usual rule. Broken off when the
suspect goes faster than 25 m/s or off-road, a unit is lost or its driver aborts, forming takes over 30 s,
squeezing over 45 s, or a pinned car breaks out; 30 s cooldown, 2 per pursuit.

### Fresh cars ahead of the suspect (`pog_lib/swap_spots`, `fleet.placeAhead`, `drive.leadDrive`; `chase.swapAhead`, default on; unit-tested only)

Greyson 2026-12-11: make the 6 cars we have smarter at swapping in rather than adding more. In a pursuit with
eyes on the suspect, a fresh car (a backup, the replacement for a straggler sent back to the pool, or a respawn
for a stuck or shot-up unit) joins where he is about to be: on his predicted road (`pog_chase_predict.path`,
16 s or 2x the lead) about `chase.swapLeadS` (7) seconds of his driving ahead, clamped to 150-450 m, in his lane
(half the road's half-width right of the centre line, at most 2.5 m), facing his way and rolling at half his
speed (at most 25 m/s). Spots are tried in order of distance from the ideal, at most 10, and the first out of the
player's view gets the pool car. A straggler's replacement is asked for the same tick it leaves. Falls back to the
old placement (around the predicted point, or 200-350 m from him) when he is off the road, nothing ahead is hidden,
the pool has no parked car, or the setting is off. Log `fresh car placed N m ahead of the suspect (D m away, his
lane, node, m/s)`; status `placedAhead`.

Until he catches it the car **leads** (`u.lead`, status `roles[].leading`): whatever role the commander gives it,
it drives on along his predicted road to a point 150 m beyond itself at 0.8x his speed (min 8 m/s), so it never
stops or turns round in his road. It hands over (log `fresh car stops leading (why)`) once he is within 30 m
behind it or past it, slower than 5 m/s, off the road it is on, out of pursuit, or after 30 s.

His 2026-12-11 evening run (tapes `chase_02.json`): a fresh car placed 266 m ahead was given a cutoff at the node
it stood on, stopped in his lane round a bend and he hit it at 80 mph; side-road spots (a car pulling out to meet
him at the junction) were dropped at the same time.

### Boxing in a slow or stopped car (`contain.lua`, `blockade.lua`; `chase.containEnabled`, default on; unit-tested only)

A car that stops or crawls in a pursuit (under 2.5 m/s for half a second, a unit within 60 m) is contained the way
officers do it, instead of units driving into it:

- **Which way will it go** (`contain.predict`, 0..1 forward): what it is doing (rolling forward 0.9, rolling back
  0.1); standing 0.62; just backed up to make room 0.78 for 8 s; police only behind +0.15, only ahead -0.25; a wall
  or a police car within 2.5 m of an end rules that end out. Rooms come from four rays around the car (0.5 s).
- **Slots**, filled in this order by the best-placed unit for each: the end it will go for, the other end, the
  driver's side (or the open side), one unit in cover, the other side, more cover. An end or side a wall already
  blocks is left out. Units keep a slot they stand in; jobs are not swapped unless another unit is 6 m better.

  | Slot | Who | Driver command |
  |---|---|---|
  | `front` | from behind with room to pull out (8 m), or already ahead | `boxLead`, gap 2 m, closing 2.5 m/s, pass side = where it is / away from a wall: round the car and across its nose |
  | `nose` | a unit that comes head-on | `race` on a short straight corridor that ends 2.5 m from the nose (cap 6 m/s); `stop` once close |
  | `rear` | from behind | `follow`, gap 2 m, closing 2.5 m/s |
  | `left` / `right` | from behind | `holdBeside`, front bumpers level |
  | `cover` | from behind | `follow`, gap 12 m, 2.2 m to one side |
  | `hold` | a unit crossing the car's side within 20 m | `stop` (it would otherwise drive into the door) |

- **Low damage**: slots are approached at 2.5 m/s at most; a unit still too fast to stop short gets no slot until it
  has braked (a head-on one brakes at once); nobody is sent through the car's side.
- **Armed suspect** (shots on record): boxed in the same way, and the units that pin it return fire while it is
  a threat ("Fire discipline" below; Greyson 2026-12-09: "block in my car then while I'm trapped they shoot").
  Only under `chase.armedResponse = cautious` nobody goes to the bumpers: units behind hold cover 22 m back, 3 m
  apart; units ahead or to the side within 40 m stop where they are.
- **Pinned**: both ends blocked (unit within 7 m in its lane, or a wall) and the car at rest for 1.5 s: radio "boxed
  in and stopped". The arrest rule of the brain (stopped 5 s with a unit within 14 m) waits while the suspect is
  a threat (a shot the police perceived in the last 20 s, `pog_chase_shooting.threat`): nobody walks up to a car
  that is still shooting. The 5 s start when the threat is over.
- It ends when the car is faster than 6 m/s again ("box is broken", the direction is remembered), when sight is
  lost, or when a rolling box or PIT takes over. `pogStatus().contain` = `{active, pForward, escape, why, pinned,
  lastEscape, slots, rooms}`; log lines `blockade:`.

### When a PIT is realistic (`pog_chase_pit`, unit-tested only)

A PIT is a use of force, so the primary unit may only start one when all of this holds (first failing rule =
`pogStatus().pit.why`):

| Rule | Value | why |
|---|---|---|
| `chase.pitEnabled`, no rolling box or blockade running | | `disabled`, `boxing` |
| No bystander's car where a spinning car could go | 15 m behind to 3 s ahead (at least 30 m), 12 m to either side | `bystanders` |
| A vehicle a patrol car can turn | up to 6.5 m long, 2.4 m wide | `too big` |
| Speed the force justifies | 8-40 m/s (18-90 mph, Greyson 2026-12-10: "allow pitting up to 90 mph"; real policies stop near 45 mph, fun comes first); up to 45 m/s (100 mph) once shots were fired ("forced" level) | `too slow`, `too fast` |
| The suspect is not weaving or turning | yaw rate under 0.25 rad/s | `swerving` |
| A second unit close enough to pin the car afterwards | only with `chase.pitNeedsBackup` on (default off since 2026-12-10: a lone unit PITs too): within 200 m; not needed after 2 min of pursuit or after shots | `no backup` |
| Room on the side of the push | 4 m beside the car, measured with level rays now and 0.75 s and 1.5 s ahead | `no room` |

The side: the car spins towards the side the patrol car pushes from, so that side needs the room. With both sides
open a unit already 1 m to one side uses that side; a unit straight behind pushes from the right, which sends the
car to the roadside and not into oncoming traffic. While a PIT runs only a wall on its side or a bystander calls it
off. After a spin the blockade (above) boxes the car in at once for 6 s, even while it still slides (under 9 m/s;
it has "broken out" above 10 m/s). Limits: a drop beside the road is not seen, parked props without static
collision are not seen, and nothing of this has run in the game.

### Stuck units

A unit that stops moving for 8 s while it should drive, or whose driver aborts outside the cases above, is
"stuck": the brain goes `disabled` for 5 s, then the car returns to the pool and a car is placed 120-250 m
from the last known position, out of the player's view. A stuck backup is released and replaced by dispatch.
A patrol unit more than 700 m away for 15 s is moved closer.
Spawn spots: paved road nodes (drivability >= 0.6), 150-300 m from the player, outside the camera's view
cone + 15 degrees or behind static geometry; one-way roads in their direction.

### Lights

Light bar 2 (lights and siren) in stop/pursuit/lost/search, switched on after a 0.8-2.2 s reaction time (off at
once; `lightbar.lua`). Silent approach (Greyson's pick, 2026-12-09): gunfire nobody saw (heard, 911 call) while no
stop or chase runs sends units dark and quiet; all light up once one sees the suspect or gets within 150 m of the
believed position (`status.json` `chase.silentApproach`). Hearing ranges: handgun 300 m, shotgun 400, rifle 600. Headlights at night (`core_environment`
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

**Officers shoot back** by use-of-force rules (`shooting.lua`). Deadly force only against a current threat:
the police saw or heard the player fire (or took a round) within the last 20 s. Never for driving offenses,
fleeing or ramming; an armed suspect who stops shooting and drives off is chased, not shot at. Each officer
also needs eyes on the player, range (duty pistol 45 m; 35 % of cars carry a patrol rifle, used beyond 25 m,
out to 150 m) and a clear line of fire: no static geometry and no bystander's car within 1.5 m of the line or up
to 15 m past the player. A police car is in the way only where the line really passes through it: police rounds
pass police cars (`ignoreIds` of `pog_weapons_main.fire`, no friendly fire), so the units of a box can fire
with a colleague's car beside or behind the suspect. Greyson chose (2026-12-08) **only from a stopped car** (at most 3 m/s, real policy) as
the default: `chase.policeFireMode = realistic`; `action` also fires on the move, the car's motion widening
the spread (`pog_lib/gun_steadiness`). Officers draw first (0.8-1.6 s, also while still moving), fire
controlled pairs (0.3 s apart), pause 1.2-2.2 s. Spread = weapon spread x 2 (stress) x (1 + up to 1.5 for a
fast target) / `chase.policeAccuracy`, capped at 8x; they lead a moving car about half as much as they
should. Rounds come from `pog_weapons_main.fireFromVehicle` (shooter = the police car, tag `police:<callsign>`,
the gunshot plays at that car), so they damage the player's car like any round; the player is not injured
(not picked). Radio "returning fire!" at most every 20 s per unit. Settings `chase.policeShoot`,
`chase.policeFireMode`, `chase.policeAccuracy`, `chase.policeFireTeam`.

**Smarter police shooting (2026-12-10, Greyson's picks 1, 2 and 4; unit-tested only)** replaces three parts of
the paragraph above: when officers may fire, how well they aim, and where they fire from.

*Use-of-force ladder* (`force.lua`), one state for the whole chase, shown in POG Cops and `wanted().force`:

| Rung | When | Radio |
|---|---|---|
| holstered | traffic offenses, an ordinary chase, and whenever no chase or stop is on | - |
| drawn | heat level 3 or more, shots on the record, or a unit was rammed, while a chase or stop is on | lead unit: "felony stop. Guns out, hold your fire." (low priority) |
| free | the police perceived shots in the last 20 s (as before); **one hard ram** on a unit (20 mph or more into it) or **two rams in a minute**, for 25 s after the last (`chase.forceOnRam`); heat level `chase.weaponsFreeLevel` (5; 6 = never) in a live chase | dispatch: "... is ramming units / is a danger to the public. Cleared to fire." Shots need no clearance |

Cleared for heat or rams, they wait `chase.openFireDelayS` (4 s, plus or minus 1; 0 = no wait) before the first
shot, so the call is a warning (Greyson 2026-12-11: shots came the very second he reached the level). When he
shot first there is no wait, and shooting during the wait ends it. Each seated officer who is cleared and has the
suspect in his sights rolls his window down first (also during the wait): `pog_ballistics.setWindow` opens the
pane (the player's rounds pass it too) and the glass fades out over `WINDOW_ROLL_S` 1.5 s (the game has no
roll-down animation; the same `setMeshAlpha` fade as the player's own windows). He fires once it is down. Guns
holstered or the car back to the pool: windows up, glass back.
Stepping down from free takes 3 s ("hold your fire"). An arrest starts the ladder over. Rams are measured, not
guessed: the bodies' gap seen from above and the suspect's speed toward the unit just before contact; a unit
driving into the suspect, a PIT, a box or a blockade slot is not a ram. Each ram books `ramPolice` (10 points,
once per 20 s) and the unit calls it in. A car officers are cleared to fire on gets one more backup unit, like
an armed one. Units sent once guns are out carry **two officers and a patrol rifle**; before that 50 % have a
partner and 35 % a rifle (the rifle rides with the partner).

*Aim* (`marksman.lua`). Each officer has his own aim. The spread of his weapon is multiplied by

- 5 for a snap shot, falling to 2 while he keeps an open line on the car, over 4 s plus 0.03 s per metre
  (5 s at 30 m, 7 s at 100 m). The clock starts when he is cleared to fire, so the first pair is the loose one;
  it runs only on an open line (nothing and nobody in it), and 0.6 s without one throws the aim away.
- Swerving: what counts is how hard the car accelerates across his line of sight. Above 3 m/s² the aim stops
  settling, at 11 m/s² it is lost in under a second. Driving steadily, however fast, does not do this.
- Crossing (up to +2 at 0.35 rad/s across his view), the car's speed (up to +0.5 at 30 m/s), his own car's
  motion (`pog_lib/gun_steadiness`, the player's rule), distance (up to +1 at the far end of the weapon's range),
  night (x1.8, x1.3 when the car shows lights), the hold (below), and 1 / `chase.policeAccuracy`. Capped at x14.

In numbers (`marksman.hitChance`, a pistol at a stopped car's rear from 30 m): about one round in six for a snap
shot, two in three once settled; a box-in at 8 m cannot miss.

*Positions* (`firepos.lua`). Every car has a driver (left seat) and maybe a partner (right seat):

| Situation | Who fires | Hold (spread factor) |
|---|---|---|
| car driving, `realistic` | only the partner, out of the right window, at a car on his side up to 150° back; nearly straight ahead he leans out | window 1.0, lean 1.5 |
| car driving, `action` | also the driver, one hand out of his window, to his own side | driving 1.6 |
| car stopped | both from their own windows, braced: ahead, their own side, 40° across the hood | door 0.9 |
| on foot (test) | from behind the engine block on the side away from the suspect, over the hood | cover 0.8 |

The muzzle is where the officer is (window, door, cover), not the car's middle, and the car's own body blocks
his angle. A line is safe when no static geometry and no police car is in it, and no bystander's car within
1.2 m plus two sigmas of the shot's current spread (at most 3 m more) of it, or up to 25 m past the suspect: a
loose shot keeps more room, and an officer waits ("crossfire") until his aim is tight enough.
The fire team (`chase.policeFireTeam`, 2) now counts **cars**: both officers of a car on the team fire.

*The pass alongside* (`chase.alongsideShooter`, on). While officers are cleared to fire and the suspect keeps
driving between 9 and 54 mph, the nearest unit with a partner that is not boxing, blocking or PITting pulls up on
the suspect's **left** (the partner's window faces it; in `action` mode a car without a partner may take the
right), 1.6 m off its side with the front seats level with its front half, for at most 12 s, then drops back
for 10 s. It needs 1.2 m of spare road on that side and no traffic in that lane. With other units in the chase
the lead car keeps pressing; alone, it makes the pass itself. Driver mode `holdBeside` with a `gap`.

*Officers in the cars* (`chase.officerFigures`, on). The game's own seat system
(`gameplay_seatOccupants.setDummyOccupant`) shows a figure in each crewed seat, in navy; they leave with the car.
The game draws them only with its option "seat occupants" (`enableSeatOccupants`) on.

*Officer steps out* (`dismount.lua`, POG Cops button). The driver of the nearest stopped unit gets out
as the game's walking figure (vehicle `unicycle`, steered through its `playerController` by the vehicle
extension `pog_walker`), jogs round the car to cover, crouches, faces the suspect and fires from there when
cleared. His car stays put meanwhile. He goes back when the button is pressed again or the suspect drives off
(6 m/s and 35 m away), and is back in his seat at once if his car moves. No gun in his hand and no arm
animation (the figure has none). Nothing sends officers out by itself yet, and there are no roadblocks yet:
"fire from cover behind their cars" exists as this test only.

**Fire discipline and distance from an armed suspect** (2026-12-09, unit-tested only):

- **Fire team**: only the `chase.policeFireTeam` (2) nearest officers who can shoot (eyes on, in range, stopped
  in realistic mode) fire; an officer already firing stays on the team unless another is 5 m closer. The others
  keep their guns up and cover (`reason = "covering"`), so a stopped car is not shot at from every unit at once.
- **A car that leaves is not shot at**: at 10 m/s or more with the distance growing by 8 m/s or more, 4 s after
  its last shot, officers hold fire (`"fleeing"`) although the 20 s threat window is still open.
- **Magazines**: pistol 15 (.40: 13), rifle 30 rounds, then 2.8 s to reload (`"reloading"`).
- **Moving** (`chase.armedResponse`, changed 2026-12-09 on Greyson's feedback: backing off made shooting at the
  police end the fun): `aggressive` (default) keeps everything a chase has. Units stay at 4.5 m and 25 m, the PIT is
  allowed sooner and faster ("forced" level, below), the rolling box may form and the game's `chase` mode may
  press. Shots make the police end the chase sooner, not watch it from a distance. `cautious` is the first
  design: since officers only shoot from a stopped car, racing units keep 30 m (lead) and 45 m (others), which
  also puts the lead outside the 25 m a PIT needs, no rolling box (`"armed"`), no ramming `chase` mode.
  The one place this is decided is `pog_chase_heat.standsOff`.
- **Stopped**: the blockade (above) boxes the car in, and the fire team (the two nearest units, so the ones at
  its bumpers) returns fire from there as long as it is a threat; no arrest meanwhile. Under `cautious` units
  take cover 22 m back, 3 m apart, and the fire team fires from there.

**Bystanders and 911 calls** (`witness.lua`). Traffic within 120 m of a shot reacts with vanilla traffic's own
crash reactions: 60 % flee from the player (`fleePostCrash`), the rest pull over, 30 % honk; a car that takes
a round always flees and honks (once per car per 20 s). Civilians notice shots at half the police hearing
range; each one calls 911 with a 50 % chance, 20-50 s later (a driver whose car was shot always calls, 10-25 s
later). One call per incident (shots less than 60 s apart), none when a unit saw or heard the incident itself.
A caller within 60 m with a clear view describes the car: dispatch broadcasts it, books `shotsFired` or
`shootingAtCivilians` (16 points, violent) and units respond to the location (placed up to 25 m off,
confidence 0.3). A call without a description is radio only (nobody to look for). A 911 call is not a current
threat: it never allows officers to fire. Setting `chase.witnesses`.

## Player changes vehicle

A new player vehicle within 20 m of the old one (getting out on foot, or into a car right there) is the same
suspect: the police picture is kept. A switch to a car farther away clears the picture and every unit's eyes.

## Tick timing

`profile.lua` times each part of the 10 Hz chase tick (look, lookBackups, picture, brain, box, command, backups,
fire, driver, ...). A tick of 4 ms or more is logged with its breakdown (`slow tick with N unit(s) out, ...`, at
most every 10 s); averages and maxima per section are in `status.json` (`chase.tickProfile`).

## Chase recorder (`recorder.lua`, `pog_lib/chase_tape`; unit-tested only)

Every chase is recorded (Greyson 2026-12-11: "every bug you hit becomes a test, and it is the data a learned
driving model would need later"). From the first traffic stop / pursuit / lost / search tick until the outcome (or
3 s back on patrol), 5 samples a second: the player's car (pose, throttle, brake, steering, gear: asked from the
car each sample, `adapter.requestDriverInputs`), every police car (pose, our driver's throttle/brake/steering from
its telemetry, role, driver mode, tactic, light bar, callsign, car and tier) and the chase (state, wanted level,
seen, picture); events (state changes, radio, gunfire, 911 calls, `MARK n` from the mark key, outcome). The tape
(`chase_tape` format v1: number rows per frame, discrete values as changes only, the road nodes within 400 m of
the player's path) goes to `settings/pog/chase/tapes/chase_NN.json` (compact JSON; `chase.tapeKeep` slots, 20,
oldest overwritten; `index.json` lists them with date, length, cars, outcome). Tapes under 5 s are not written.
POG Control > Tools > Reports **Save chase tape** writes the chase so far. Settings `chase.recordTapes` (on),
`chase.tapeKeep`. Writing a long tape takes one frame at the end of a chase (a few MB of JSON at most).

Replay: `luajit tools/replay_chase.lua <tape.json> [from_s to_s]` plays a tape through today's chase code on the
fake engine and prints the recorded vs replayed states, role changes, outcome and notable log lines. Open loop: the
player and the police cars move exactly as recorded (each car the replayed chase brings from the pool follows the
next recorded police car), the decisions are made again. To keep a bug: copy the tape into
`tests/fixtures/chases/` and assert on `require("chase_replay").run(tape)` (`r.states`, `r.roleChanges`,
`r.outcomes`, `r.count("text")`, `r.h` for the engine) in a spec; `tests/spec/chase_replay_spec.lua` shows how.
Limits: the fake world has no buildings (units see further than in game); cars do not react to the replayed
decisions (a closed-loop driver run is `tests/support/sim_drive.lua`).

## Test tools (POG Cops app)

The squad test ("N cops behind me") places its cars in line behind him only while the squad forms
(`state.soloPlaced` < `soloBackups`); a refill later in that chase comes the usual way, out of view. In-line spots
must be on the road (a bend puts straight back in the verge); the nearest-node fallback is behind him unless he
is stopped.

UI app "POG Cops" (polls `pog_chase_main.pushTestUi()`, event `PogCops`). Since 2026-12-11 its buttons are the
`cops` and `heli` groups of the dev-tools registry (`pog_ui_devtools`, also in POG Control > Tools): add a button
with `pog_ui_devtools.register{ id, group = "cops", label, hint, run }` instead of editing the app. **1 cop behind me** (`solo()`: chase
reset, one sedan from the pool placed in line ~3 m behind the player's bumper at the player's speed; further back
if a car or wall is there, else the nearest road node within 40 m; wanted level 3, no backup until `reset()`),
**Spawn patrol** (`spawn()`), **Make me wanted** (`offense("stolen")`), **Remove all cops** (`clearCops()`: every
car back to the pool, none placed until spawn/solo), **Reset chase**; steppers for backup units and aggression,
PIT / box switches (folding sections Driving / Shooting / Helicopter; every other chase setting is in POG
Control > Settings > Cops), and a list of units (role, distance, mph, lights).
Police gunfire: a tag "guns out" / "cleared to fire (shots | ram | heat)", switches **Officers shoot**,
**Shooter alongside**, **Officers in seats**, a stepper **Fire at heat** (level 3-5, never), and the button
**Officer steps out** (`officerStepOut()`).

## Settings

`chase.enabled`, `chase.pursuitAggression` (0.75),
`chase.pressMode` (chase | follow; only when the race driver is off or has no corridor),
`chase.raceDriver` (on), `chase.raceWallCheck` (on), `drivers.raceMaxSpeed` (80 m/s),
`chase.pitEnabled`, `chase.pitNeedsBackup` (off), `chase.maxBackups` (2), `chase.boxEnabled`, `chase.containEnabled`, `chase.spawnMinM`, `chase.spawnMaxM`,
`chase.relocateM`, `chase.responseSpeed`, `chase.searchSpeed`, `chase.pursuitSpeedCap` (0 = AI decides),
`chase.radioToasts`, `chase.gunfireReactions`, `chase.shotUnitsDropOut`, `chase.unitToughness`, `chase.policeShoot`, `chase.policeFireMode`,
`chase.policeAccuracy`, `chase.policeFireTeam` (2 cars), `chase.weaponsFreeLevel` (5), `chase.openFireDelayS` (4), `chase.forceOnRam` (on),
`chase.alongsideShooter` (on), `chase.officerFigures` (on), `chase.armedResponse` (aggressive), `chase.witnesses`, `chase.noPlateStops`, `chase.recordTapes` (on), `chase.tapeKeep` (20), `chase.swapAhead` (on), `chase.swapLeadS` (7 s). Fleet: cars by wanted level, see `docs/fleet.md` (`pool.size` 9, `pool.fastCars` 3, `pool.pursuitCars` 3, `pool.fleetMode` tiered | all). Units fallen far behind go back to the pool (`pog_chase_straggler`).

## Unverified in game

- Fresh cars ahead: a pool car materialized rolling at half his speed on his road (the start speed, whether
  the race driver picks it up without a lurch), and whether 150-450 m ahead feels right in a real chase.
- Chase recorder: `input.throttle/brake/steering` and `electrics.values.gearIndex` asked from the player's car
  (`adapter.requestDriverInputs`), `jsonWriteFile(path, data, false)` (compact), the frame a long tape takes.
- Boxing in: everything. In particular `boxLead` round a standing car (pull-out room, the angle it ends at),
  whether 2 m bumper gaps hold a car, `be:getObjectOOBB*` for the suspect's size, rays at 0.5 m for the rooms.
- Race driver (everything): `FILTER_AI` inputs from our own driver, `obj:getStaticFrictionCoef`, wheel
  `lastSlip`/`downForceRaw`, `sensors.gz`, node radius as half the road width, wall rays at 0.8 m above the node,
  hand-overs between the race driver and the game's AI, the cost of a corridor on the real map.
- `ai.setMode("follow")` with `setTargetObjectID` as a pursuit driver (atlas notes a suspicious id comparison
  in `setTargetObjectID`); `ai.setSpeedMode("legal")`; `ai.setTarget(node)` routing over long distances.
- Road edge fields `speedLimit`, `drivability`, `oneWay`, `inNode` in `map.getMap()` (defaults used if absent).
- Commander: vanilla `ai.setMode("chase")` with `setTargetObjectID` (documented mode, never run by us); `aiFollow`
  on a police car for secondaries; whether 32 m/s in-lane cutoffs arrive in time.
- M3: `ai.setAggression`, `ai.setAvoidCars`, `driveInLane("off")` with speed mode `off` (hot goto); whether vanilla
  follow at aggression 0.9 takes good lines; our PIT and box modes against a real car (contact physics, tuning of
  `pitPush`, `boxSqueezeSpeed`); `core_environment.getLightState`; `electrics.setLightsState`; node radius as half
  road width (off-road detection).
- Shot-up units: `pog_adapter.resetVehicle` right before the pool parks the car (same order as the
  self-test); whether the damage points match how fast a car really dies from our rounds.
- Police fire: how the numbers feel (ladder thresholds, 4 s aim settle, the holds); muzzles are points beside
  the car with no gun model. Ram detection against real contact (the suspect's speed drops within one 0.1 s
  tick). The pass alongside: `holdBeside` at 1.6 m beside a moving car, the room rays.
- Officers in the seats: `gameplay_seatOccupants` getSeats / setDummyOccupant / clearDummyOccupants on our pool
  cars (read in the game's Lua, never called by us in game), whether every police config has the occupant
  slots, the navy colour (set by answering the game's three `math.random(64, 240)` calls), 89 kg per figure.
- Officer on foot: everything. Spawning `unicycle` next to a car (how long the game hitches, whether it falls
  over or clips the door), `playerController` driven without a camera (walk, sprint, crouch, facing through
  `setCameraControlData`), whether the game's traffic or other systems mind an extra walking figure.
- Bystanders: `pog_adapter.trafficReact` (traffic role `setTarget` / `setAction("fleePostCrash" | "pullOver")`,
  vehicle `honkHorn`, all from the atlas, actions called without arguments).
- `ui_message` toasts for radio calls. No night, weather or lights-off detection yet; traffic does not block
  line of sight (static rays only). The chase clock is the scheduler's real time, so a paused game keeps
  counting search time.

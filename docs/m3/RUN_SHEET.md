# Milestone 3 run sheet (pursuit AI)

About 40 minutes. Nothing to send back: say "done" in the thread and the results are read from your user
folder (`settings/pog/status.json`, `settings/pog/chase/history.json`, `beamng.log`). Everything here is
unit-tested only, so note anything that looks wrong (where, what the overlay label said).

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed. Start the game afterwards.
2. **Freeroam > West Coast USA**, a fast car (you will be chased by fast cops now), **Borderless** display mode,
   traffic off for runs 1-6.
3. POG Control: **Debug overlay** on. GE console (`~`): `pog_core_main.dumpStatus()` once.
4. To skip the build-up, make yourself wanted: `pog_chase_main.offense("stolen")` (level 3). The next unit that
   sees you chases on sight. `pog_chase_main.spawn()` puts a unit near you again.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Fleet | Get chased a few times (`pog_chase_main.reset()` + `offense("stolen")` + `spawn()` between) | Only fast modern cars: Bastion V8 (marked/unmarked), interceptors, Roamer police/sheriff SUVs. No tiny or old cars | 4 min |
| 2 | Intercept | Wanted, drive straight at a junction-rich area at 50-70 mph with the unit far behind | Log/overlay: "tactic: intercept". It cuts across for where you are going instead of tailing you; drives on the whole road | 5 min |
| 3 | Race lines | Twisty road at speed (canyon roads) | It brakes late, takes the inside of bends, keeps up with a fast car. Tell me if it is too timid or crashes a lot | 5 min |
| 4 | Off-road | Leave the road into open terrain, weave around, come back | "suspect is off-road, I'm following" call; it drives your tracks (our controller, capped at 56 mph); back on the road it returns to vanilla driving | 5 min |
| 5 | PIT | Wanted, on a long straight at 25-45 mph, let it get right behind you | "attempting a PIT", it moves to your rear quarter and pushes in; then "PIT successful" (you spun) or "unsuccessful". Never above ~55 mph, never into a bend | 5 min |
| 6 | Backup + box | Stay in the chase for 30 s+ at 25-40 mph on a long straight | "requesting backup", two more units "responding" (they come from ahead). With three cars close: "set up a rolling box", one gets in front, one beside, one behind; "slowing it down"; stop and you get "boxed in and stopped", then arrest | 8 min |
| 7 | Pull over | `pog_chase_main.reset()`, then speed past a patrol unit (radar stop) and pull over | It pulls in about 7 m behind you, a bit to the left, and stops there (not in the middle of nowhere); ticket after 4 s | 3 min |
| 8 | Night | Set the time of day to night (Environment settings), get chased | Cop headlights: low beams on patrol, high beams in the chase; backup too | 3 min |
| 9 | Traffic | Traffic on, one more chase | Cops steer around traffic (avoid cars on); note crashes into traffic | 3 min |
| 10 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Useful console lines:

```lua
pog_chase_main.offense("stolen")  -- wanted (level 3): chased on sight, PIT and box allowed
pog_chase_main.spawn()            -- put the unit near you again (out of view)
pog_chase_main.reset()            -- forget the chase and your record, backup goes home
pog_core_main.setSetting("chase.pitEnabled", false)   -- no PITs
pog_core_main.setSetting("chase.boxEnabled", false)   -- no boxing
pog_core_main.setSetting("chase.maxBackups", 0)       -- no backup (0-3)
pog_core_main.setSetting("chase.pursuitAggression", 0.7) -- calmer driving (0.3-1)
pog_core_main.setSetting("chase.pursuitDriver", "aiFollow") -- the M2 driver, for comparison
```

What I check afterwards: tactic changes and PIT/box results in `beamng.log` ("tactic:", "rolling box"), the
`tactics`, `squad` and `backupUnits` sections of `status.json`, any "reports engine error" line (for example
`aiAggression` if `ai.setAggression` does not exist in this version), and scorecards in `history.json`.

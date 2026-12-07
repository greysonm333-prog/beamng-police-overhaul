# Milestone 2 run sheet (first chase slice)

About 30 minutes. Nothing to send back: say "done" in the thread and the results are read from your user
folder (`settings/pog/status.json`, `settings/pog/chase/history.json`, `beamng.log`).

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed. Start the game afterwards.
2. **Freeroam > West Coast USA**, an ordinary car, **Borderless** display mode. Traffic off for now.
3. POG Control: **Debug overlay** on. The police car gets a label with its callsign, state and level.
4. GE console (`~`): `pog_core_main.dumpStatus()` once. Status should show `pog_chase_main` loaded.

Within a few seconds of loading, one police car is placed on a road 150-300 m from you where you cannot see
it, and patrols in traffic mode. Radio calls show as on-screen messages ("Adam-21: ...").

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Patrol | Drive normally at the limit for 2 min. Find the patrol car (overlay label) | It drives like traffic, lights off; it never pops in where you are looking | 3 min |
| 2 | Radar stop + ticket | Pass the patrol car (front or back) at about 20 mph over the limit, then pull over and stop within 40 m of it | "radar hit" call, lights + siren, it follows you; after 4 s stopped: "pulled over", chase over: ticket | 3 min |
| 3 | Failure to yield | Speed past it again, keep going for 30 s | "failing to yield", "still with it" every 15 s, it chases you (vanilla follow driver) | 3 min |
| 4 | Lose it | Break line of sight (turns, buildings) and keep going | "lost sight", it drives to where you were last seen; after ~25 s "searching"; it roams that area | 5 min |
| 5 | Escape | Stay hidden far away for 3 minutes | "no further sign", chase over: escape. Then it patrols again; if it sees you later it chases on sight (you are wanted) | 4 min |
| 6 | Arrest | Get chased again, then stop and let it pull up behind you; wait 5-10 s | "in custody" (or "complying" if it stops farther away), chase over | 3 min |
| 7 | Trail driver | `pog_core_main.setSetting("chase.pursuitDriver", "trail")`, then repeat run 3 for a minute | Our controller follows your trail at a speed-dependent gap (it is capped at 25 m/s / 56 mph) | 3 min |
| 8 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Useful console lines:

```lua
pog_chase_main.spawn()            -- put the patrol car near you again (out of view)
pog_chase_main.offense("stolen")  -- make yourself wanted: the next unit that sees you chases on sight
pog_chase_main.reset()            -- forget the chase and your record
pog_core_main.setSetting("chase.enabled", false)  -- chase off (needed for the M1 driver commands)
```

If a police car gets stuck for 8 s it should give up ("I'm stuck") and be replaced near your last known
position after ~5 s. Note anything that looks wrong (where, what the label said); the log has the rest.

# Milestone 3 run sheet 2 (pursuit commander)

About 25 minutes. Nothing to send back: say "done" in the thread (videos welcome) and the results are read from
your user folder (`settings/pog/status.json`, `settings/pog/chase/history.json`, `beamng.log`). Unit-tested only.

What changed since your last run: the cops now get **roles** from a commander that uses the shared police picture.
One primary presses you (vanilla "chase" mode, which aims ahead of your car instead of matching your speed),
the others follow police cars at a distance or drive to cut you off on a *different* road you might take, and in a
search they post on the exit roads. Driving is calmer (aggression 0.75; cutoffs stay in lane, max ~72 mph).

Test settings such as `chase.pursuitDriver` are no longer saved: your old saved "trail" value is dropped on load,
so every run starts on the pro driver. Set one in the console if you want it for one session only.

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed.
2. **Freeroam > West Coast USA**, a fast car, **Borderless** display mode, traffic off for runs 1-4.
3. POG Control: **Debug overlay** on.
4. Wanted on demand: `pog_chase_main.offense("stolen")` (level 3) then `pog_chase_main.spawn()`.

5. New UI app **POG Cops** (add it in the UI apps menu): **1 cop behind me** gives a one-on-one with a fast sedan
   and no backup (PIT and keep-up test); **Remove all cops**, **Spawn patrol**, switches for backup/PIT/box.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Primary | Wanted, drive 50-70 mph through town | The primary stays on you and presses (closes in, does not sit at your speed, does not trace every lane change you make) | 4 min |
| 2 | Roles | Stay in the chase 30 s+ so two backups come | Radio "I'll cut it off ahead": a unit shows up ahead on a side road or the road you were about to take. The other one hangs back behind a police car. No two cops in the same spot | 6 min |
| 3 | Junctions | With the cutoff out, take a turn it did not cover, then one it did | The commander re-plans: a cutoff on a dead route joins the chase; units keep apart, no pile-ups | 5 min |
| 4 | Search | Break line of sight and hide 30 s+ | Primary/backups drive to where you were, one searches, others radio "posted on an exit route" and wait on roads out of the area | 5 min |
| 5 | Traffic | Traffic on, one more chase | Fewer crashes into traffic, walls and each other than last time; note each crash (where, which role from the overlay/log) | 4 min |
| 6 | One-on-one | POG Cops > 1 cop behind me, long straights at 25-45 mph, then fast | It keeps up, tries a PIT on a straight, no other cop joins | 4 min |
| 7 | Sirens | Shoot near a patrol unit it cannot see, then speed past one | Shot: it comes dark and quiet, lights up when it sees you. Speeding: lights and siren come on 1-2 s after it decides, not instantly | 3 min |
| 8 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Useful console lines:

```lua
pog_chase_main.offense("stolen")  -- wanted (level 3)
pog_chase_main.spawn()            -- put the unit near you again
pog_chase_main.reset()            -- forget the chase, backup goes home
pog_core_main.setSetting("chase.pursuitAggression", 0.6)  -- calmer (0.3-1)
pog_core_main.setSetting("chase.pressMode", "follow")      -- primary uses vanilla follow again, to compare
pog_core_main.setSetting("chase.maxBackups", 3)            -- one more unit (more cutoffs)
```

What I check afterwards: `pursuit driver:` and `role:` lines in `beamng.log` (who had which job and when it
changed), `tactic:` lines for the primary, "stuck" / "disabled" lines, `chase.roles` in `status.json`, and any
"reports engine error" line (for example if the vanilla `chase` mode is not accepted).

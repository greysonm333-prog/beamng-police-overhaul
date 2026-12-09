# Milestone 3 run sheet 3 (race driver)

About 20 minutes. Nothing to send back: say "done" in the thread (videos help a lot) and the results are read from
your user folder (`settings/pog/status.json`, `beamng.log`). **Unit-tested only: this is the first time this driver
runs in the game**, so the first two runs are about "does it drive at all".

What changed: the cop on your tail and the one behind it no longer use the game's AI (which rams you on purpose or
sits at your speed). They get the road ahead from the police picture (route to you, the road you will probably
take, walls, other cars) and drive it on their own racing line at the grip limit: brake late, clip the apex, be
ready for a turn you could still make. The game's AI only takes over to turn a car round or when there is no road.

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed.
2. **Freeroam > West Coast USA**, a fast car, **Borderless**, traffic off for runs 1-4, POG Control: **Debug overlay** on.
3. Radio messages only show with the POG scanner fitted, or turn on POG Control > **Radio without scanner (test)**.
4. UI app **POG Cops**: **1 cop behind me** gives a one-on-one with a fast sedan and no backup.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Does it drive | POG Cops > 1 cop behind me, drive off gently on a straight road, 30-40 mph | The cop pulls away smoothly and follows about two car lengths behind. Bad signs: it does not move, steers the wrong way, weaves, or brakes for nothing | 2 min |
| 2 | Corners | Same cop, drive through town at 40-60 mph with several 90 degree turns | It brakes before the corner (not in it), turns in on a clean line, stays on the road and off the walls, and is back on your tail after the corner. It should not trace your exact lane changes | 4 min |
| 3 | Fast | Highway, as fast as you like, then brake hard to 30 mph | It keeps up to about 130 mph, closes the gap when you lift, and does **not** ram you when you brake hard (a light touch is a note for me, a hit is a bug) | 3 min |
| 4 | Juke | In town, fake one way at a junction and take the other at the last moment; then a U-turn | It slows for the junction with you and takes your turn. After your U-turn it turns round (game AI for a moment, clumsier) and races again | 4 min |
| 5 | Off-road | Leave the road across a field and come back on | It follows your tracks over the grass at a sane speed and goes back to racing on the road | 3 min |
| 6 | Traffic and backup | Traffic on, backups on (POG Cops switch), one normal chase | Racing cops pass traffic instead of hitting it, the second cop hangs back about 25 m and does not hit the first one | 4 min |
| 7 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Useful console lines:

```lua
pog_core_main.setSetting("chase.raceDriver", false)        -- old driving (game AI) to compare
pog_core_main.setSetting("chase.pursuitAggression", 0.6)   -- uses less of the grip (0.3-1, default 0.75)
pog_core_main.setSetting("chase.raceWallCheck", false)     -- if cops hug the middle of wide roads or stop for nothing
pog_core_main.setSetting("drivers.raceMaxSpeed", 45)       -- top speed in m/s (default 60 = 134 mph)
```

What I read afterwards: "no race corridor" lines in `beamng.log` (why a unit left the race driver: uTurn, noRoute,
noRoad, headOn, driver ...), driver aborts (`offLine`, `stuck`), `chase.race` and the units' `raceState`, `grip`,
`gripScale`, `gap` in `status.json`, "slow tick" lines, and any "reports engine error" line.

If run 1 fails outright (car does not move or steers the wrong way), turn the race driver off with the first
console line and carry on with the other threads' run sheets: everything else works without it.

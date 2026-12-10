# Milestone 3 run sheet 3 (race driver)

About 35 minutes. Nothing to send back: say "done" in the thread (videos help a lot) and the results are read from
your user folder (`settings/pog/status.json`, `beamng.log`). **Unit-tested only: this is the first time this driver
runs in the game**, so the first two runs are about "does it drive at all". Runs 7-10 are the new boxing-in logic, 11-12 the police shooting changes, 13-15 the PIT rules, 16 off-road with backup (all first time in game).

What changed: the cop on your tail and the one behind it no longer use the game's AI (which rams you on purpose or
sits at your speed). They get the road ahead from the police picture (route to you, the road you will probably
take, walls, other cars) and drive it on their own racing line at the grip limit: brake late, clip the apex, be
ready for a turn you could still make. The game's AI only takes over to turn a car round or when there is no road.

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed.
2. **Freeroam > West Coast USA**, a fast car, **Borderless**, traffic off for runs 1-4, POG Control: **Debug overlay** on.
3. Police radio messages always show on screen (the scanner item is gone, 2026-12-10).
4. UI app **POG Cops**: **1 cop behind me** gives a one-on-one with a fast sedan and no backup.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Does it drive | POG Cops > 1 cop behind me, drive off gently on a straight road, 30-40 mph | The cop pulls away smoothly and follows about two car lengths behind. Bad signs: it does not move, steers the wrong way, weaves, or brakes for nothing | 2 min |
| 2 | Corners | Same cop, drive through town at 40-60 mph with several 90 degree turns | It brakes before the corner (not in it), turns in on a clean line, stays on the road and off the walls, and is back on your tail after the corner. It should not trace your exact lane changes | 4 min |
| 3 | Fast | Highway, as fast as you like, then brake hard to 30 mph | It keeps up to about 130 mph, closes the gap when you lift, and does **not** ram you when you brake hard (a light touch is a note for me, a hit is a bug) | 3 min |
| 4 | Juke | In town, fake one way at a junction and take the other at the last moment; then a U-turn | It slows for the junction with you and takes your turn. After your U-turn it turns round (game AI for a moment, clumsier) and races again | 4 min |
| 5 | Off-road | Leave the road across a field at a shallow angle, weave a little, and come back on | It leaves the road where you did (it does not overshoot the spot), follows your tracks over the grass at a sane speed, and goes back to racing on the road | 3 min |
| 6 | Traffic and backup | Traffic on, backups on (POG Cops switch), one normal chase | Racing cops pass traffic instead of hitting it, the second cop hangs back about 25 m and does not hit the first one | 4 min |
| 7 | Stop, one cop | 1 cop behind me, drive 30 mph, then stop in the road and stay stopped | Radio "block it in". The cop does **not** hit you: it pulls out, passes and stops at an angle across your nose, a couple of metres ahead. You get arrested after about 5 s | 2 min |
| 8 | Rock it | Same, but keep creeping: forward a little, stop, reverse a little, stop (stay under 10 mph) | Tell me whether it blocks the end you were about to use. If you then floor it: "box is broken" and the chase goes on | 3 min |
| 9 | Wall | Stop with your nose 1-2 m from a wall or barrier | The cop comes to your **rear** bumper instead (you can only reverse) | 2 min |
| 10 | Several cops | Backups on, normal chase, then stop | One across the nose, one at the rear, one beside your door, any others hang back. Nobody rams your side. Note any hit: who, how hard | 4 min |
| 11 | Shots, moving | Backups on. In a chase fire a few shots (any direction), keep driving at 30-60 mph | Cops do **not** drop back: the lead stays on your bumper and goes for a PIT sooner (up to about 100 mph), others may box you. Nobody shoots while driving. (A build from before this change drops back to about 30 m instead) | 3 min |
| 12 | Shots, stopped | Backups on. Fire again, then stop and stay stopped; keep firing now and then | Units box you in as in run 10 (nose, rear, door), and the **two** nearest return fire in pairs from there while you keep shooting. No arrest while you shoot. Stop shooting: about 20 s later they stop firing, 5 s after that you are arrested. Note any cop car that gets hit by police fire, or cops that never fire. (A build from before this change: they stop about 20 m back and you are arrested after 5 s) | 4 min |
| 13 | PIT, open road | Get to 3 stars or keep a chase going for 20 s, then cruise at 30-40 mph on a straight open road with no traffic | Radio "attempting a PIT". The cop comes up beside your **rear** wheel (from the right if it was straight behind you), touches, steers in. If you spin: the others box you in at once | 4 min |
| 14 | PIT, no room | Same chase, but drive 30-40 mph along a wall or barrier on one side, then between two walls (tunnel, bridge) | It pushes only from the open side, and never between two walls or next to traffic | 3 min |
| 15 | PIT, too fast | Same chase at 60 mph and more | No PIT attempt above about 90 mph (after you have fired shots: up to about 100 mph). Runs 3, 13 and 15 are redone in RUN_SHEET_4 after the 2026-12-10 fixes | 2 min |
| 16 | Off-road, with backup | Backups on, normal chase, then leave the road at 30-40 mph across open ground towards another road a few hundred metres away, and join that road | The lead cop turns off where you did and stays on your tracks (no wide swing, no spin). Another unit should be on or near the road you come out on. Log: `role: ... cutoff` while you were in the field | 4 min |
| 17 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Useful console lines:

```lua
pog_core_main.setSetting("chase.raceDriver", false)        -- old driving (game AI) to compare
pog_core_main.setSetting("chase.pursuitAggression", 0.6)   -- uses less of the grip (0.3-1, default 0.75)
pog_core_main.setSetting("chase.raceWallCheck", false)     -- if cops hug the middle of wide roads or stop for nothing
pog_core_main.setSetting("drivers.raceMaxSpeed", 45)       -- top speed in m/s (default 60 = 134 mph)
pog_core_main.setSetting("chase.containEnabled", false)    -- old behaviour at a stop (one cop pulls in behind)
pog_core_main.setSetting("chase.pitNeedsBackup", true)     -- a PIT waits for a second unit (default off: a lone cop PITs too)
pog_core_main.setSetting("chase.armedResponse", "cautious") -- after shots cops keep 30-45 m back (default: aggressive)
```

What I read afterwards: "no race corridor" lines in `beamng.log` (why a unit left the race driver: uTurn, noRoute,
noRoad, headOn, driver ...), driver aborts (`offLine`, `stuck`), `chase.race` and the units' `raceState`, `grip`,
`gripScale`, `gap` in `status.json`, `blockade:` lines and `chase.contain` (who took which slot, which way it
expected you to go), `chase.pit` (why a PIT was not allowed: no backup, no room, bystanders, too fast ...), "slow tick" lines, and any "reports engine error" line.

If run 1 fails outright (car does not move or steers the wrong way), turn the race driver off with the first
console line and carry on with the other threads' run sheets: everything else works without it.

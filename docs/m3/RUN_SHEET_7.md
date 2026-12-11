# Run sheet 7: turn-rounds, PIT data, catch-up, off-road ground (2026-12-11 night)

What changed after your 2026-12-11 evening list (all unit-tested or simulated, none run in game yet):

- **One-way roads:** a cop that has to turn round on a road the map marks one-way (often one side of a divided
  road) no longer hands over to the game's AI for it (90 such hand-overs in your morning log). The log's
  "road index ready" line now also says how many roads are one-way, and how many of those have lanes both ways
  (a sign the map's flag is wrong).
- **Three-point turn:** on a road too narrow to turn round in one sweep, the race driver does its own three-point
  turn (forward on full left lock, reverse on full right lock, up to 7 legs, creeping at 5 mph) instead of the
  game's AI. It works with arcade and realistic gearboxes in the simulation; the gearbox part is the least
  certain in game.
- **PIT contact log:** every PIT contact writes one line: both speeds, the angle of the cop's nose into your car,
  how hard it pushes sideways, where on your car it hit, and how far you spun in the next 2.5 s. These are the
  numbers the PIT gets tuned from next.
- **Learned grip:** each cop car learns its real grip from how hard it actually corners, keeps it between chases,
  and only lowers it when it really slides or runs wide.
- **Catch-up mode:** a cop more than 80 m behind you plans every corner and brake on all the grip it has learned
  (no safety margin) until it is within 50 m again. Not while it holds back from a suspect who has been shooting.
- **Off-road ground:** off-road on your tracks, the cop checks the ground beside them with a few rays down (about
  7 microseconds each, remembered per metre of ground). A ditch, a steep drop or a steep bank beside your tracks
  narrows the room it may use there. **POG Control > Settings > chase.raceGroundCheck** turns it off.
- **Rubber-banding (your pick, medium):** a cop more than 60 m behind you (all of it by 160 m) gets hidden help:
  a forward push while it is on the throttle (medium: about 0.1 g) and a push down into the road (medium: 0.15 g
  more load, so about 12% more grip; it plans its corners on that). Only cops on our race driver that can see
  you, not one holding back from a suspect who has been shooting. **POG Control > Settings > chase.rubberBand**
  slider: 0 = off (strict physics), 50 = medium (default), 100 = strong. It reads the slider live, mid-chase.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Three-point turn | POG Cops **1 cop behind me** on a narrow two-lane road, drive past it the other way and keep going | The cop turns round in a few legs by itself; log "three-point turn (road N m wide ...)" then "turned round in N legs" | 2 min |
| 2 | Turn on a divided road | Same on a highway with a median: pass it the other way | It turns round (sweep or three-point) instead of "no race corridor (uTurn, oneWay)" | 2 min |
| 3 | PIT data | 1-2 stars, **1 cop behind me**, let it PIT you 5+ times at 30-70 mph | One "PIT contact:" line per attempt; tell me which ones spun you | 5 min |
| 4 | Catch-up | **1 cop behind me** in the same car on a long straight, floor it until it is far back | Log "catch-up mode on (N m behind)", then "off" once it is within 50 m; it gains on you | 3 min |
| 5 | Off-road ditch | Drive off-road along a ditch or the edge of a drop, a cop on your tracks | Log "steep ground beside the suspect's tracks"; the cop stays on your line instead of sliding in | 3 min |
| 7 | Rubber band | Run 4 again with **chase.rubberBand** at 0, then 50, then 100 | At 0 it gains slowly or not at all; at 50 and 100 it closes in faster. Log "rubber band on (N m behind ...)". If the log says "reports engine error: rubberBand", the push call failed in game | 6 min |
| 6 | Log header | Load the level | "road index ready: ... N one-way (M of them with lanes both ways)" | 10 s |

## Log lines read afterwards

- `unit N: three-point turn (road W m wide, S mph)`, `turned round in N legs`, or `no race corridor (kturn, why)`
  (`no_drive` / `no_reverse` would point at the gearbox).
- `PIT contact: unit X mph, suspect Y mph, nose N deg in, pushing Z m/s sideways, D m from the rear bumper on the
  left; then yaw up to ... deg/s, turned ... deg in 2.5 s`.
- `unit N: catch-up mode on/off (N m behind)`; `dropping back` lines now show the learned grip scale.
- `unit N: rubber band on/off (N m behind, P% of the setting's S%)`; `car N reports engine error: rubberBand`
  would mean the game refused the push.
- `unit N: steep ground beside the suspect's tracks at K points ahead`.

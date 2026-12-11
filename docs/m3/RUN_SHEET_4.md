# Milestone 3 run sheet 4 (PIT and close following)

About 12 minutes. For the fixes after your 2026-12-10 run ("never tried to pit me", "way too timid", "when i slowed
down, the cop slowed down as well way too quick", "it brakes in the middle and doesn't commit", "allow pitting up to
90 mph"). **Unit-tested and simulated only, not run in the game yet.** Nothing to send back: say "done" in the
thread (a video helps a lot) and the results are read from your user folder (`beamng.log`, `settings/pog/status.json`).

What your log showed, and what changed:

- First chase: no PIT because **PIT needs backup** was on (a lone cop waited 2 minutes), and after your shots
  **After shots** was on "Hang back". PIT needs backup is now **off by default**.
- Second chase: two PITs were tried. Both began with the cop **braking**: the PIT move was capped at 56 mph, far
  below the speed it arrived at. One timed out lining up at about 55 mph, one pushed for 1.2 s and gave up. Now the
  PIT move runs at chase speed, closes faster, pushes for 2.5 s without touching the brake, and is allowed up to
  **90 mph** (100 mph after shots), after 20 s of chase, again 8 s after a miss, up to 8 times a chase.
- Slowing down with you: the cop braked gently from far back as soon as it was closing on you. Now it keeps its
  speed and brakes late, and sits closer: about 20 ft behind at 40 mph and 30 ft at 80 mph with aggression at 1.
- "The game's AI drives" 35 times in two sessions (no route over the road map, even 25 ft behind you): each time
  the cop went timid for 3 seconds. Now it follows your tracks instead. Why the road map has no route is not
  found yet; the log now says where both cars were.

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed.
2. **Freeroam > West Coast USA**, a fast car, **Borderless**, traffic off, POG Control > Home: **3D markers over police cars** on.
3. UI app **POG Cops**: **PIT needs backup** off, **After shots** on "Stay close", then **1 cop behind me**.
4. Aggression as you had it (1). Default is 0.75.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Slow down | Highway, 80-100 mph, then lift off to about 40 mph (no brakes) | The cop keeps coming at speed and brakes late, close to you. It settles 20-30 ft behind. Bad: it slows down with you from far back | 2 min |
| 2 | Brake check | Cop settled behind you at 60-80 mph: brake hard | It brakes with you and keeps about 8-12 ft. Brake harder than a patrol car can (full ABS stop from 80): it swerves round you on a free side, stays beside you while you are stopped, and gets back behind you when you drive on. Beside a wall or a car it takes the other side; no side free, it brakes and may touch | 2 min |
| 3 | PIT, 40-50 mph | 20 s into the chase, cruise straight on an open road | Radio "attempting a PIT" within a few seconds. The cop comes up beside your rear wheel **without braking first**, steers in and keeps pushing for 2-3 s | 2 min |
| 4 | PIT, 70-90 mph | Same on the highway | A PIT is tried up to about 90 mph. Above that: none. Note how hard the hit is and whether you spin | 2 min |
| 5 | Again | Drive on straight after a miss | The next attempt comes about 8 s later, not once and never again | 2 min |
| 6 | Dart off the road | 40-50 mph, cop right behind, turn off steeply across open ground | It turns after you at once, a few feet wide of your line. Bad: it runs straight on along the road, or crawls | 2 min |
| 7 | Status | `pog_core_main.dumpStatus()` | | 10 s |

Console lines if you want to compare:

```lua
pog_core_main.setSetting("chase.pitNeedsBackup", true)      -- a PIT waits for a second unit again
pog_core_main.setSetting("chase.pursuitAggression", 0.75)   -- default; 1 = closest and latest on the brakes
```

What I read afterwards: "PIT ended (spun / pushed / alignTimeout ...): unit X mph, suspect Y mph, ... short of its
place" lines, "no way by road (noRoute); following the suspect's tracks (...)" and "no race corridor (...; suspect
X m away, unit on a-b, suspect on c-d, tracks ...)" lines, `chase.pit.why`, and the units' `gap` in `status.json`.

# Milestone 3 run sheet 5 (PIT, reaching you, U-turns, off-road, perf)

About 15 minutes. For your 2026-12-11 notes: the PIT that overshoots and sideswipes, far-off cops that crash, end in
ditches or get lost, needing more cops to test the rolling box, long chases losing fps, slow U-turns, and the cop
that gave up off-road. **Unit-tested and simulated only, not run in the game yet.** Nothing to send back: say
"done" in the thread (a video helps) and the results are read from your user folder (`beamng.log`,
`settings/pog/status.json`). Run sheet 4 still holds for brake checks and darting off the road.

What changed:

- **PIT:** your log showed every PIT ending "pushed", the cop 19-27 m past its place and 10-20 mph faster than
  you, so it ran up your doors. Now it lines its front wheel up just behind your rear axle, keeps that place even
  when you slow down (it may brake lightly), and turns its nose into your rear quarter to push the back of the car
  sideways. In the simulation that spins a driver who counter-steers like a person, 40-89 mph, both sides. Someone
  who catches it instantly and perfectly at high speed can still hold it.
- **Cops far away** (responding, cutting you off, posted) now drive to their road spot on our own race driver, not
  the game's AI, and stop there. Only two cops plan their route in the same moment (the 10 ms hitch in your log was
  five planning at once).
- **Roles stop flip-flopping:** your log had 156 role changes in 73 s. A blink out of sight (a crest, a car
  between) no longer counts as lost for 2.5 s; a cop cutting you off keeps its spot for at least 5 s unless your
  route moves more than 150 m; followers keep their order.
- **U-turns:** on a road wide enough (about 4 lanes) the cop turns round in one sweep without stopping. On a
  normal two-lane road the game's AI still does the turn (no room for one sweep).
- **Off-road:** once it loses sight of you off the road it drives on along your tracks to where it last saw you,
  and the way you were going, instead of driving to the nearest road and waiting there.
- **Performance:** every 15 s of a chase the log gets a "perf:" line: fps, the worst frame, frames under 30 fps,
  what all our code costs per frame, the Lua memory and the car count. That shows what grows when fps drops.

## Before you start

1. The mod zip is swapped for you only while BeamNG is closed.
2. **Freeroam > West Coast USA**, a fast car, **Borderless**, POG Control > Home: **3D markers over police cars** on.
3. Aggression as you like it (default 0.75). **PIT needs backup** off (the default) in POG Control > Settings.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | PIT, 40-60 mph | POG Cops **1 cop behind me**, traffic off. Cruise straight on an open road for 20 s | Radio "attempting a PIT". The cop's front wheel comes up behind your rear wheel (not beside your door) and its nose turns into your rear quarter; your back end gets pushed sideways. Counter-steer like you normally would. Bad: it drives past your door, or it brakes away | 3 min |
| 2 | PIT, slowing | Same, and lift off as it comes alongside | It slows with you and stays at your rear wheel, then pushes. Bad: it runs up your side | 2 min |
| 3 | PIT, 70-90 mph | Same on the highway | Note whether you spin and how hard the hit is | 2 min |
| 4 | Several cops | POG Cops **4 cops behind me**, then drive on at 40-60 mph | Four cops in line behind you, all chasing; with box on, they try the rolling box. Note what they do wrong | 3 min |
| 5 | Far-off cops | Traffic on, **Make me wanted** at 3 stars far from the cops, drive normally on roads | Cops coming from far away arrive on the roads without crashing into walls or ditches; a cop cutting you off goes to its spot and waits there | 3 min |
| 6 | U-turn | On a wide 4-lane road, drive past a cop the other way at 30-40 mph | It turns round in one sweep and comes after you. On a two-lane road a slower game turn is expected | 1 min |
| 7 | Off-road | In a chase, leave the road across open ground and get out of its sight (behind a hill or trees) | It keeps coming along your tracks to where it lost you and on in your direction. Bad: it drives to the nearest road and waits | 2 min |
| 8 | Long chase | Any chase of 5+ minutes with backups | Nothing to do: the "perf:" lines are read from the log afterwards. Note roughly when fps felt low | - |
| 9 | Status | `pog_core_main.dumpStatus()` | | 10 s |

## Log lines read afterwards

- `PIT ended (spun|pushed|alignTimeout): ...` how each PIT went, with speeds and where the cop was.
- `unit N: turning round in the road (X m circle)`; `no race corridor (uTurn, narrow)` where the road was too narrow.
- `perf: 48 fps over 15 s (worst frame ... ms, N frames under 30 fps), our Lua X ms a frame ...` every 15 s in a chase.
- `role:` lines (should be far fewer than in your last run) and `slow tick` lines.

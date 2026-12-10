# Run sheet: smarter police shooting

About 20 minutes. Nothing to send back: say "done" in the thread (a video helps a lot) and the results are read
from your user folder (`beamng.log`, `settings/pog/status.json`). **Unit-tested only: none of this has run in
the game yet.** Runs 1-2 and 8 are the ones most likely to show a surprise.

What changed: cops no longer shoot only when you shoot. There is a ladder (holstered, guns out, cleared to
fire), their first shots are loose and get tighter the longer they hold a clear line on you, a partner can pull
alongside to fire from his window, and officers sit in the cars. One button lets one officer step out.

## Before you start

1. The mod zip is swapped for you only while BeamNG is fully closed.
2. Game option **seat occupants** on (Options; it is on by default).
3. **Freeroam > West Coast USA**, Borderless, UI apps **POG Cops** and **POG Control**.
4. POG Cops shows the ladder as a tag: nothing = holstered, **guns out**, **cleared to fire (shots / ram / heat)**.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Officers in the cars | POG Cops > **Spawn patrol**, find the cop, look through its windscreen. Then **Backup units** 2 and start a chase so more cars come | A dark blue figure in the driver's seat of every police car, in some a second one on the right. Bad signs: no figure, a figure in a random colour, a figure outside the car, a hitch each time a cop appears | 3 min |
| 2 | Self-test | POG Control > **Self-test** with a cop out | Row `police.officers`: pass with the number seated | 1 min |
| 3 | No guns for traffic | **Reset chase**, speed past a cop, get pulled into a normal chase, do not ram or shoot, drive 2 minutes | No tag, no shots, no "guns out" on the radio. If cops shoot here, that is a bug | 3 min |
| 4 | Guns out | **Make me wanted** (stolen car) and run | Tag **guns out**, radio "felony stop. Guns out, hold your fire." (may be dropped when the radio is busy). Still nobody shoots | 2 min |
| 5 | Ram a cop | In that chase brake so a cop is beside or ahead of you and drive into it hard (over 20 mph). Then again with two light bumps within a minute | Radio "he just rammed my unit!", then dispatch "is ramming units. Cleared to fire." and the tag **cleared to fire (ram)** for about 25 s, then "hold your fire". Tell me if a cop hitting **you** (PIT, box) is booked as your ram: it should not be | 4 min |
| 6 | Loose first, tighter later | While cleared to fire, stop and sit still 10 s in view of a stopped cop. Then do it again but weave left and right hard while driving slowly | Sitting still: the first pair mostly misses, after about 5 s most rounds hit. Weaving: far fewer hits. Rounds come from the cop's doors (both sides when it has a partner), not from the middle of the car | 4 min |
| 7 | Shooter alongside | Cleared to fire (ram again or shoot once), **Backup units** 2, then cruise 30-45 mph on a wide straight road | Radio "coming up alongside, I have a shot". One cop pulls up on your **left**, about a door's width away, level with your front half, fires from its right window for up to 12 s and drops back. It should not ram you. Along a wall or with traffic on your left it should not try. **Shooter alongside** off in POG Cops stops it | 4 min |
| 8 | Officer steps out | Get a cop stopped near you (get pulled over, or stop in a chase), stay in your car beside or ahead of it, POG Cops > **Officer steps out (test)** | The driver's figure leaves his seat, a walking figure appears at the driver's door, jogs round the car to the side away from you, crouches behind the hood and faces you. If cleared to fire he shoots from there. Press again: he walks back and the figure is in the seat again. Drive off: he goes back by himself. Bad signs: a long hitch, he falls over, walks the wrong way, faces away, gets stuck on the car. He has no gun in his hand and no arms yet: tell me if this is worth building out | 4 min |
| 9 | Heat alone | **Fire at heat** to lvl 3 in POG Cops, **Make me wanted**, run without ramming or shooting | Dispatch "is a danger to the public. Cleared to fire." and cops fire when they have a line. Set it back to lvl 5 (or never) after | 2 min |
| 10 | Status | `pog_core_main.dumpStatus()` in the console | | 10 s |

## What I would like to hear

- Does the ladder feel fair (too trigger-happy, too tame)? Heat 5 and one hard ram are my first guesses.
- How hard are they to shake when they shoot: is 5 s to a tight aim right?
- The pass alongside: fun or annoying? Too close, too long?
- The officer on foot: build it out (both officers, at every stop, a gun model) or leave it?

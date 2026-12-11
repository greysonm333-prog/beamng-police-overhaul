# Run sheet: police helicopter

West Coast USA, Borderless window, traffic on. Install the new zip with the game closed. Open the **POG Cops** app
(it has the helicopter buttons and shows "helicopter: ..." in its status line). Nothing here has run in the game
before, so steps 1-3 check the basics before a real chase. About 15 minutes.

| # | Do | Expect | If not |
|---|---|---|---|
| H1 | POG Control > Self-test > Run. | Row `heli.engine`: pass ("model, rotors, searchlight and sound were created, moved and removed"). | A fail names the piece the game refused. Stop here and send the report. |
| H2 | By day, parked: POG Cops > **Helicopter now**. | Alert "POLICE HELICOPTER LAUNCHED - ETA 10 s". It flies in from somewhere you are not looking and settles off to one side, about 110 m up. Black, POLICE on the boom and under the belly (not mirrored), rotor turning on top, small rotor on the tail. It slowly circles you counter-clockwise. | Grey or orange-and-black model: materials did not load. Sideways, backwards or upside down: say which. A stutter when you press the button the first time is the model loading; say how long. |
| H3 | Drive off, 60-80 mph, then a few turns, then stop. | It runs alongside on your right and a little behind, nose the way you go, leaning into turns. When you stop it goes back to circling. | Note jitter, a nose pointing the wrong way, or it falling far behind. |
| H4 | Listen while it is close, then press **Loudspeaker line** twice. | A steady rotor thump that got louder as it came, with no gap or click every 4 seconds. A shouted line through a PA horn ("Driver, pull over now!") and a subtitle. | Silent rotor, a click every 4 s, or a voice you cannot understand: say which. The voice is synthesized; tell me if it is bad enough to replace. |
| H5 | Set the time to night. (It is still up, or press Helicopter now again.) | Searchlight on your car: a circle about 21 m across (4-5 car lengths), a touch behind you when you turn hard. No shadows unless `heli.lightShadows` is on (costs a lot of fps). Looking up, a glare at the lamp, a red light on its left, green on its right, a white flash on the tail. | Too bright or too dim: say roughly how much (setting `heli.lightPower`). No light at all: tell me. Note fps with it on. |
| H6 | **Helicopter go home.** | It flies away and is gone once it is far off. The rotor fades. No light or sound left behind. | |
| H7 | Now the real thing. POG Cops > **Make me 4 stars** (it books a stolen car and a rammed unit), then let a cop see you and run. Or earn it: shoot, or ram units. | At 4 stars: radio "Dispatch to Air-1, launch for a pursuit in progress...", "Air-1, airborne and en route, ETA n seconds", the alert, and 35-55 s later it is there: "Air-1, overhead, I have the vehicle, ... Ground units, I'll call it." | No launch: check POG Cops shows "pursuit" and "lvl 4" (it only launches during a chase). |
| H8 | Keep running for 2 minutes, in the open. | A radio update about every 15 s ("vehicle still northbound, speed 85"). A loudspeaker line roughly every 30-50 s, never the same twice in a row. Not annoying? | Too often or too rare: say so (`heli.megaphoneGapS`). |
| H9 | Lose the cars but not the helicopter: corners, an alley, across a field. | The cars keep coming straight to you even with no car in sight (POG Cops may show "lost", but they do not search and you do not get an "escaped"). | |
| H10 | Drive into a tunnel or under a wide bridge and stop for 5 s, then come out. | After about 3 s: "Air-1, lost visual...". The light stays on the entrance and it circles there. When you come out: "I have the vehicle again". | It never loses you under cover, or loses you in the open: tell me where. |
| H11 | Go back under cover and stay 30 s. Then leave on the far side, away from the light. | After 25 s: "negative visual, I've lost it. Sweeping the area." The light sweeps in a widening spiral. It finds you only if the light comes near you or a cop sees you. With no cop near, the chase ends as an escape. | |
| H12 | Same as H10, but under thick trees instead of a roof. | Unknown: I do not know yet whether trees block its view. Just tell me what happened. | |
| H13 | End a chase (get caught or escape) with it overhead. | "Air-1, clear of the area, returning to base." It leaves. | |
| H14 | Optional, 1 min. With it overhead, in the console: `pog_core_main.setSetting("heli.rotorSound", "emitter")` | This tries a true 3D rotor sound. Tell me: silent, or audible and coming from where the helicopter is? Then set it back: `pog_core_main.setSetting("heli.rotorSound", "chunks")`. | Silence is a useful answer too. |
| H15 | Optional. `pog_core_main.setSetting("heli.fuelMin", 1)`, start a 4-star chase, wait a minute after it arrives. | "Air-1, low on fuel, returning to base" and it leaves and stays away for that chase. Set it back to 8 after. | |

Things you may want to change, all in settings: `heli.altitudeM` (110), `heli.sideM` (95; 0 = overhead),
`heli.beamDeg` (8; real lamps go 4-20), `heli.launchLevel` (4), `heli.loseAfterS` (25), `heli.fuelMin` (8),
`heli.volume` (0.7). Example: `pog_core_main.setSetting("heli.altitudeM", 150)`.

Send back what you saw at each step (a recording of H2-H5 and H7-H11 helps a lot). I read
`settings/pog/selftest/report.json` and `beamng.log` from your user folder myself.

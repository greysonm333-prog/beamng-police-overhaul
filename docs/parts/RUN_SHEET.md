# POG parts menu: in-game run sheet

Install the new zip only while BeamNG is closed. Use Borderless display mode.

| # | Do | Expect |
| --- | --- | --- |
| P1 | Start West Coast USA in any vanilla car, open Vehicle Config > Parts. | A **POG** slot at the top level, holding **POG items** with a **Gap camera** dropdown (default: No gap camera). |
| P2 | Repeat P1 on two other vanilla cars (e.g. a Bastion and a Sunburst) and one mod car if you have one. | The POG slot is there on each, and the cars drive normally. |
| P3 | Save the config, spawn it again from the vehicle selector. | Loads without errors. |
| P4 | Control panel: turn the mod off, then Ctrl+R the car. | The POG slot is gone; the car loads normally. Turn the mod back on and Ctrl+R: the slot is back. |


## Gap camera

| # | Do | Expect |
| --- | --- | --- |
| G1 | Parts > POG > Gap camera: pick "Gap camera (360 cam on a suction pole)". | Suction mount at the top of the rear glass, a black pole leaning back, the camera at the top. Note if it floats, sinks into the car, points forward or down. |
| G2 | Vehicle Config > Tuning > "POG gap camera": move Pole length, Pole angle, Pole turn and the three mount offsets, apply each. | The pole, mount and camera move together and the camera stays on the pole tip. |
| G3 | Fit it on a sedan (Sunburst), a pickup (D-Series) and an SUV (Roamer). Screenshot each from behind. | A sensible spot on each; tell me which needed the offsets. |
| G4 | Drive to 100 mph on the highway and brake hard. | The pole stays on, no shaking or flying apart. |
| G5 | Back into a wall at about 30 mph. | The pole bends or snaps off; the car itself is unharmed by it. |
| G6 | Cycle cameras (C) with the gap cam fitted, then on a car without it. | A "pog_gapcam" view from the pole tip looking forward over the car, wide angle; mouse looks around. Not offered on cars without the gap cam. |

## Dash cams

| # | Do | Expect |
| --- | --- | --- |
| D1 | Parts > POG > Dash cams: pick "Front dash cam". | A small black cam at the top middle of the windshield, inside the car, lens forward. Note if it floats or sits outside. |
| D2 | Cycle cameras (C). | A "pog_dashcam" view from the cam: road ahead with the hood in the bottom part. Mouse looks around a bit. No rear picture yet. |
| D3 | Pick "Front and rear dash cams" and go back to the dash cam view. | Top half: front view with the hood just above the middle. Bottom half: rear view out the back glass, its top edge fading softly into the front view. Screenshot it. |
| D4 | Check the FPS in the dash cam view vs the orbit camera (Ctrl+Shift+F shows FPS). | Tell me the two numbers. Control panel setting `parts.rearcamQuality` (0.25-1) trades sharpness for FPS. |
| D5 | Control panel: toggle `parts.rearcamMirror`, then `parts.dashcamSplit` off. | Mirror flips the rear picture left/right; split off shows the front view only. |
| D6 | Tuning > "POG dash cams": move the four sliders, apply. | The cams move; the views move with them. |
| D7 | Switch to orbit camera. | The rear picture disappears (it is only drawn in the dash cam view). |

## Plates and drag pack

| # | Do | Expect |
| --- | --- | --- |
| L1 | Parts > POG > License plates: "No plates". | Front and rear plates gone (holders too). Note any car that keeps one (plate modelled into the bumper). |
| L2 | "QUIET plates". | The car's plates read QUIET in the car's usual plate style. Ctrl+R: still QUIET. |
| L3 | Back to "Stock plates". | Normal plate text again. |
| L4 | License plates: "Flip plates". Bind **POG plates: flip** (Options > Controls > Gameplay) and press it. | Both plates fade out in about a third of a second; press again and they come back. No respawn, the car keeps rolling. Note any car where nothing happens (message "no plate found"). |
| L5 | Flip the plates away and drive past a patrol unit at legal speed. | It pulls you over for no plates, like "No plates" does. |
| K1 | Parts > POG > Drag pack: "Drag chute pack". | A tube frame off the middle of the rear bumper holding a black chute bag behind the car, strap hanging. Note if it floats or sits in the bumper. |
| K2 | Tuning > "POG drag pack": move both sliders. | The pack moves with them. |
| K3 | Back into a wall at about 30 mph. | The pack bends or falls off; the car is not harmed by it. |

## Radar detector, scanner, lights

Fit in **Parts > POG**: Radar detector, Police scanner, Laser jammer, Dragy box, Blackout switch, Strobes "all round".
Add the apps **POG Radar Detector** and **POG Police Scanner**. In **Options > Controls > Gameplay** bind
**POG lights: blackout switch** and **POG lights: strobes**.

| # | Do | Expect |
| --- | --- | --- |
| R1 | Look at the windshield from inside and outside, and at the front bumper. | Detector at the top middle of the windshield, scanner and Dragy box low on the dash side by side, two small jammer heads on the front bumper. Note anything floating or inside the dash. |
| R2 | Drive toward a patrol car that faces you (chase on). | From about 500 m the detector app shows bars, a front arrow and "Ka 3x.xxx GHz" and beeps; the beeps speed up as you close in and the bars turn red. Tell me if you hear no beeps (sound from the UI app is unverified). |
| R3 | Pass it and drive away. | Arrow flips to rear, bars fade over a second or two, then "SCANNING". |
| R4 | Settings: `parts.detectorMute` on, then `parts.detectorCity` on. | Mute: screen still alerts, no beeps. City: weak 1-2 bar alerts are ignored. |
| R5 | Get a radar stop or a chase going. | The scanner app lists the radio calls, newest on top, urgent ones in red, "RX" while a call is fresh. |
| R6 | Take the scanner off and get a radar stop. Then turn on **Radio without scanner (test)** in POG Control and get another. | No radio messages on screen without the scanner; with the test switch on they show again. |
| S1 | At night, press the blackout key. | Headlights, tail lights, brake lights and reverse lights all off, also when braking or reversing. Press again: back to normal. |
| S2 | Press the strobes key. | Brake and reverse lights flash 3 times left, 3 times right, over and over; headlights flash too ("all round"). With the blackout on they stay dark. |
| S3 | Take the Blackout switch item off, then press its key. | A message says no blackout switch is fitted; the lights stay as they are. |
| S4 | At night with the blackout on, let a patrol car come up behind you. | It notices you only within about 70 m instead of about 140 m. |

## Run-flat tyres

| # | Do | Expect |
| --- | --- | --- |
| T1 | Parts > POG > Tyres: "Run-flat tyres". Shoot one of your own tyres (or drive over a police spike strip if one is around). | A message "Run-flat holding the .. tyre: about 10 miles left". The tyre looks soft but the car drives fine. Without run-flats the same tyre goes flat. |
| T2 | Keep driving on it for a few minutes at different speeds. | Handles a bit soft on that corner, no shaking. After about 10 miles (5 at over 80 mph) "Run-flat .. tyre is done" and it goes flat. |
| T3 | Ctrl+R. | All tyres full again; T1 works again. |

## Window tint

| # | Do | Expect |
| --- | --- | --- |
| W1 | Parts > POG > Window tint: "Dark tint" on a pickup (D-Series). Look from outside, then from the driver's seat. | Side and rear windows dark, windshield clear. From inside you can still see out. Screenshot both. |
| W2 | Try Light and Limo, and two more cars (a Sunburst and a Roamer). | Three clearly different darkness levels on every car. Note any window that stays clear or any light (headlight, taillight) that went dark. |
| W3 | Break a tinted side window (shoot it or hit something). | It shatters like vanilla glass. |
| W4 | Only if W1 shows no tint: in the console (~) run `pog_core_main.setSetting("parts.tintMethod", "both")`, press Ctrl+R; if still nothing, the same with `"base"`. | Tell me which one worked. |
| W5 | Console: `pog_core_main.setSetting("parts.tintWindshield", true)`, then Ctrl+R. | The windshield is tinted too. |

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `hook.errors`, `platesHidden`; `pog_parts_dashcam`: `rear`, `rearNode`,
`frames`, `failures`, `lastError`; `pog_parts_detector`: `fitted`, `scans`, `alerts`; `pog_parts_scanner`: `heard`;
`pog_parts_lights`: `fitted`, `blackout`, `strobe`, `sends`).

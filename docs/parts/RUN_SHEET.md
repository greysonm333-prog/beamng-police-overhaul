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
| K1 | Parts > POG > Drag pack: "Drag chute pack". | A tube frame off the middle of the rear bumper holding a black chute bag behind the car, strap hanging. Note if it floats or sits in the bumper. |
| K2 | Tuning > "POG drag pack": move both sliders. | The pack moves with them. |
| K3 | Back into a wall at about 30 mph. | The pack bends or falls off; the car is not harmed by it. |

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `hook.errors`, `platesHidden`; `pog_parts_dashcam`: `rear`, `rearNode`,
`frames`, `failures`, `lastError`).

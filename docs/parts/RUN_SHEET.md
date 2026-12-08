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

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `hook.errors`).

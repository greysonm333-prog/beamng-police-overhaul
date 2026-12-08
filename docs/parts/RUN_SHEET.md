# POG parts menu: in-game run sheet

Install the new zip only while BeamNG is closed. Use Borderless display mode.

| # | Do | Expect |
| --- | --- | --- |
| P1 | Start West Coast USA in any vanilla car, open Vehicle Config > Parts. | A **POG** slot at the top level, holding **POG items**, with a **Gun** dropdown. |
| P2 | Open the Gun dropdown. | "Use the in-game gun menu" plus Glock 19, auto Glock, .38 revolver, micro SMG, AK pistol, AK-47, AR-15, sawed-off. |
| P3 | Pick AK-47, apply, take the gun out (gun key). | The gun is the AK-47 (POG Gun app shows it). Next/previous weapon keys still switch. |
| P4 | Repeat P1 on two other vanilla cars (e.g. a Bastion and a Sunburst) and one mod car if you have one. | The POG slot is there on each. |
| P5 | Save the config, spawn it again from the vehicle selector. | The saved gun is picked again. |
| P6 | Control panel: turn the mod off, then Ctrl+R the car. | The POG slot is gone; the car loads normally. Turn the mod back on and Ctrl+R: the slot is back. |

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `loadout`, `hook.errors`).

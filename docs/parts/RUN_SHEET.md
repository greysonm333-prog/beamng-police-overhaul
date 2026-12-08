# POG parts menu: in-game run sheet

Install the new zip only while BeamNG is closed. Use Borderless display mode.

| # | Do | Expect |
| --- | --- | --- |
| P1 | Start West Coast USA in any vanilla car, open Vehicle Config > Parts. | A **POG** slot at the top level, holding **POG items** (empty for now: items come next). |
| P2 | Repeat P1 on two other vanilla cars (e.g. a Bastion and a Sunburst) and one mod car if you have one. | The POG slot is there on each, and the cars drive normally. |
| P3 | Save the config, spawn it again from the vehicle selector. | Loads without errors. |
| P4 | Control panel: turn the mod off, then Ctrl+R the car. | The POG slot is gone; the car loads normally. Turn the mod back on and Ctrl+R: the slot is back. |

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `hook.errors`).

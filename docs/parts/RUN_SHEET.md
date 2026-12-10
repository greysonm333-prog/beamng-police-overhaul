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
| G4 | Drive to 100 mph on the highway, over some bumps, and brake hard. | The pole stays on and holds still: at most a small quiver at the tip, no swinging, no flying apart. |
| G5 | Back into a wall at about 30 mph. | The pole bends or snaps off; the car itself is unharmed by it. |
| G6 | Cycle cameras (C) with the gap cam fitted, then on a car without it. | A "pog_gapcam" view from the camera on the pole looking forward over the car, wide angle. The pole and the camera itself are not in the picture (no wedge, no sharp cut-off edge); the suction mount on the roof is. Not offered on cars without the gap cam. |
| G7 | In the gap cam view, move the mouse right, left, up and down; then the look keys. Compare with the driver view. | Turns the same way as the driver view (mouse right looks right, mouse up looks up). |
| G8 | Switch from the gap cam view to orbit (C), then back. Also press Ctrl+R while in the gap cam view. | Orbit: the pole and camera are back on the car. Back in the gap cam view (and after Ctrl+R, within a second) they are hidden again. |

## Plates

| # | Do | Expect |
| --- | --- | --- |
| L1 | Parts > POG > License plates: "No plates". | Front and rear plates gone (holders too). Note any car that keeps one (plate modelled into the bumper). |
| L2 | "QUIET plates". | The car's plates read QUIET in the car's usual plate style. Ctrl+R: still QUIET. |
| L3 | Back to "Stock plates". | Normal plate text again. |
| L4 | License plates: "Flip plates". Bind **POG plates: flip** (Options > Controls > Gameplay) and press it. | Both plates fade out in about a third of a second; press again and they come back. No respawn, the car keeps rolling. Note any car where nothing happens (message "no plate found"). |
| L5 | Flip the plates away and drive past a patrol unit at legal speed. | It pulls you over for no plates, like "No plates" does. |

## Lights and police radio

Fit in **Parts > POG**: Blackout switch, Strobes "all round". In **Options > Controls > Gameplay** bind
**POG lights: blackout switch** and **POG lights: strobes**.

| # | Do | Expect |
| --- | --- | --- |
| R6 | With no POG items fitted, get a radar stop. | The police radio messages show on screen (no scanner needed any more). |
| S1 | At night, press the blackout key. Brake hard, then reverse. | Headlights, tail lights, brake lights and reverse lights all off, also while braking or reversing; no light glows anywhere on the car. The engine keeps running. Press again: back to normal. |
| S1b | In daylight, on a car with daytime running lights (e.g. ETK 800, Vivace, or the UTV), press the blackout key. | The daytime running lights go off too. The dashboard backlight may go dark as well (expected). Engine, gauges and sounds are unaffected. |
| S2 | Press the strobes key (fit "Rear strobes" first, then "all round"). | Each taillight alternates red and white: red flashes 3 times on the left while white flashes on the right, then they swap, over and over. The white flashers are invisible while the strobes are off. "All round" also flashes the headlights. With the blackout on everything stays dark. |
| S2b | With strobes on, look at `beamng.log` for "strobes: N white flashers in the taillights". | N is 2 or more on a normal car (one per brake bulb). |
| S3 | Take the Blackout switch item off, then press its key. | A message says no blackout switch is fitted; the lights stay as they are. |
| S4 | At night with the blackout on, let a patrol car come up behind you. | It notices you only within about 70 m instead of about 140 m. |

## Run-flat tyres

| # | Do | Expect |
| --- | --- | --- |
| T1 | Parts > POG > Tyres: "Run-flat tyres". Shoot one of your own tyres (or drive over a police spike strip if one is around). | A message "Run-flat holding the .. tyre: about 10 miles left". The tyre looks soft but the car drives fine. Without run-flats the same tyre goes flat. |
| T2 | Keep driving on it for a few minutes at different speeds. | Handles a bit soft on that corner, no shaking. After about 10 miles (5 at over 80 mph) "Run-flat .. tyre is done" and it goes flat. |
| T3 | Ctrl+R. | All tyres full again; T1 works again. |

Results land in `beamng.log` (lines tagged `parts`) and `pog_core_main.dumpStatus()` -> `settings/pog/status.json`
(`pog_parts_main` entry: `hooked`, `slotsAdded`, `hook.errors`, `platesHidden`, `lastMount` with `attached`,
`braced`, `skippedLoose`; `pog_parts_lights`: `fitted`, `blackout`, `strobe`, `sends`).

# Paint test: bullet holes baked into the car's paint

**Status: first in-game run 2026-12-10 (Greyson): no holes showed, the sheriff car changed colour. Fixed for run 2,
unit-tested only.**

Run 1 findings (paint.json, beamng.log): every engine call worked and every bake answered `status = { code = 0 }`
(ok). The test compared that table with 0, so it reported 8 failures that were not. The real fault: each stamp's
camera was put into car space with one inverse ref-node matrix read before the paint-design respawn, and used for
both cars; every decal came back with NaN positions, so nothing was painted. The fill layers did paint, which is
why the sheriff car changed colour: baking reaches a car you are not driving. Run 2 reads the ref-node matrix of
the stamped car each time (copied before it is inverted, like vanilla `app.getCameraM`) and records the first
stamp camera per car (check "stamp camera is a real position in car space").

The game's livery editor can paint stickers into a car's paint texture. This test checks whether we can use
the same engine for bullet holes: on your car, on a police car, hundreds at a time, without the editor open.
It is a throwaway test tool (`devmod/`, spike `paint`); it is not part of the mod.

## Before you start (2 minutes)

1. Close the game. Put `pog_dev_0.1.0.zip` in your mods folder next to `pog_0.1.0.zip`.
2. Start the game in Borderless. Freeroam, West Coast USA, any **vanilla** car (not a mod car).
3. Park on open flat ground with about 15 m of empty space in front of the car. Traffic off.
4. Use the orbit camera. Put it beside the **driver's door, 2 to 3 m away, looking straight at the door**
   (door roughly in the middle of the screen). The test stamps holes where this camera looks.
5. Start recording video.

## Run it (about 3 minutes)

Open the console (`~`), set the drop-down to **GE**, type:

```lua
pog_spike_runner.run("paint")
```

Leave the camera alone until the message "look around both cars now". Your car respawns once at the start
(it switches to the "Dynamic Textures" paint design) and once at the end (it switches back).
If the camera was in the wrong place the test stops at once and tells you; move it and run again.

## What to look at

Messages appear on screen as "POG paint test: ...".

| Check | What should happen | Tell me |
| --- | --- | --- |
| A | After the respawn your car has its normal colour, no holes | Wrong colour? Missing paint? |
| B | On the side you looked at: a row of 4 ring marks of growing size, a row of 6 hole styles under it, and two dense clusters of holes, one either side of the door (120 and 150 holes) | Which of the 6 styles looks most like your photo (count from the left). Are the holes sharp or blurry up close? |
| C | A sheriff Roamer appears 9 m ahead, keeps its livery, and gets holes on the same side | Livery gone or wrong? Holes there? |
| Look around | 90 seconds to zoom in, drive, crash a door. Holes should stay stuck to the panel as it bends | Do holes slide, stretch or vanish? Any stutter while driving? |
| D | Holes on your car disappear, the sheriff car keeps its holes | Did they clear? |

To end the look-around early: `pog_spike_paint.finish()`.

Options, if needed: `pog_spike_runner.run("paint", { cop = false })` skips the police car,
`{ holdS = 300 }` gives five minutes to look around.

## Send back

- The video.
- `settings/pog/spike_results/paint.json` and `beamng.log` from your BeamNG user folder
  (I can read them myself once this thread has access to that folder).

## Good to know

- These engine calls have never been used this way, so the game might close or freeze. Nothing is saved or
  changed permanently; restart and tell me the last message you saw.
- The hole pictures are first drafts. The run picks the technique and the size; the look gets tuned after.
- Holes will not show on glass, lights or plastic trim. The livery texture only covers painted body panels.
- Remove `pog_dev_0.1.0.zip` from the mods folder when you are done.

## What the result file answers

Whether our own projection works outside the editor and on a car you are not driving; whether a hole can be
read and baked in the same frame (fast path) or needs a preview pass first (slow path); milliseconds per hole
and per batch; frame time with one and two painted cars, with and without per-frame upkeep; whether the
police livery survives as a texture layer; whether copies of a hole can be placed without a camera; how
`decalScale` maps to centimetres.

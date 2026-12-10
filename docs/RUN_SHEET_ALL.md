# One run sheet for everything not yet tested in game

Covers everything on main that has not had an in-game run yet:
- M3 pursuit AI
- gun run 6 (new aiming, real sounds, gun pool)
- the weapons and polish picks
- the POG parts menu (gap cam, dash cams, plates, drag pack)

Everything here is **unit-tested only**. About 2 to 2.5 hours in total. You can stop after any section and pick up
later. For each step, a short note is enough: "as written", or what looked wrong, where it happened and what the
overlay or radio said.

When you're done, just say "done" in the thread. The results are read from your user folder: `beamng.log`,
`settings/pog/status.json`, `settings/pog/selftest/report.json`, `settings/pog/chase/history.json` and
`settings/pog/weapons/report.json`.

The ids in brackets are the step numbers in the older sheets (`docs/m3/RUN_SHEET.md`,
`docs/weapons/RUN_SHEET.md`, `docs/weapons/RUN_SHEET_POLISH.md`, `docs/parts/RUN_SHEET.md`). Those sheets have
more detail if a step is unclear.

## 0. Setup (once)

1. Close BeamNG and say so in the thread. The new zip is only swapped in while the game is closed. Then start the
   game again.
2. Pick **Freeroam > West Coast USA** in a fast vanilla car. Use **Borderless** display mode and turn traffic **off**
   for now.
3. In **POG Control**: check the mod is **On**, then turn **Debug overlay** on.
4. Use **Add app** to add **POG Gun** and **POG Weapons**.
5. In **Options > Controls > Gameplay**, bind **POG gun: next weapon** and **POG gun: previous weapon** if they
   aren't bound yet. Mouse wheel works well.

## A. Quick high-risk checks (5 min)

If one of these fails badly, stop there and tell me. It saves the rest of the run.

| # | Do | Expect |
| --- | --- | --- |
| A1 [P1] | **POG Control > Self-test > Run**, standing still on a road with space beside you. | A finished report with PASS/FAIL lines, ideally no FAIL. Note any FAIL line. |
| A2 [parts P1] | Open **Vehicle Config > Parts**. | A **POG** slot at the top level with **POG items** inside: Gap camera, Dash cams, Drag pack, License plates. |
| A3 [gun G1, G2] | Driver camera, take the gun out, then look straight ahead. | Crosshair in the middle of the screen. It turns red with an X through the windshield, and left click does nothing. |

## B. Parts menu (traffic off, about 30 min)

Fit everything at once so the car only respawns once. Go to **Parts > POG**:
- Gap camera: "Gap camera (360 cam on a suction pole)"
- Dash cams: "Front and rear dash cams"
- Drag pack: "Drag chute pack"
- License plates: "QUIET plates"

| # | Do | Expect |
| --- | --- | --- |
| B1 [gap G1] | Look at the rear of the car. | A suction mount at the top of the rear glass, a black pole leaning back, and the camera on top. Note if it floats, sinks into the car, or points the wrong way. |
| B2 [D1] | Look at the windshield and rear glass from outside. | Small black cams at the top middle of each glass, inside the car. |
| B3 [K1] | Look at the rear bumper. | A tube frame off the middle of the bumper holding a black chute bag, with a strap hanging down. |
| B4 [L2] | Look at the plates. Then press Ctrl+R. | Both plates read QUIET, and still do after the reload. |
| B5 [gap G6] | Press C to cycle cameras. | A "pog_gapcam" view from the pole tip: wide, looking forward over the car. The mouse looks around. |
| B6 [D2, D3] | Keep cycling to "pog_dashcam". | Top half: the road ahead with the hood just above the middle. Bottom half: the rear view, its top edge fading softly into the front view. **Take a screenshot.** |
| B7 [D4] | Compare FPS (Ctrl+Shift+F) in the dash cam view and in the orbit camera. | Tell me both numbers. |
| B8 [D5] | Settings: toggle `parts.rearcamMirror`, then turn `parts.dashcamSplit` off and back on. | Mirror flips the rear picture left/right. With split off you get the front view only. |
| B9 [D7] | Switch to the orbit camera. | The rear picture is gone. |
| B10 [gap G2, D6, K2] | Open **Tuning** and move the sliders under "POG gap camera", "POG dash cams" and "POG drag pack". Apply after each. | Each part moves with its sliders. The gap camera view follows the pole tip. |
| B11 [gap G4] | Drive to 100 mph and brake hard. | Nothing shakes loose or flies off. |
| B12 [gap G5, K3] | Back into a wall at about 30 mph. | The pole and the drag pack bend or snap off, and the car itself isn't hurt by them. |
| B13 [L1, L3] | Set License plates to "No plates", then to "Stock plates". | No plates: both plates and their holders are gone. Stock: the normal plate text comes back. |
| B14 [gap G3, parts P2] | Fit the gap cam on a Sunburst, a D-Series and a Roamer, plus a mod car if you have one. Take a screenshot of each from behind. | A sensible spot on each car. Tell me which ones needed the sliders. |
| B15 [parts P3] | Save the config, then spawn it again from the vehicle selector. | It loads without errors. |

## C. Gun from your car (traffic off, about 30 min)

Park a target car 10-15 m to your side and get back into your own car.

| # | Do | Expect |
| --- | --- | --- |
| C1 [G3, G4] | Look out of the closed driver window at the target and fire once. Do the same out of the passenger side. | The crosshair is **yellow**, your window breaks on that shot, and the round lands under the crosshair. After that it's white. |
| C2 [G5] | Reset the car, roll the driver window down, and aim out of it. | White straight away, and no glass breaks. |
| C3 [G6, G7] | Hit the target a few times, then hold fire with the AK-47 for 2 s. | A small X flashes on each hit. The crosshair ticks spread while firing and close again afterwards. |
| C4 [G8, G9] | Chase camera: aim at the target and fire. Then aim at the ground behind your car or past the bonnet. | The round hits under the crosshair, with no muzzle flash. Behind the car or past the bonnet: red, no shot. |
| C5 [G10] | Cycle all 8 guns and fire a few rounds with each. | The name shows on screen and each gun keeps its own ammo. The auto Glock, SMG and AK keep firing while held. The sawed-off has 2 shells and a wide spread. |
| C6 [G11, G12] | Fire a few shots in the driver camera, then in third person, then from free camera 30 m away. Also fire through the closed passenger window. | Real gunshots that don't repeat exactly: fuller inside the car, sharper outside. The passenger window breaks with shards. Tell me which guns sound wrong. |
| C7 [P3] | Shoot the target's door, bonnet and a side window from 5-10 m. | Small dark holes that stay on the panel as you walk around and move with the car. Tell me if they're hidden inside the panel or float off it. |
| C8 [P2] | Take the gun out while parked, then drive at 40 mph and 90 mph, then hit a kerb. | The crosshair gap opens a little at 40, more at 90, and jumps open on the kerb, settling in about half a second. |
| C9 [P13] | At about 50 mph, pick another gun in the POG Gun dropdown. Then: AK in car A, SMG in car B, back to car A. | The gun changes at once and the car keeps its speed. Back in car A a toast says the AK is "this car's gun". |

## D. Chases without shooting (traffic off, about 35 min)

Useful console lines (open the console with `~`):

```lua
pog_chase_main.offense("stolen")  -- wanted (level 3): chased on sight
pog_chase_main.spawn()            -- put a unit near you again
pog_chase_main.reset()            -- forget the chase; backup goes home
```

| # | Do | Expect |
| --- | --- | --- |
| D1 [M3 1] | Get chased a few times. Use `reset()`, `offense("stolen")` and `spawn()` between chases. | Only fast modern police cars: Bastion V8s, interceptors and Roamer SUVs. |
| D2 [M3 2] | While wanted, drive at 50-70 mph through an area with lots of junctions. | "tactic: intercept". It cuts across to where you're going instead of tailing you. |
| D3 [M3 3] | Drive twisty canyon roads fast. | It brakes late, takes the inside of bends and keeps up. Tell me if it's too timid or crashes a lot. |
| D4 [M3 4] | Leave the road, weave around, then come back onto it. | A "suspect is off-road" call. It follows your tracks, then goes back to normal road driving. |
| D5 [M3 5] | On a long straight at 25-45 mph, let it get right behind you. | "attempting a PIT", then "successful" or "unsuccessful". Never above about 55 mph, and never in a bend. |
| D6 [M3 6] | Stay in the chase for 30 s or more at 25-40 mph on a straight. | Backup comes from ahead, then a rolling box: one car in front, one beside you, one behind. Stop and you get "boxed in", then arrested. |
| D7 [M3 7] | `reset()`, then speed past a patrol unit and pull over. | It stops about 7 m behind you, slightly to the left, and you get a ticket after 4 s. |
| D8 [P14] | In Parts, set "No plates". Drive past a patrol car at legal speed, within about 35 m. | Radio says "... no plates, I'll be making a stop". Pull over for the ticket. The same unit then leaves you alone for 5 min. With stock or QUIET plates, nothing happens. |
| D9 [M3 8] | Set the time to night and get chased. | Cops use low beams on patrol and high beams in the chase. |

## E. Gunfire and cops (traffic ON, about 25 min)

| # | Do | Expect |
| --- | --- | --- |
| E1 [P4] | With a patrol car out of sight 100-400 m away, fire a few pistol rounds. | Radio: "hearing shots fired", then "shots fired, suspect is armed". The unit drives to where you fired, with lights and siren. A rifle is heard from farther away. |
| E2 [P5] | Fire while a cop is watching you. | Straight into a pursuit, with one more backup car than usual. The chase isn't called off for being too dangerous. |
| E3 [P6] | Shoot a unit's grille or bonnet about 4 times. | "I'm hit, I'm out of the pursuit". That car stops with its lights on, and a new unit is sent. Shooting the tyres alone never takes a unit out. |
| E4 [P7] | After shooting at a unit, stop near it. | The officer fires controlled pairs at your car, but only from a stopped car. They hold fire about 20 s after your last shot. |
| E5 [P8] | Same as E4, with a traffic car between you and the officer. | No police fire until the line is clear. |
| E6 [P9] | Fire near traffic. | Nearby cars flee or pull over, and some honk. |
| E7 [P10] | Far from any patrol, fire next to traffic. | 20-50 s later, dispatch reports a 911 caller and a unit heads for the spot. |
| E8 [M3 9] | Have one more chase with traffic on. | Cops steer around traffic. Note any crashes into it. |

## F. Settings, performance, wrap-up (about 10 min)

| # | Do | Expect |
| --- | --- | --- |
| F1 [P11] | Turn off `chase.gunfireReactions`, `chase.witnesses`, `chase.shotUnitsDropOut` and `chase.policeShoot`, one at a time. | That part stops each time. |
| F2 [P12] | During a gunfight with 2-3 units, compare the FPS with a normal chase. **POG Weapons > Perf** shows the draw ms. | Tell me both numbers. |
| F3 [parts P4] | In POG Control, turn the mod off and press Ctrl+R. Then turn it on and press Ctrl+R again. | Off: the POG slot is gone and the car loads normally. On: the slot is back. |
| F4 [M3 10] | In the console, run `pog_core_main.dumpStatus()`, then in POG Weapons press **Save report**. | Writes the result files. |

## G. New POG items: radar detector, scanner, blackout, strobes, flip plates, run-flats (about 25 min)

Fit in **Parts > POG**: Radar detector, Police scanner, Laser jammer, Dragy box, Blackout switch, Strobes "all round", Tyres "Run-flat tyres".
Add the apps **POG Radar Detector** and **POG Police Scanner**. In **Options > Controls > Gameplay** bind
**POG lights: blackout switch**, **POG lights: strobes** and **POG plates: flip**.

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
| L4 | License plates: "Flip plates". Bind **POG plates: flip** (Options > Controls > Gameplay) and press it. | Both plates fade out in about a third of a second; press again and they come back. No respawn, the car keeps rolling. Note any car where nothing happens (message "no plate found"). |
| L5 | Flip the plates away and drive past a patrol unit at legal speed. | It pulls you over for no plates, like "No plates" does. |
| T1 | Parts > POG > Tyres: "Run-flat tyres". Shoot one of your own tyres (or drive over a police spike strip if one is around). | A message "Run-flat holding the .. tyre: about 10 miles left". The tyre looks soft but the car drives fine. Without run-flats the same tyre goes flat. |
| T2 | Keep driving on it for a few minutes at different speeds. | Handles a bit soft on that corner, no shaking. After about 10 miles (5 at over 80 mph) "Run-flat .. tyre is done" and it goes flat. |
| T3 | Ctrl+R. | All tyres full again; T1 works again. |

## H. Window tint (about 10 min)

| # | Do | Expect |
| --- | --- | --- |
| W1 | Parts > POG > Window tint: "Dark tint" on a pickup (D-Series). Look from outside, then from the driver's seat. | Side and rear windows dark, windshield clear. From inside you can still see out. Screenshot both. |
| W2 | Try Light and Limo, and two more cars (a Sunburst and a Roamer). | Three clearly different darkness levels on every car. Note any window that stays clear or any light (headlight, taillight) that went dark. |
| W3 | Break a tinted side window (shoot it or hit something). | It shatters like vanilla glass. |
| W4 | Only if W1 shows no tint: in the console (~) run `pog_core_main.setSetting("parts.tintMethod", "both")`, press Ctrl+R; if still nothing, the same with `"base"`. | Tell me which one worked. |
| W5 | Console: `pog_core_main.setSetting("parts.tintWindshield", true)`, then Ctrl+R. | The windshield is tinted too. |

## I. Beadlock drag wheels (about 10 min)

| # | Do | Expect |
| --- | --- | --- |
| B1 | Spawn a Gavril Barstow. Parts > Rear Wheels (under the rear suspension): pick "POG Beadlock Dragger Rear Wheels 15x10". | The car keeps rolling normally with Dragger rears on 28x10 drag tyres, and a polished ring with 24 small bolts on the outer edge of each rear wheel. Screenshot one rear wheel up close. Note any ring that floats off the rim, sits inside the tyre or spins differently from the wheel. |
| B2 | Try 15x12 and 15x14. | Same ring on each, wider wheels and tyres. Note a size where the ring looks too big or too small. |
| B3 | Do a few launches and a burnout. | Drives like the vanilla Dragger (the beadlocks add about 2 kg per wheel). No shaking, no wheel falling off. |
| B4 | Crash a rear wheel hard into a wall. | The ring bends with the wheel. Note if it stays floating in place while the wheel deforms. |

## J. Street plates and plate cover (about 10 min)

| # | Do | Expect |
| --- | --- | --- |
| Q1 | West Coast USA, any car. Parts > POG > License plates: "QUIET plates: Lone Star, white on black". Look at the rear plate up close. | White frame around a black plate, big white star on the left cut off at the edge, small TEXAS with a state outline on top, tall QUIET, small LONE STAR STATE at the bottom, four white slots. Screenshot it. Note if the star is missing (then image files from the mod don't load) or the text overlaps. |
| Q2 | Try "Lone Star blackout" and "Lone Star, yellow on black". | Same layout in dark grey, then in yellow (yellow frame too). |
| Q3 | Console (~): `pog_core_main.setSetting("parts.plateText", "SHHH")`, then Ctrl+R. | The street plate now says SHHH. |
| Q4 | Plates back to "Stock plates", then Parts > POG > Plate cover: "Smoked plate cover", then "Dark smoked". | The normal West Coast plate looks behind dark glossy glass, still readable with Smoked, barely with Dark. Screenshot both. Tell me if the plate turns fully black (then the see-through colour is not supported and I'll change the method). |
| Q5 | Plate cover back to "No plate cover". | The normal plate is back. |

## K. Impact feel and police rounds on your car (about 10 min)

New on 2026-12-09, unit-tested only. Hits on cars now throw paint chips, sparks and glass bits and have their
own sounds, and rounds that are not yours damage the car you drive by softer rules.

| # | Do this | You should see / hear |
|---|---|---|
| K1 | POG Control > Self-test. | The row "Impact sound files play in the target car" passes. If it fails the game could not load the new sound files; tell me. |
| K2 | Third person. Shoot the door of a parked car from a few metres. | Small flakes in that car's colour (plus a few grey and silver ones) fly off and fall, with a couple of sparks. The sound is a sharp metallic "tak-tonk", not the old crash clunk. Tell me if the flakes are too big, too small, too many or the wrong colour. |
| K3 | Shoot along the side of a car at a very flat angle. | A spray of sparks along the panel and a falling "pyeeew" whine. |
| K4 | Shoot a tire, a plastic bumper and the road next to you. | Tire: thud and a short hiss. Bumper: dull knock, dark bits. Road: crack and a sprinkle of grit. |
| K5 | Third person, sit in your car. POG Weapons app > **Police volley at my car (10 rifle rounds)** (or console `pog_weapons_main.policeTest()`). | Ten rounds hit your car from the left: chips fly, holes appear, glass breaks. Lines such as "Tire hit: losing air" or "Fuel tank hit: leaking" show for hits that matter. There is no gunshot sound in this test (no police car fires it). |
| K6 | The same from the driver's seat (first person). | Heavy thumps through the body for hits on your car, and sharp snaps for rounds that pass close. |
| K7 | After two volleys, drive. | The car still drives: tires go soft over about a minute instead of at once, a fuel leak drains the tank over minutes, the engine keeps running. Keep firing volleys and count how many it takes until the car is done. Tell me if that is too tough or too weak. |
| K8 | Console: `pog_core_main.setSetting("weapons.policeDamage", "full")`, Ctrl+R, two volleys. Then `"light"`, Ctrl+R, two volleys. | full: the old behaviour, the car can be dead in a few hits. light: even more forgiving than normal. Set it back to `"normal"` afterwards. |
| K9 | In a real chase: fire a few shots near the police, then stop the car. | When officers fire at you, the hits feel and sound like K5 and K6, with their gunshots. |

## L. Fixes from your first run: parts stay on, tougher windows, new flash, gun away in third person (about 10 min)

New on 2026-12-10, unit-tested only. These replace what you saw on the evening of 2026-12-09.

| # | Do this | You should see / hear |
|---|---|---|
| L1 | POG Control > Self-test. | "Light lens cracks" and "Game shows the light as broken" pass, and the second one says the light is still on the car. |
| L2 | First person, gun out. Fire a few single shots at a parked car. | A small, sharp star-shaped flash at the gun for a split second. No big yellow triangle. Tell me if it is now too small, still too big, or the wrong colour. |
| L3 | Shoot a headlight, a taillight and a mirror of a parked car, several rounds each. | The lens cracks and the light goes out. The headlight, the taillight and the mirror stay on the car, however many rounds you put into them. |
| L4 | Shoot a side window of a parked car with the pistol, one round at a time, and count. | Rounds 1 and 2 leave holes. From round 3 the glass shows the spiderweb. It breaks on round 6. Same count with a rifle. Tell me if 6 is too many or too few. |
| L5 | Shoot the upper part of a door, just below the window, five times. | Holes and small dents in the door. The window above stays whole. |
| L6 | Shoot the windshield. | Unchanged: cracks from the first hit, cracked all over after about four pistol rounds, stays in place. |
| L7 | First person, gun out. Switch to the orbit camera. | The crosshair disappears, a message says the gun only comes out in first person for now, and the POG Gun app shows "first person only". The gun key and the fire key do nothing here. |
| L8 | Switch back to the driver camera. | The gun is out again by itself. If you had put it away yourself before, it stays away. |

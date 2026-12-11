# One run sheet for everything not yet tested in game

Covers everything on main that has not had an in-game run yet:
- M3 pursuit AI
- gun run 6 (new aiming, real sounds, gun pool)
- the weapons and polish picks
- the POG parts menu (gap cam, plates)

Everything here is **unit-tested only**. About 2 to 2.5 hours in total. You can stop after any section and pick up
later. For each step, a short note is enough: "as written", or what looked wrong, where it happened and what the
overlay or radio said.

When you're done, just say "done" in the thread. The results are read from your user folder: `beamng.log`,
`settings/pog/status.json`, `settings/pog/selftest/report.json`, `settings/pog/chase/history.json` and
`settings/pog/weapons/report.json`.

The ids in brackets are the step numbers in the older sheets (`docs/archive/run-sheets/m3_1_pursuit.md`,
`docs/archive/run-sheets/weapons.md`, `docs/archive/run-sheets/weapons_polish.md`, `docs/archive/run-sheets/parts.md`). Those sheets have
more detail if a step is unclear.

## 0. Setup (once)

1. Close BeamNG and say so in the thread. The new zip is only swapped in while the game is closed. Then start the
   game again.
2. Pick **Freeroam > West Coast USA** in a fast vanilla car. Use **Borderless** display mode and turn traffic **off**
   for now.
3. In **POG Control**: check the mod is **On**, then turn **3D markers over police cars** on (Home tab). Open **POG Debug** too.
4. Use **Add app** to add **POG Gun** and **POG Weapons**.
5. In **Options > Controls > Gameplay**, bind **POG gun: next weapon** and **POG gun: previous weapon** if they
   aren't bound yet. Mouse wheel works well.

## A. Quick high-risk checks (5 min)

If one of these fails badly, stop there and tell me. It saves the rest of the run.

| # | Do | Expect |
| --- | --- | --- |
| A1 [P1] | **POG Control > Home > Self-test > Run**, standing still on a road with space beside you. | A finished report with PASS/FAIL lines, ideally no FAIL. Note any FAIL line. |
| A2 [parts P1] | Open **Vehicle Config > Parts**. | A **POG** slot at the top level with **POG items** inside: Gap camera, Tyres, Blackout switch, Strobes, License plates, Plate cover. |
| A3 [gun G1, G2] | Driver camera, take the gun out, then look straight ahead. | Crosshair in the middle of the screen. It turns red with an X through the windshield, and left click does nothing. |

## B. Parts menu (traffic off, about 30 min)

Fit everything at once so the car only respawns once. Go to **Parts > POG**:
- Gap camera: "Gap camera (360 cam on a suction pole)"
- License plates: "QUIET plates"

| # | Do | Expect |
| --- | --- | --- |
| B1 [gap G1] | Look at the rear of the car. | A suction mount at the top of the rear glass, a black pole leaning back, and the camera on top. Note if it floats, sinks into the car, or points the wrong way. |
| B4 [L2] | Look at the plates. Then press Ctrl+R. | Both plates read QUIET, and still do after the reload. |
| B5 [gap G6-G8] | Press C to cycle cameras to the "pog_gapcam" view. Look around with the mouse, including straight down at the mount. | Wide view from the camera on the pole, looking forward over the car. The pole is NOT hidden any more but you shouldn't see it: the view sits on the pole's own line, so it runs straight away from you (at most a thin line into the mount when it flexes). No sharp cut edge anywhere. The mount stays visible on the roof. The mouse turns it the same way as the driver view. In orbit the camera head is back, with a small ball where the pole meets it. |
| B5b | Open **Tuning > POG gap camera** and move **Camera field of view** (60 to 150 degrees, default 115). Apply, then go back to the gap cam view. Also try the zoom keys / mouse wheel in that view. | The view is narrower or wider to match the slider. Zoom changes it live and shows the FOV message. |
| B5d | Drive over a speed bump or kerb at 20-30 mph and watch the pole in orbit view, then in the gap cam view. | The pole and camera bounce very lightly (a few millimetres on the default pole, a bit more on a long one) and settle within a fraction of a second. No swinging, no drooping. |
| B5e | Fit **Plate cover: Smoked**, then **Dark smoked**, on a QUIET plate and on the stock plate. | The tint covers the whole plate evenly, edge to edge, centred; nothing sticks out. (Flip plates are gone from the menu.) |
| B5c | Look closely at the mount on 4 cars (e.g. the ones from your 2026-12-11 screenshots, a Sunburst, a D-Series and a Roamer). | All three suction cups sit on the roof/glass, not inside it, and the mount tilts with the roof. If one floats or still sinks, note the car and roughly how many cm; **Mount height offset** now fine-tunes from 0. |
| B10 [gap G2] | Open **Tuning** and move the sliders under "POG gap camera". Apply after each. | The mount, pole and camera move with the sliders. The gap camera view follows the pole tip. |
| B11 [gap G4] | Drive to 100 mph over some bumps and brake hard. | The pole holds still (a small quiver at the tip at most); nothing shakes loose or flies off. |
| B12 [gap G5] | Back into a wall at about 30 mph. | The pole bends or snaps off, and the car itself isn't hurt by it. |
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

## G. POG lights, run-flats, police radio (about 15 min)

Fit in **Parts > POG**: Blackout switch, Strobes "all round", Tyres "Run-flat tyres". In **Options > Controls > Gameplay** bind
**POG lights: blackout switch** and **POG lights: strobes**.

| # | Do | Expect |
| --- | --- | --- |
| R6 | With no POG items fitted, get a radar stop. | The police radio messages show on screen (no scanner needed any more). |
| S1 | At night, press the blackout key. | Headlights, tail lights, brake lights and reverse lights all off, also when braking or reversing. Press again: back to normal. |
| S2 | Press the strobes key. | Brake and reverse lights flash 3 times left, 3 times right, over and over; headlights flash too ("all round"). With the blackout on they stay dark. |
| S3 | Take the Blackout switch item off, then press its key. | A message says no blackout switch is fitted; the lights stay as they are. |
| S4 | At night with the blackout on, let a patrol car come up behind you. | It notices you only within about 70 m instead of about 140 m. |
| T1 | Parts > POG > Tyres: "Run-flat tyres". Shoot one of your own tyres (or drive over a police spike strip if one is around). | A message "Run-flat holding the .. tyre: about 10 miles left". The tyre looks soft but the car drives fine. Without run-flats the same tyre goes flat. |
| T2 | Keep driving on it for a few minutes at different speeds. | Handles a bit soft on that corner, no shaking. After about 10 miles (5 at over 80 mph) "Run-flat .. tyre is done" and it goes flat. |
| T3 | Ctrl+R. | All tyres full again; T1 works again. |

## H, I. (removed 2026-12-10: window tint and beadlock wheels are no longer in the mod)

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
| K1 | POG Control > Home > Self-test. | The row "Impact sound files play in the target car" passes. If it fails the game could not load the new sound files; tell me. |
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
| L1 | POG Control > Home > Self-test. | "Light lens cracks" and "Game shows the light as broken" pass, and the second one says the light is still on the car. |
| L2 | First person, gun out. Fire a few single shots at a parked car. | A small, sharp star-shaped flash at the gun for a split second. No big yellow triangle. Tell me if it is now too small, still too big, or the wrong colour. |
| L3 | Shoot a headlight, a taillight and a mirror of a parked car, several rounds each. | The lens cracks and the light goes out. The headlight, the taillight and the mirror stay on the car, however many rounds you put into them. |
| L4 | Shoot a side window of a parked car with the pistol, one round at a time, and count. | Rounds 1 and 2 leave holes. From round 3 the glass shows the spiderweb. It breaks on round 6. Same count with a rifle. Tell me if 6 is too many or too few. |
| L5 | Shoot the upper part of a door, just below the window, five times. | Holes and small dents in the door. The window above stays whole. |
| L6 | Shoot the windshield. | Unchanged: cracks from the first hit, cracked all over after about four pistol rounds, stays in place. |
| L7 | First person, gun out. Switch to the orbit camera. | The crosshair disappears, a message says the gun only comes out in first person for now, and the POG Gun app shows "first person only". The gun key and the fire key do nothing here. |
| L8 | Switch back to the driver camera. | The gun is out again by itself. If you had put it away yourself before, it stays away. |
| L9 | Shoot a police car's lightbar, spotlights and trunk antenna, a dozen rounds each, pistol then rifle. | Holes, lights may go out, but the lightbar, the spotlights and the antenna stay on the car. |
| L10 | Shoot a car's door and hood with the pistol. | Holes, paint chips and small dents, but no little orange spark particle on the panel. |
| L11 | Shoot your own car and a parked car 20 times each, any gun, watching the fps (POG Debug). | No bullet holes are drawn on cars any more, and the fps stays where it was. Paint chips, dents, glass and lights still react. |
| L12 | Open POG Weapons, Tune tab. | No carHole... settings, no maxHolesPerCar. Test tab (was Fire) has no Decal test buttons. Walls and roads still get holes. |
| L13 | First person, pistol. Fire single shots down an empty road, then at a wall about 10 m away. | An orange streak flies out from just past the gun on every shot, also at the close wall (it glows for a moment where it hits). Nothing pokes back at your eye. Tell me if you want another colour, a thicker or thinner streak, or only every few rounds. |
| L14 | Same with the rifle, firing fast, while watching the fps (POG Debug). | A streak on every round; the fps stays where it was. |
| L15 | Let the police shoot at you (or POG Weapons > Police volley at my car), watch from first person. | You can see their rounds coming as streaks too. Say if you would rather only see your own. |
| L16 | Driver camera, gun out. Look all the way left out of the window, then all the way right, then back. | The gun stays out the whole time. Switching to orbit still puts it away; back to driver brings it out. |
| L17 | Sit in your car, orbit camera. POG Weapons > Test tab > firing squad: side front, gun rifle, rounds 60, rate 0, spread 2, distance 15, shooters 5. Press **Fire squad**. | Rounds come at the nose from five points in a line 15 m ahead, landing all over the front: grille, headlights, windshield, hood. Tracers show where they come from. |
| L18 | Change side to back, then left, right and around, gun to pistol or shotgun, rate 1200, distance 40, spread 8. Fire each. | The rounds come from the side you picked (around = from every direction); higher spread and distance make more of them miss. Rate 1200 is a fast hail. **Stop squad** ends it early. |
| L19 | Fire squad while driving slowly. | The shooters keep up with your car. |
| L20 | Firing squad with each gun in turn, distance 15 then 100, sitting in the car (first person) and outside it (orbit). | Every shot is heard. Tell me: does the sound come from the shooters' side (left/right in your headphones), or from everywhere at once? Is the far shot quieter and more distant? Which guns sound wrong? |
| L21 | Stand outside a parked car (orbit camera, 5 m off its side). Shoot its front bumper, then its rear bumper. Then shoot a wall 30 m to your left and the road 20 m to your right. | Car hits sound from the front, then the back of that car; the wall hit from the left, the road hit from the right. Tell me if any of them still sounds like it comes from your own car. |
| L22 | Use "Nearest car shoots me 2 s" with your camera beside the shooting car, front then back. | Its gunshots come from the end of the car nearest where it fires from. |

## M. Third-person cursor aim (about 10 min)

New on 2026-12-10, unit-tested only. Replaces L7 and L8: the gun now stays out in third person.
Bind "POG gun: fire" to left mouse if you have not.

| # | Do this | You should see / hear |
|---|---|---|
| M1 | POG Control > Home > Self-test, mouse over the game. | "Third-person aim can read the mouse cursor" passes. |
| M2 | Parked next to a parked car, orbit camera, gun out. Move the mouse around. | The crosshair sits on the mouse pointer and follows it smoothly. The POG Gun app says "3rd person, cursor". |
| M3 | Put the pointer on the parked car on your driver side, left click a few times. | Rounds hit where the pointer is (hit marker). Your driver window breaks on the first shot (yellow before it). |
| M4 | Same with a car on the passenger side, beside you; then one behind you. | Passenger side: rounds go across the cabin and out of the passenger window. Behind: out of the rear glass. Straight through your own roof or hood: red, no shot. |
| M5 | Hold right mouse and swing the camera around, clicking left while holding. | The crosshair disappears while you swing, no shots. Release: it is back on the pointer within a quarter second. |
| M6 | Drive at 50+ mph down a road with traffic, shoot at cars beside and ahead with the pointer. | Shots land near the pointer (spread grows with speed as in first person). Say if aiming feels laggy or floaty. |
| M7 | Left click on a car while the gun is put away. | Nothing fires; the game's normal clicks behave as before. |
| M8 | Driver camera, gun out. | First person unchanged: crosshair in the centre, the mouse turns your head. |
| M9 | If you have a controller: turn the orbit camera with the stick. | The crosshair jumps to a fixed spot a little above the centre; moving the mouse puts it back on the pointer. |
| M10 | Swing the camera to one side with right mouse, let go, and keep driving and shooting for 20 seconds, through a turn too. | The camera keeps the angle you set, relative to the car (Greyson 2026-12-10: it must not auto-centre). The game's orbit camera has no centring timer in its code; if the view still creeps back or tilts by itself, tell me when (after how long, at what speed) and I will pin it. Also tell me if you want the camera to pan when the pointer reaches the screen edge. |

## N. Aiming and gun FX fixes from your 2026-12-10 evening run (about 10 min)

New on 2026-12-11, unit-tested only.

| # | Do this | You should see / hear |
|---|---|---|
| N1 | Orbit camera, gun out. Move the mouse fast in circles. | The crosshair is glued to the pointer, as smooth as the game itself, with a small dot in the middle. No arrow under it. If there is NO crosshair at all, tell me, then run `pog_core_main.setSetting("gun.gameCrosshair", false)` in the console to get the old one back. |
| N2 | Move the pointer onto a POG app (POG Gun, POG Cops), then back over the road. Left click on an app button. | Over the app: the normal pointer, no crosshair, no I-beam, and the click presses the button without firing. Back over the road: the crosshair returns. |
| N3 | Driver camera, gun out. Look right through the passenger window and sweep from the back edge of the glass to the front edge by the mirror. | A shot is allowed across the whole window, including the front part by the mirror that said "no shot" before. Through the windshield or the pillar: still red. |
| N4 | Debug view on, orbit from above, fire a few rounds to the driver side. | The red lines start about half as far from the driver door as before. |
| N5 | First person, gun out. | The dot is back in the middle of the crosshair, and it sits exactly in the centre of the screen. |
| N6 | Step out of the car (F) from the driver camera, gun out. Then switch the on-foot view to orbit. | The POG Gun app says "on foot, 1st person", then "on foot, 3rd person". |
| N7 | Fire the Glock, then the AR-15, at the concrete 3 to 5 m from you at a shallow angle, then at a wall 40 m away. | Close up the ricochets are clearly quieter than before. The Glock and SMG ping; the AR, AK and other rifles give a lower, longer howl with a crack. Far away it sounds about as before. Tell me if close is now too quiet. |
| N8 | Orbit, hold right mouse and swing. | Unchanged by this build (see my note on the delay); tell me if the delay is also there with the gun put away. |

## O. Final weapons fixes from your 2026-12-11 test (about 10 min)

New on 2026-12-11, unit-tested only. The seat prompt trick itself was tested by you in the console; the
automatic version in the mod is not.

| # | Do this | You should see / hear |
|---|---|---|
| O1 | Debug view on, orbit from straight above your car, fire a few rounds to the driver side (any car). | The red lines start level with the driver's head, about half a foot outside the driver's window, not out by the mirror. Tell me the car if it is still far out (that car may not report its window). |
| O2 | Shoot one side window of a parked car with the Glock, counting rounds. Then the AR-15 on another side window. | Round 1: a hole. Round 2: spiderweb. Round 3: it breaks. Same count for both guns. |
| O3 | Shoot the rear window of a parked ETK K-series, ETK 800 or Bastion, counting rounds. | It takes 4 rounds to break, and it no longer cracks like a tail light on the first round. |
| O4 | Orbit, gun out. Hover your own car's seats, then a car parked next to you (within about 40 m). | No seat outline or "Sit here" prompt on either car. Door handles, hood, trunk and interior switches still work. |
| O5 | Switch to the driver camera, then step out on foot. | The "Sit here" prompt is back in first person and on foot. |
| O6 | Fire single shots in first person, then in orbit, in daylight. | A clear orange-white star at the gun on every shot, a bit bigger and longer than before but not a big triangle. Tell me if it is now too much. |

## P. Pick any weapon from a dropdown (about 5 min)

New on 2026-12-11, unit-tested only.

| # | Do this | You should see / hear |
|---|---|---|
| P1 | Open POG Weapons, Test tab. Use the "your gun (in your hand)" dropdown to pick the patrol rifle, then the .50 BMG. | Both are in the list. The gun in your hand changes at once, with its name on screen, and fires that weapon. |
| P2 | Open POG Gun and open its gun dropdown. | It lists every weapon: street guns first, then police guns, then the test .50 BMG. Next / previous weapon keys go through all of them. |
| P3 | In POG Weapons, pick a weapon in the "test weapon" dropdown, then the firing squad "gun" and "side" dropdowns, and fire the squad. | Each is a dropdown that keeps your pick; the squad fires the gun you picked from the side you picked. |

## Q. Pointer in orbit and shot origin on every car (about 10 min)

New on 2026-12-11, unit-tested only.

| # | Do this | You should see / hear |
|---|---|---|
| Q1 | Orbit view, gun out, move the mouse over the road. | Only the crosshair, no normal mouse pointer. |
| Q2 | Move the mouse onto POG Weapons or POG Gun, click a button, then back over the road. | The normal pointer is back over the app and clicks work; it hides again over the road. |
| Q3 | Hold right mouse and swing the camera, let go. Then put the gun away, then switch to the driver camera. | Swinging works as before. With the gun away, and in first person, the normal pointer is back. |
| Q4 | Debug view on, orbit from straight above. Fire a few rounds to the driver side in 4 different cars (a small car, a sedan, a pickup, a van or SUV). | In every car the red lines start level with the driver dummy's head, about half a foot outside the driver's window. |
| Q5 | POG Control > Self-test after taking the gun out once. | Row "The gun hand starts at the driver's head" passes and names where it read it from. |

## R. Crack-past sounds and the weapons report (about 5 min)

New on 2026-12-11, unit-tested only.

| # | Do this | You should see / hear |
|---|---|---|
| R1 | Orbit view. Get to 3+ stars with rifle cops shooting at you (or POG Weapons > firing squad, gun "rifle", side "around", spread 4). | A sharp crack each time a round flies past close to your car, also with the camera far behind. |
| R2 | Same with the firing squad gun set to the Glock, then to the .40 duty pistol. | Glock 9 mm: a crack at short range at most (it is barely faster than sound). .40: no crack (slower than sound). |
| R3 | Shoot your own gun out of the window. | No crack from your own rounds. |
| R4 | After a long chase with shooting, send me beamng.log. | Few or no "slow report write" lines; weapons.report is no longer near the top of the perf line. |


## S. Gun audio: part by part, inside the car, ringing ears, far shots, handling, muzzle light (about 20 min)

New on 2026-12-11, unit-tested only. Settings are in POG Weapons > Test > "sound" (and POG Control > Settings).
Traffic off. Headphones help for S8.

| # | Do this | You should see / hear |
|---|---|---|
| S1 | Orbit view near your parked car. POG Weapons > firing squad, side "left", gun "pistol", 20 rounds, spread 8. Fire squad. | Each part sounds different: doors/fenders a metal "tink-bong", bumpers a dull plastic knock, tyres a thud and hiss, wheels a bright clang, glass the game's glass. |
| S2 | Same at the front (side "front"), then the back (side "back"). | Front: hood panels, a heavy knock off the engine, a crunch and spray hiss off the radiator. Back: a hollow bong off the fuel tank, and a few seconds later a drip. |
| S3 | Sit in the driver seat (first person). Fire the squad at your car again (side "left"). | Every hit sounds closer and duller (heard from inside). Rounds that come through make a second sound inside the cabin a moment later. A side window that shatters is followed by glass bits raining down. |
| S4 | Driver seat, every window up. Fire 3 Glock shots out of the driver window. Reset the car (R) after. | The first shot (it breaks the window) is the trapped window-up blast: much louder, boomy, short. The next ones sound like the window-down version. |
| S5 | Open the driver window, fire 3 shots. Then change POG Weapons > sound > "your gunshot inside the car" to 3, fire again; then to 0.5. | The window-down shot, getting louder at 3 and quieter at 0.5. "gunshots outside" does not change it. |
| S6 | Window up again. Fire 5 quick shots of the AR-15 or AK. | A high whine (ringing ears) and the world (engine, wind) muffled for a few seconds, slowly coming back. Turn "ringing strength" to 2: stronger; "ringing ears" off: none. Tell me if the muffling is missing (the game may only muffle fully or not at all). |
| S7 | Fire the shotgun, then the Glock until it is empty, then reload; then the revolver, empty it and reload. | Shotgun: a pump after every shot and a shell landing. Glock: a case landing after each shot, a dry click when empty, then magazine out, magazine in, slide forward. Revolver: no cases while firing; on reload the cylinder opens, cases drop, rounds go in, it closes. Switching guns racks the new one. "reloads, cases, dry trigger" changes their loudness. |
| S8 | Camera far away: POG Weapons firing squad distance 200 m, gun "rifle", side "left", sit in your car. Fire squad. | The crack past and the hit on your car come first, the bang of each shot clearly later (about 0.6 s at 200 m). "far shots heard late" off: everything at once. |
| S9 | POG Weapons > sound > "Sound direction test", facing forward with headphones. | Three shots with a message each (ui, channel3d, emitter). Tell me which ones came from your LEFT and whether any was silent. |
| S10 | Night (time of day after dark). Fire a few shots from your car, and fire the squad at you. | A brief warm flash of light around the muzzle on the car and road. "muzzle light at night" off: none. Tell me if fps drops while firing with it on vs off. |
| S11 | POG Control > Self-test. | Row setAudioParam ran (no error). |

## T. Right-click panning with the gun out, quieter cases (about 3 min)

New on 2026-12-11 night, unit-tested only.

| # | Do this | You should see / hear |
|---|---|---|
| T1 | Orbit view, gun out. Hold right mouse and move the mouse, let go, repeat a few times. | The camera swings like with the gun away. The pointer may show while right mouse is down; after release the crosshair is the pointer again. If it still does not swing: POG Control > Settings > gun.hidePointer off, and tell me if that fixes it. |
| T2 | Fire 10 Glock shots from the car. | A case lands after about every other shot, half as loud as before. |
| T3 | Shoot a parked car from 3-5 m (driver window), then fire the squad at your car from close (distance 4). | At each hole only a quick small sizzle and a few slow paint flakes; nothing streaks back toward you. A glancing hit at a shallow angle (a real ricochet) still throws a fast spark spray. |

# Bullet system run sheet

About 20 minutes. Nothing to send back: when you're done, say so in the thread. The results are read straight
from your BeamNG user folder (`settings/pog/weapons/report.json`, `settings/pog/status.json`, `beamng.log`).
This is the first in-game run of the bullet system, so expect rough edges: write down anything that looks wrong
(no hole, wrong glass breaking, a freeze) with the run number.

## Before you start

1. The mod zip is updated for you after the PR merges, while the game is closed (same `pog_0.1.0.zip`).
2. Start **Freeroam > West Coast USA** in an ordinary car with **traffic off**. Use **Borderless** display mode.
3. **Add app** > **POG Weapons**. It shows the selected weapon and four tabs: Fire, Tune, Hits, Perf.
4. Optional: bind keys in **Options > Controls > Gameplay**, entries starting with "POG:". Suggested:
   for example fire (camera), fire at mouse and next weapon on free keys. Everything below can also
   be done with the app buttons.
5. Spawn a second car to shoot at (any normal sedan, e.g. from the vehicle menu with "Spawn new"), park it 10-15 m
   in front of yours, and switch back to your own car. The camera aims the shots; free camera (`Shift+C`) is
   easiest for aiming at a precise spot, "Fire at mouse" works from any camera.

## Runs

| # | What | How | Look for |
|---|---|---|---|
| 0a | Car decal test | Stand still next to your car, camera on its side, press **Car decal test (on my car)** | A 0.5 m bullet hole on your car's door for 15 s. If nothing shows on the car, decals do not draw on cars: say so (this decides how car holes get done) |
| 0 | Decal test | Fire tab: point the mouse at a wall (or look at it) and press **Decal test (1 m, 15 s)** | A 1 m bullet hole on the wall with a green ball in front of it. If you only see the ball, decals do not draw: say so |
| 1 | Walls and road | Pistol. Aim at a building wall and fire 5 shots, then at the road ahead | Orange tracer streaks, a gunshot crack and impact thuds (placeholder sounds), small concrete holes (~3 cm) on the wall, a dust puff that is gone after a second; shots skipping off the road with a ricochet ping and a quick spark flash (no lasting orange glow, no dust cloud that stays) |
| 2 | Debug view | Fire tab: **Debug view** on. Fire a few shots | Coloured trajectories (colour = speed), labels at hits |
| 3 | Door | Pistol, 3 shots into the target car's front door | Small dents (about 1-2 cm) and, if run 0a showed a decal, small metal holes; Hits tab shows `steel:penetrate` crossings |
| 4 | Side window | Pistol, 1 shot into a side window, then a 2nd shot (try the ETK 800 and the patrol car) | 1st: the whole window turns to crazed (cracked) glass with a glass sound; 2nd: the window glass disappears with a glass-break sound. The door and roof around it must stay metal (dent, no shatter) |
| 4c | Trunk lights | Pistol, 1 shot into each inner taillight on the trunk lid | The lens shows the broken look (and the bulb goes dark if the car does that on a crash) |
| 4b | Through the car | Rifle, one shot through both side windows at head height | Both side windows shatter at once, round exits the far side (debug trail continues) |
| 5 | Tyre | Pistol, 1 shot into a front tyre | Tyre goes flat over about 20-40 s (slow leak), not instantly |
| 6 | Windshield | Pistol, 5 shots into the windshield | Crack marks, glass-impact sound; around the 4th hit the whole windshield shows the cracked look and stays in place |
| 7 | Lights | Pistol, 1 shot into each headlight | Light breaks and goes dark |
| 8 | Radiator and engine | Rifle, 5 shots through the grille | Switch to the target car and drive: the temperature gauge climbs or the engine loses power |
| 9 | Fuel tank | Rifle, 3 shots low into the rear quarter / under the rear bumper | Fuel leak (fuel gauge drops) |
| 10 | Shotgun | Shotgun, 1 shot at a door from 10 m | Nine small holes in a tight group |
| 11 | Car vs car | Get in your car. Fire tab: **Nearest car shoots me 2 s**, then **I shoot nearest car 2 s** | Shots come from the other car's roof and hit; no freeze |
| 12 | Reset | Switch to the target car and press `R` (reset vehicle) | Its holes disappear, tyres and glass are back |
| 13 | Rapid fire | Rifle, hold fire for 3 s at the target car, then open the Perf tab | The group opens up the longer you hold (recoil). Note the numbers: step ms, draw ms, VM ms, reply frames, last shot spread |
| 13b | Near miss | Stand 50 m in front of the other car (free camera is fine), Fire tab: **Nearest car shoots me 2 s** with the rifle selected | A sharp crack as rounds pass close by |
| 14 | Report | The report now saves itself every 30 s. Fire tab: **Save report** anyway. Then in the GE console (`~`): `pog_core_main.dumpStatus()` | Nothing to look at; this writes the result files |

## Gun from your car (run 5: reworked after run 4)

Add the **POG Gun** app. In **Options > Controls > Gameplay** bind the entries starting with "POG gun:":
**gun out / put away** (a free key, e.g. `G`), **fire** = **left mouse**, **reload** (e.g. `R` if free, or any
key), **driver window** and **passenger window** (two free keys). Unbind the old "POG: fire" keys if you bound them
in run 4 (they still work and now count ammo, but one fire key is enough). Left click only shoots while the gun is
out, so it does not get in the way of clicking things otherwise.

Use two cars: yours (try the Battlehawk and one other) and the target car parked 10-15 m to your side.

| # | What | How | Look for |
|---|---|---|---|
| G1 | Gun out | Driver camera (first person). Press the gun out key, then left click once, then put it away and click again | Reticle appears; one shot; with the gun away a click does nothing |
| G2 | Windshield | Gun out, look straight ahead through the windshield | Reticle **grey**, left click does nothing (no shot) |
| G3 | Side glass | Look out of the closed driver window | Reticle **yellow**: a shot breaks your window and the round goes out |
| G4 | Clear | Lean out (look far left past the mirror) or roll the window down | Reticle **green** |
| G5 | Reticle feel | Turn the view quickly left and right | The reticle keeps up closely (less drag than run 4) |
| G6 | Fire rate | Pistol: hold the fire key, then tap as fast as you can. Marksman rifle: same | Holding fires once; tapping never goes faster than the gun can cycle |
| G7 | Ammo | Fire the pistol until empty, then press reload once mid-magazine | Ammo count goes down in the app; empty = click + reload sound and it refills; the reload key works |
| G8 | Windows | Press the driver window key, then again; then the passenger key twice; also try the app buttons | Glass fades out and back each time, no double toggles; the button turns green "Driver down" while open |
| G9 | Own glass breaking | Window closed, shoot through it (yellow) | 1st round: your window shows the cracked spiderweb (like a windshield hit). Shoot it again: it breaks the vanilla way with shards left in the frame |
| G10 | Target glass | Shoot the target car's side window twice, then a rear quarter window on a Battlehawk | Same spiderweb then shards. Tell me if the Battlehawk quarter window still does nothing |
| G11 | Third person aim | Chase camera. Gun out. Hold right mouse to swing the camera towards the target car, release, move the cursor onto it, left click | The round hits where the cursor ring is. No muzzle flash. Turn on Debug view in POG Weapons to see where shots leave (about a foot out of the driver window) |
| G12 | Third person colours | Third person, aim at a target on the passenger side, across your own car | Ring **yellow**: firing breaks your passenger window and hits the target |
| G12b | Third person blocked | Aim at a spot low on the far side that only your own roof or bonnet would hide | Ring **grey**, no shot |
| G13 | Third person grace | Keep aiming around the car in third person, near the colour edges, while driving slowly | The colour should not flicker between grey and green; a grey ring that you think should shoot: tell me where you aimed |
| G14 | Sounds | Fire each weapon once from the driver camera, then once in third person, then from 30 m away (free camera) | New gunshots: inside the car muffled and boomy, outside sharper with an echo tail. If you hear the old backfire crack or nothing, say so (setting below) |
| G15 | Tracers | Debug view off. Rifle, hold fire for 2 s at a far wall | No orange fragments. Every 4th round shows a faint streak that only appears some way from you |

## Tuning to try if you like

All in the **Tune** tab, saved automatically:

- `weapons.smallDents`: on = small visible dents; off = only the real bullet push (no visible dents).
  `weapons.dentScale` makes either bigger (try 2-3 with small dents on).
- `weapons.tireLeak`: `instant` flattens tyres at once; `weapons.tireLeakScale` > 1 makes the slow leak slower.
- `weapons.sideGlassJ` / `weapons.windshieldJ`: how much round energy the glass takes before it gives way
  (lower = breaks sooner; 500 makes a pistol shatter side glass at once).
- `weapons.penetrationScale`: above 1 makes panels thicker (fewer rounds get through).
- `weapons.tracers`: tracer streaks for every round (off by default: only every 4th round of the rifles glows).
- `weapons.shotVolume`: gunshot volume. `weapons.gunSoundFiles` off goes back to the old placeholder crack.
- `gun.aimLag`: reticle drag (1 = default; lower = snappier, down to 0.25).
- `weapons.carHoleDecals`: off by default (decals do not show on cars yet and cost frame time).
- `weapons.fxVolume`: impact, ricochet and near-miss volume; `weapons.recoilBloom` off keeps every shot accurate.

## If something goes wrong

- Nothing happens when firing: check that POG Control says **On**, then run 14 anyway; the log says why.
- A freeze or crash: note the run number; `beamng.log` is read from your user folder.

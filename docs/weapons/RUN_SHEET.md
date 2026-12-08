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

## Gun from your car

Add the **POG Gun** app and bind "POG gun: aim", "fire", "reload", "driver window", "passenger window" in
Options > Controls > Gameplay (suggested: right mouse = aim, left mouse = fire, any free key = reload, two free
keys for the windows). Park next to the target car, driver camera (first person).

| # | What | How | Look for |
|---|---|---|---|
| G1 | Reticle | Aim on. Look ahead through the windshield, then at the A-pillar, then out of the closed side window | A small ring in the centre: amber through glass, grey on the pillar/dash, green out of an open window or when you lean out |
| G2 | Lean out | Look far left (past the mirror) | The camera moves towards the window (vanilla) and the reticle turns green once the door frame is out of the way |
| G3 | Driver window | Press the driver window key, then again | The glass fades out in about 0.3 s and back in; the app shows it; shots go through without breaking it while open |
| G4 | Passenger window | Same with the passenger key | The front passenger window fades |
| G5 | Shoot | Pistol, shoot the target car's tyre through the open window | The round hits where the reticle was; muzzle flash, quiet brass a moment later |
| G6 | Recoil | Rifle, hold fire for 2 s at a wall | The reticle climbs and wanders while the camera stays still; pull it back down with the mouse |
| G7 | Ammo | Keep firing until empty | Click when empty, short reload sound, ammo count refills in the app |
| G8 | Own glass | Window closed, shoot through it | Your own window crazes or breaks and the round still goes out |
| G9 | Third person | Switch to the chase camera and fire | Shots leave from your roof line towards the reticle |

## Tuning to try if you like

All in the **Tune** tab, saved automatically:

- `weapons.smallDents`: on = small visible dents; off = only the real bullet push (no visible dents).
  `weapons.dentScale` makes either bigger (try 2-3 with small dents on).
- `weapons.tireLeak`: `instant` flattens tyres at once; `weapons.tireLeakScale` > 1 makes the slow leak slower.
- `weapons.sideGlassJ` / `weapons.windshieldJ`: how much round energy the glass takes before it gives way
  (lower = breaks sooner; 500 makes a pistol shatter side glass at once).
- `weapons.penetrationScale`: above 1 makes panels thicker (fewer rounds get through).
- `weapons.tracers`: tracer streaks for every round (on by default); off shows only real tracer rounds.
- `weapons.shotVolume`: gunshot volume (the sound is a placeholder until we add a real gunshot).
- `weapons.fxVolume`: impact, ricochet and near-miss volume; `weapons.recoilBloom` off keeps every shot accurate.

## If something goes wrong

- Nothing happens when firing: check that POG Control says **On**, then run 14 anyway; the log says why.
- A freeze or crash: note the run number; `beamng.log` is read from your user folder.

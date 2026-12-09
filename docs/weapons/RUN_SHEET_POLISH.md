# Run sheet: weapons and polish picks (P1-P14)

Build: branch `claude/project-thread-df3phd` (main + PR 19 pursuit AI + these picks). Everything here is
**unit-tested only**; this sheet is the first in-game run. West Coast USA, daytime, traffic on (the default
amount is fine), Borderless window. Note what you see per step; "as written" is a fine answer.

After the run, the files that help most: `beamng.log`, `settings/pog/selftest/report.json`,
`settings/pog/chase/history.json`, `settings/pog/weapons/report.json`.

## Start

**P1 Self-test.** POG Control > **Self-test** > Run, standing still on a road with space beside you. It
borrows a car, fires at door, glass, tyre, light, radiator, tank and engine, then a road shot, and shows
PASS / FAIL lines. Expect: a finished report, ideally no FAIL. Write down any FAIL line (the report file has
the details).

## Gun from your car

**P2 Moving accuracy.** Gun out, parked: note the crosshair gap. Drive at ~40 mph, then ~90 mph: the gap
should open a little, then more. Hit a kerb or a bump: the gap jumps open and settles in about half a
second. Setting `gun.movingAccuracy` (0 = off, up to 3).

**P3 Bullet holes on cars.** Shoot a parked car's door, bonnet and a side window from ~5-10 m. Expect: small
dark holes with a light ring (glass: a wider pale halo) that stay on the panel as you walk around it and
move with the car when it is pushed. Tell me if they are hidden inside the body (raise
`weapons.carHoleOffset`, 0.02 now) or float off it (lower it), and which car you used.

**G-A Arm out of the window (run 7 fix).** Third person (chase camera), gun out, a car or wall ahead down the
road. Expect: the crosshair is white or yellow, not red, and the round lands on it. Aim just ahead of your own hood
on the passenger side: red (it would go through your hood). Aim out the passenger side: the shot goes across the
cabin through the passenger window (yellow until it breaks). In first person, rounds should visibly leave just
outside your driver window, never from the passenger side. Tell me if the hand point feels too far out or too
close (`ARM_OUT` 0.35 m).

**G-B Cars with no glass.** Take a convertible (the Scintilla Spyder you used): gun out, the crosshair should be
white on the open sides from the start, not yellow.

**G-C New gunshots.** Fire each gun once inside the car and once with the camera outside. They should have a
punch, a low boom and an echo now, not a tick. Say which guns still sound wrong and how (too boomy, too long,
too quiet next to the engine).

**G-D Run 8 fixes.** (1) Lean out of the window slowly while firing: the shot should get louder and more open
gradually, no jump. (2) Crosshair: four small lines, no dot; spray the AK and watch them spread and settle. Hit a
tire or the engine bay: the hit X is red; a door: white. (3) On foot, shoot through a parked car's windshield at
the seat: rounds go where the crosshair is (debug trails start at your eye). In a car, the same through another
car's side glass. (4) Muzzle flash in both views; sparks on a wall ricochet stay on the wall, never through it.
(5) Shoot into the sky with debug on: no fps drop. (6) Put 40+ holes in a car with holes on: no lag. Say if holes
look too plain without the ring (`weapons.carHoleRing` brings it back).

**P13 Gun picker and one gun per car.** In the POG Gun app (it is a little taller now; drag it bigger if
the buttons are cut off) open the gun dropdown while driving at ~50 mph and pick another gun. Expect: the gun
changes at once, the car keeps its speed (no reset). Pick the AK in car A, switch to car B (another model or
config) and pick the SMG, go back to car A: a toast says "AK-47 (7.62x39) (this car's gun)". During a chase the top row
shows the stars, ARMED after you shoot, and what the police are doing. Setting `gun.perCar` off = one gun
for all cars.

## Cops and gunfire (needs `chase.enabled`, a patrol unit on the map)

**P4 Heard shots.** With a patrol car out of sight (around a corner, 100-400 m), fire a few pistol rounds.
Expect: radio "I'm hearing shots fired close by, responding", then "Dispatch to all units, shots fired,
suspect is armed"; the unit drives to roughly where you fired, lights and siren, and searches. With a rifle
(AK/AR) it should hear you from farther away (900 m vs 500 m for pistols).

**P5 Seen shooting.** Fire with a cop watching you. Expect: "Shots fired, shots fired! Driver of the ... is
shooting", straight into a pursuit, backup comes at once (one car more than usual), and the chase is never
called off for being too dangerous. You can still escape by losing them until the search times out.

**P6 Shot-up cop car.** Shoot a unit's engine bay (front grille / bonnet) about four times. Expect: "I'm hit,
my vehicle is disabled, I'm out of the pursuit", the car stops with its lights flashing, dispatch sends
another unit (new callsign). Tyres alone should never take a unit out; bodywork only after very many rounds.
Drive away until the wrecked unit is out of sight: it disappears and comes back later repaired.

**P7 Cops shoot back.** After firing at a unit, stop near it (or let a box pin you). Expect: about a second
later the officer fires controlled pairs at your car with pauses; your car takes real damage (glass, tyres,
engine). While their car is moving they do **not** fire (your choice: only from a stopped car). About 20 s
after your last shot they hold fire again even if they can see you. Settings: `chase.policeShoot`,
`chase.policeFireMode` (realistic | action), `chase.policeAccuracy`.

**P8 Crossfire.** Same as P7 with a traffic car between you and the officer. Expect: no police fire until the
line is clear.

**P14 No plates.** Needs the combined build with the parts menu. Parts menu > License plates > No plates.
Drive past a patrol car at legal speed, within about 35 m. Expect: radio "... with no plates, I'll be making a
stop", lights on; pull over to get the ticket. Right after, the same unit leaves you alone for 5 minutes. With
stock or QUIET plates nothing happens. Setting `chase.noPlateStops` off = no stops for it.

## Traffic and 911 calls

**P9 Bystanders.** Fire near traffic. Expect: nearby cars flee or pull over, some honk; a car you hit flees
and honks. If nothing reacts, look for "traffic reaction failed" in `beamng.log` and send me that line.

**P10 911 call.** Far from any patrol unit (no one hears it), fire next to traffic. Expect: 20-50 s later
"Dispatch to all units, caller reports shots fired from the ...", and a unit heads for the spot. Shooting a
traffic car gives "caller says the driver of ... shot at their car" sooner.

## Settings and performance

**P11 Switches.** Turn off `chase.gunfireReactions`, `chase.witnesses`, `chase.shotUnitsDropOut`,
`chase.policeShoot` one at a time and check that part stops.

**P12 Performance.** During a gunfight with 2-3 units, note fps against a normal chase. POG Weapons > Perf
shows draw ms (car holes add to it).

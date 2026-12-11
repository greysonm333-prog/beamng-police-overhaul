# Run sheet: cop cars by wanted level

West Coast USA, Borderless window, traffic on. Install the new zip with the game closed.

1. **Self-test** (POG Control > Self-test > Run). `police.fleet` should pass and list 9 cars: 3 patrol, 3 fast,
   3 pursuit, all `pog_*` or `police_v8_awd_A`. A fail names any stand-in.
2. **Look at them.** Vehicles menu > Bruckell Bastion: "POG Police Sport GT" and "POG Police Battlehawk"; ETK 800:
   "POG Police 844 Stage 1"; ETK K-Series: "POG Police KC8x TTSport+". Spawn each once: lightbar on the roof,
   livery (Bastions and ETK 800), KC8x black with a lightbar. Note anything that looks wrong (livery missing on
   the Battlehawk hood is a known risk).
3. **Speed.** In each, a Dragy 0-60 and 60-100 run (the meter saves them). The ETK should beat the Bastion's 5.4 s.
4. **1-2 stars.** Speed past a patrol until a chase starts; only Bastion V8 / ETK 800 cars should come.
5. **3 stars.** Keep it going (ram a unit, run reds) until heat 3: a Sport GT should join as backup.
6. **4-5 stars.** Shoot or keep ramming to heat 4+: Battlehawks and KC8x should come.
7. **Stragglers.** On the highway, pull away from a slow unit. When it is far behind and out of sight it should
   vanish and a faster car join. beamng.log shows "behind and losing ground; back to the pool".

### Shortcut: POG Cops test tools

Steps 4-6 are quicker with the POG Cops app (it lists which car each unit is, with its tier, under "Units"):

- **Wanted stars (test) − / +** sets the stars at once (0-5). Going above 0 starts a pursuit.
- **Car behind me: Patrol car / 3-star car / 4-5 star car** puts a car of that tier right behind you. With no
  chase on, you become wanted at that tier's stars. With a cop already out, it joins as an extra unit that stays
  in the chase whatever "Backup units" says (stack three to test the rolling box).
- **Pool cars** lists every car in the pool (parked / total). **Behind** adds that exact car; **Solo** starts a
  one-on-one with it. "Last spawn failed: ..." says why a car could not be placed (none parked, no road).

T1. Stars to 2, then 3, then 4, with "Backup units" at 2 or more: check the backups that join match the tier.
T2. Solo each pool car in turn on a straight and floor it: note which ones keep up.

Send back: `settings/pog/selftest/report.json`, `beamng.log`, and what you saw at each step.

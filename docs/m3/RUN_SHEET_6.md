# Run sheet 6: rams, call-offs, roles, arrests (2026-12-11 evening)

What changed after your 2026-12-11 evening run (all unit-tested, none run in game yet):

- **Rams:** "rammed a police car" is booked only when you hit the cop. A cop that drives into you, or pulls out
  across your path ahead of you, is not your ram.
- **Supervisor:** a 1-2 star chase is called off only after it stays very reckless through three checks in a row;
  at 3 stars and up never. **POG Control > Settings > chase.supervisorCallOff** off: never called off.
- **Roles:** the lead cop changes only when another is 60 m closer for 6 s; losing sight for under 6 s keeps
  everyone's job. Cops wait 4 s before they call you lost.
- **Arrest:** a cop that crashed hard (a pole, a wall, a head-on), or lies on its side or roof, cannot arrest you
  or take your surrender. It can again once it drives on. The chase log says "X crashed (55 -> 0 mph, damage N)".
- **PIT and traffic:** only a car in your lane or the next one, about a second ahead, stops a PIT now; a push
  already under way stops only for a car right in front of or beside you. **chase.pitBystanders**: loose
  (default), strict (the old rule), off.
- **0.0 s outcome:** a chase started with the wanted-level buttons now counts its time from that moment.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Cop hits you | POG Cops **1 cop behind me**, drive 30-40 mph and brake hard so it runs into you | No "rammed a police car" message, wanted level unchanged | 2 min |
| 2 | You hit a cop | Same, then swerve into its side on purpose | "rammed a police car" booked, level goes up | 1 min |
| 3 | Wrecked cop | 1-2 cops, lead one into a pole or wall at speed (brake-check it into one), then stop next to the wreck and wait 10 s | No arrest while only the wreck is near; another cop that arrives and stops by you does arrest after 5 s | 3 min |
| 4 | Reckless at 1 star | 1 star, drive flat out through traffic for 2+ minutes | Chase goes on. With `chase.supervisorCallOff` off it can never be called off | 3 min |
| 5 | Roles | **4 cops behind me**, drive through corners and over crests for 2 minutes | Far fewer `role:` lines in the log than last time (524 in 35 min) | 2 min |
| 6 | PIT in traffic | Traffic on, 1-2 stars, POG Cops **1 cop behind me** on a busy highway, 50-90 mph | It PITs with cars two lanes over or further ahead; the log's "PIT ended (bystanders)" only with a car right by you | 3 min |
| 7 | Self-test | POG Control > Self-test > Run | Row `chase.crashDamage` passes with a damage number | 20 s |

## Log lines read afterwards

- `X crashed (A -> B mph, damage N); it cannot arrest until it drives on`, `X drives on after its crash`.
- `arrest by X (damage N)` / `surrender by X (damage N)`: the damage numbers set `chase.arrestMaxDamage` later.
- `outcome arrest after N s`: N should be the real length of the chase.
- `role:` lines and `X rammed at N mph`.

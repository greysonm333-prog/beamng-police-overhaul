# Cop cars by wanted level

Greyson's picks (2026-12-10): every cop car wears a police livery (black or grey with a lightbar when the game has
no US livery for the model), no SUVs, no Sunburst, no unmarked cars. Faster cars come in as the wanted level
(heat level 0-5, the HUD's stars) climbs; patrol cars stay in the chase. 4-5 stars will also call the helicopter
(not built yet).

| Tier | Stars | Cars (config) | Built from |
|---|---|---|---|
| patrol | 0-2 | `bastion/police_v8_awd_A` (stock), `etk800/pog_patrol` | 844 Police + stock `etk_engine_i4_2.0_ecu_250_stage1` and `_internals_heavy` (aim: a little quicker than the Bastion's 5.4 s) |
| fast | 3 | `bastion/pog_sportgt` | stock Sport GT (488 hp) + police equipment and Belasco livery; speed limiter off (stock Sport GT stops at 139 mph, slower than the patrol Bastion) |
| pursuit | 4-5 | `bastion/pog_battlehawk`, `etkc/pog_kc8x` | stock Battlehawk (717 hp) + police equipment and livery (no pushbar: its bumper has no slot); stock KC8x TTSport+ (603 hp) + the KC6x highway police lightbar and flashers, the other cops' siren (`soundscape_siren_20`), paint Black Diamond, no livery (only a German one exists) |

Stock numbers are from the game's `info_*.json`; ours have no numbers until measured in game (Dragy).

## How it works
- `pog_police_configs.TIERS` lists the cars; each `pog_*` config names a stock fallback used when the game does not
  list ours (`source = "fallback"`; the self-test check `police.fleet` fails then).
- The pool (`pool.size` 9 = `pool.fastCars` 3 + `pool.pursuitCars` 3 + patrol) is pre-spawned at level load as
  before (cold spawns freeze the game 0.4-0.9 s). At most 6 chase at once.
- A new unit (patrol spawn, respawn, backup) takes a parked car of the best tier the heat level allows
  (`tiersFor`: 3 -> fast, patrol; 4+ -> pursuit, fast, patrol). The one-on-one test always gets a patrol car.
- `pog_chase_straggler`: a unit in a pursuit more than 350 m from the suspect that has not closed in by 15 m over
  10 s, for 12 s, goes back to the pool once the player cannot see it. Its slot is free for a faster car and a
  parked car costs no physics (Greyson: patrol cars "will just fall behind and lag the game"). Its replacement
  joins ahead of the suspect on his road at once (`chase.swapAhead`, see `docs/chase.md`).
- `pool.fleet` (override) and `pool.fleetMode = all` still work and make an untiered pool.

## Building the configs
`python3 tools/cop_configs/make_cop_configs.py <dir> mod/vehicles`, where `<dir>` holds the stock `bastion/`,
`etk800/`, `etkc/` `.pc` files copied out of `content/vehicles/<model>.zip`. Each one is a stock performance
config with the stock police parts laid over it. `tools/cop_configs/jbeam_lenient.py` checks a `.pc` against the
model's jbeam (every chosen part fits its slot); engines, bulbs and wheels live in `common.zip` and are taken
unchanged from the stock donors.

## Test tools (POG Cops)
- `pog_chase_main.setStars(n)`: wanted level exactly n (0-5) via `heat.setLevel` (ledger entry "test"); above 0
  starts a pursuit from patrol.
- `spawnBehind(choice)`: a car of tier `patrol|fast|pursuit` or exact `model/config` right behind the player
  (the one-on-one placement). With a unit out it is a backup with `pinned` set, which the backup count never
  sends home (the chase ending still does); with no chase on the player becomes wanted at the tier's stars (>=1).
- `solo(choice)`: one-on-one with that tier or car. App rows: `pushTestUi().fleet` and each unit's `car`/`tier`.

## Unverified in game
- Whether the game lists our `pog_*` configs and spawns them with the right parts and paint (`defaultPaintName1`).
- Whether the Belasco livery covers the Battlehawk's own hood and spoiler (its `globalSkin` may not map there).
- Whether the stage 1 ETK patrol is quicker than the Bastion, and the real numbers of all four.

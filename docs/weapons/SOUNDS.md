# Gunshot sounds: source and credits

The gunshots in `mod/art/sound/pog/gun_*.ogg` are cut from **The Free Firearm Sound Library** by Still North
Media (Ben Jaszczak), funded on Kickstarter in 2014 and released under **CC0 1.0 Universal** (public domain): no
attribution is required, this credit is a courtesy. Mirror used: <https://github.com/buddingmonkey/FreeFirearmsSFXLibrary>
("Prepared SFX", the "near distance, front of shooter" and "mid distance, front of shooter" tracks of each gun,
96 kHz / 24-bit). Since 2026-12-09 each shot is layered: near-mic crack + mid-mic body + a synthesized low thump +
a synthesized outdoor tail (see the script's header).

| Sound file | Recording | Used by |
|---|---|---|
| `gun_pistol9_*` | Walther PPQ, 9 mm (X_39P, mid X_31P) | duty pistol 9 mm, Glock 19, Glock with switch |
| `gun_pistol45_*` | Colt 1911, .45 (A_42P, mid A_34P) | duty pistol .40 |
| `gun_revolver_*` | Smith & Wesson 642, .38 Special (V_27P, mid V_22P) | .38 snub revolver |
| `gun_smg_*` | Carl Gustav M45, 9 mm (G_31P, mid G_20P, pitched +3 %) | micro SMG |
| `gun_ar15_*` | AR-15, 5.56 (D_32P, mid D_24P) | patrol rifle, AR-15 |
| `gun_ak47_*` | AK-47, 7.62x39 (C_28P, mid C_31P) | AK-47, AK pistol |
| `gun_shotgun_*` | Benelli Nova, 12 ga (O_21P, mid O_17P) | shotgun (buck and slug) |
| `gun_sawedoff_*` | Charles Daly pump, 12 ga (H_21P, mid H_16P, pitched +4 %) | sawed-off shotgun |
| `gun_marksman_*` | Tikka T3, .30-06 (W_29P, mid W_24P) | marksman rifle |
| `gun_heavy_*` | Mosin Nagant, 7.62x54R (M_21P, mid M_26P, pitched -18 %) | .50 BMG test gun |

Each gun has three versions: `ext` (outside), `int` (heard from inside the car with a window down: the outdoor
recording through the cabin) and, since 2026-12-11, `cab` (inside with every window up: the blast trapped in the
cabin; a gated dry shot, a few strong early reflections 1-9 ms, a short diffuse tail, a one-cycle pressure thump and
a low rumble). `python3 -I tools/import_gun_sounds.py <library> <out> cab` rebuilds only the `cab` files.

Rebuild: check out the files above (`git clone --filter=blob:none --no-checkout`, then `git checkout HEAD -- <file>`;
the whole library is ~3.4 GB) and run `python3 -I tools/import_gun_sounds.py <library folder>`. The script writes
the .ogg files and `mod/lua/common/pog_lib/gun_sound_data.lua`.

## Gun handling sounds (2026-12-11)

`mod/art/sound/pog/mech_<set>_<event>.ogg` are cut from the same library's **Master Tracks** (handling recordings,
CC0) by `tools/import_gun_mech.py`, with `mod/lua/common/pog_lib/gun_mech_data.lua` (lengths). Before 2026-12-11
the game's turn-signal clicks stood in for every reload, case and dry trigger.

| Set | Gun recorded | Events (track) |
|---|---|---|
| `pistol9` | Walther PPQ | out X_5, insert X_4, rack X_17, dry X_19 |
| `pistol45` | Colt 1911 | out A_5, insert A_4, rack A_17, dry A_19 |
| `revolver` | S&W 642 | open V_14, load V_18, close V_15, dry V_5 |
| `smg` | Carl Gustav M45 | out G_9, insert G_8, rack G_10, dry G_3 |
| `ak47` | AK-47 | out C_11, insert C_10, rack C_13, dry C_7 |
| `ar15` | AR-15 | out D_3, insert D_4, rack D_11, dry D_16 |
| `shotgun` | Benelli Nova | load O_3, pump O_6, dry O_8 |
| `sawedoff` | Charles Daly | open H_4, load H_7, close H_5, dry H_8 |
| `marksman` | Tikka T3 | out W_5, insert W_4, rack W_12, dry W_13 |
| `heavy` | Mosin Nagant | load M_1, rack M_14, dry M_10 |

Which events play when: `pog_lib/gun_mech` (magazine out/in, slide only after running dry; shell by shell for the
pump; revolver open, cases out, loads, close; pump after every shotgun shot; the new gun racked on a switch).

## Impact sounds (2026-12-09, part by part since 2026-12-11)

`mod/art/sound/pog/hit_<name>_<n>.ogg` are **synthesized** by `tools/make_impact_sounds.py`: every sample is
computed (filtered noise bursts, decaying partials, sliding tones), no recording is used, so there is nothing
to credit or license. Rerun the script to rebuild them (fixed seeds, the output is the same every time). `_ext` =
heard outside the car that is hit, `_int` = heard sitting in it (low thump, dull ring, cabin reflections).

| Name | Variants | What it is |
|---|---|---|
| `panel_ext` / `panel_int` | 4 / 4 | sheet steel: doors, fenders, roof, hood, trunk |
| `block_ext` / `block_int` | 3 / 2 | engine block or oil pan: hard knock, short and heavy |
| `radiator_ext` / `_int` | 2 / 2 | radiator or oil cooler: thin crunch, then a coloured spray hiss |
| `tank_ext` / `_int` | 3 / 2 | fuel tank: hollow bong |
| `rim_ext` / `_int` | 3 / 2 | wheel rim: hard bright clang |
| `tire_ext` / `_int` | 3 / 2 | tyre: rubber thud and air hiss |
| `plastic_ext` / `_int` | 3 / 2 | bumpers, trim: dull knock |
| `cabin_int` | 4 | a round coming through into the cabin you sit in (1-2 seat, 3-4 dash) |
| `glassrain_ext` / `_int` | 3 / 3 | glass bits raining down after a window shatters |
| `drip_ext` | 2 | fuel dripping from a holed tank |
| `ricochet` / `ricochet_heavy` | 4 / 4 | ping and whine; rifles and up: crack, lower clang, longer howl |
| `world` | 3 | round stopped by concrete or asphalt |
| `snap` | 3 | supersonic crack of a near miss |
| `brass_small` / `brass_large` / `shell` | 4 / 3 / 3 | spent pistol case, rifle case, shotgun shell landing |
| `ring` | 1 | ringing ears: ~3.9 kHz whine with a faded 6 s tail (pog_weapons_audio) |

Glass, lights and mirrors keep the game's own glass recordings. Not listened to by a person in game yet.

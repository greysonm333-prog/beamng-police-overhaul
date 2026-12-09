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

Rebuild: check out the files above (`git clone --filter=blob:none --no-checkout`, then `git checkout HEAD -- <file>`;
the whole library is ~3.4 GB) and run `python3 -I tools/import_gun_sounds.py <library folder>`. The script writes
the .ogg files and `mod/lua/common/pog_lib/gun_sound_data.lua`.

# BeamNG Police Overhaul (working name: POG)

A police-pursuit and street-racing overhaul for **BeamNG.drive v0.40**, single player
first, with multiplayer (BeamMP) kept possible. BeamNG provides vehicles, physics and
maps; every police and gameplay system is built here.

- Design document: <https://claude.ai/artifact/SB7Z6CN2tQiTRQJbCt2rDR>
- Current milestone: **M0, technical spikes**. Small probe mods that check, inside the
  real game, whether the engine APIs we plan to rely on behave as expected.
  See [docs/spikes/README.md](docs/spikes/README.md).

## Repository layout

| Path | What it holds |
| --- | --- |
| `mod/` | Exactly what goes into the mod zip (`lua/`, `scripts/`, `ui/`, ...) |
| `mod/lua/ge/extensions/pog/` | Game Engine (GE) Lua extensions, namespace `pog_` |
| `mod/lua/vehicle/extensions/pog/` | Vehicle Lua extensions (run once per vehicle) |
| `mod/scripts/pog/modScript.lua` | Entry point BeamNG runs when the mod loads |
| `tests/` | Unit tests for pure-logic modules, run outside the game |
| `tools/` | `test.sh` (lint + tests) and `package.py` (builds the zip) |
| `docs/` | Spike instructions and engineering notes |

## Building and testing

Requirements: LuaJIT, [luacheck](https://github.com/lunarmodules/luacheck), Python 3.

```sh
./tools/test.sh               # luacheck + unit tests
python3 tools/package.py      # writes dist/pog_<version>.zip
```

CI runs both on every pull request and attaches the zip to the run.

## Installing in the game

1. Build the zip (or download it from the latest CI run's artifacts).
2. Open your BeamNG user folder: in the BeamNG launcher, choose **Manage User Folder**,
   then **Open in Explorer**.
3. Copy the zip into the `mods` folder there and start the game.
4. Check the mod is enabled in **Mods > Repository/My Mods**.

See [CONTRIBUTING.md](CONTRIBUTING.md) for code standards.

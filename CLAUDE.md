# CLAUDE.md — permanent instructions for this repo

Police overhaul + street-racing mod for BeamNG.drive 0.40.6 (single player, keep BeamMP possible).
BeamNG gives vehicles, physics, maps; every system is ours. Owner: Greyson (expects polished, tested code).

## Read first
- `PROGRESS.md` — what is done, in progress, known bugs, next steps. Update it when a feature lands.
- `docs/architecture.md` — layers, rules, subsystem contract, events.
- `docs/spikes/RESULTS.md` — what M0 measured in game (the source of truth for engine behaviour).

## Rules
- Only `mod/lua/ge/extensions/pog/adapter.lua` calls the engine. Mark each call `[verified]` (measured in game)
  or `[unverified]`. Never invent API functions: check the beamng-lua-atlas (0.40.5 docs) or game Lua first.
  Every unverified adapter function needs a probe in `selftest/calls.lua` (a spec enforces it); the self-test's
  engine-call check (`settings/pog/selftest/engine_calls.json`) is how a marker becomes verified.
- Periodic work via `pog_core_scheduler`, never a module's own `onUpdate`. Settings via `pog_core_config.define`.
- Subsystems implement `pogStart/pogLevelReady/pogLevelEnd/pogStop/pogStatus`; `pogStop` undoes everything.
- Shared pure modules live in `mod/lua/common/pog_lib/` (`require("pog_lib/x")`). Never put a module where its
  require path equals an extension's (`pog_x_y` is loaded as `require("pog/x/y")`); a spec checks this.
- Pure logic in separate modules with unit tests; engine glue tested with `tests/support/fake_engine.lua`.
- Lua 5.1/LuaJIT, 2 spaces, <=120 cols, luacheck clean, named constants with units, doc comments.
- Never claim something works in game without an in-game run; say "unit-tested" vs "tested in game".

## Commands
- `./tools/test.sh` — luacheck + all unit tests (own runner `tests/run.lua`; busted is unavailable).
- `luajit tests/run.lua tests/spec/<file>_spec.lua` — one spec.
- `python3 tools/package.py` — build `dist/pog_<VERSION>.zip`; `--check` validates layout; `--dev` builds the
  developer tools zip from `devmod/` (M0 spikes + perf run; never part of the mod zip).

## Workflow
- Branch per milestone (`m<N>/integration`), PR to main, Greyson merges. Commit stable work before new features.
- Test buttons go in the `pog_ui_devtools.register{...}` registry (shown in POG Control > Tools and POG Cops), not
  in an app's Vue file; new settings appear in POG Control > Settings by themselves (`docs/architecture.md`).
- In a Vue app never use a native `<select>` or a bare `<input>` for typing: use the app's `makeFields` helper
  (`fields.dropdown`, `fields.box`); see `docs/architecture.md` > UI for why.
- In game, `pog_selftest_main.run()` (or POG Control > Self-test) checks the mechanical parts by itself
  (`docs/selftest.md`); add a check there when a feature has something the game can report back.
- Greyson tests in game with a run sheet (`docs/.../RUN_SHEET.md`); results land in his user folder
  `settings/pog/` and `beamng.log`, which this project may read directly.
- Usage-efficient: at most 2-3 parallel subagents, cheaper models for routine pieces, search before reading
  whole files. Decide routine technical matters; ask Greyson about gameplay choices.

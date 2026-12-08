# Contributing

These rules keep the codebase consistent and reviewable. They apply to every change.

## Code

- **Namespace.** Every extension is named `pog_<area>_<name>` and lives at
  `mod/lua/<vm>/extensions/pog/<area>/<name>.lua`. No other globals.
- **Engine access is isolated.** Only adapter modules (and the M0 spike files in `devmod/`) call
  BeamNG APIs. Pure logic takes its inputs as arguments so it can be tested outside
  the game.
- **Never assume an engine API exists.** Guard calls with `pog_core_probe` or
  `pcall` and report what was found. A missing API is a logged finding, not a crash.
- **No magic numbers.** Tuning values are named constants at the top of a file now,
  and move to JSON config under `mod/settings/pog/` from M1.
- **Style.** 2-space indent, max 120 columns, `luacheck` clean. Public functions get a
  short comment saying what they do, their arguments and their return values.
- **Logging.** Use `log(level, "pog.<area>", message)`; levels `D`, `I`, `W`, `E`.

## Tests

- Every pure-logic module has a spec in `tests/spec/<name>_spec.lua`.
- Run `./tools/test.sh` before pushing; CI must be green to merge.
- In-game behavior is verified with run sheets (`docs/.../RUN_SHEET.md`) and the in-game self-test; the M0
  spikes stay runnable from the developer tools zip (`python3 tools/package.py --dev`).

## Branches and pull requests

- Branch from `main` as `m<N>/<topic>`, for example `m0/driver-spike`.
- One topic per pull request, with a description of what changed, how it was tested,
  and any in-game steps a reviewer must run.

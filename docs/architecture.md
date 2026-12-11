# Architecture (Milestone 1)

BeamNG supplies vehicles, physics and maps. Everything else is ours, written in Lua in two places:

- **GE (game engine) Lua**: `mod/lua/ge/extensions/pog/...`. All game logic lives here. A file at
  `pog/<area>/<name>.lua` loads as the global extension `pog_<area>_<name>`.
- **Vehicle Lua**: `mod/lua/vehicle/extensions/pog/...`, one VM per car. Only thin, fast code that must run
  next to the physics (the police driver controller). It is told what to do by GE.

## Layers

```
scripts/pog/modScript.lua         loads pog_core_main (the spikes are a separate zip: devmod/, pog_spike_runner)
pog_core_main                     entry point, on/off switch, subsystem lifecycle
  core: probe, log, events, config, scheduler, rng
  pog_adapter                     the ONLY file that calls the engine
  subsystems (started in order, stopped in reverse):
    pog_police_vanilla            vanilla police off while the mod is on, restored after
    pog_police_pool               hidden pre-spawned police cars; materialize / dematerialize
    pog_police_drivers            GE side of the police driver (pose feed + commands)
    pog_chase_main                patrol unit, perception, pursuit brain, radio (M2)
    pog_police_heli               police helicopter at heat 4: model, searchlight, sounds (docs/heli.md)
    pog_police_news               TV news helicopter at heat 5, atmosphere only (docs/heli.md)
                                  (both fly a pog_police_aircraft: model, lights, 3D rotor sound)
    pog_dragy_main                Dragy-style performance meter
    pog_weapons_main              bullet system test bench (R&D, idle until something fires)
    pog_selftest_main             one-button in-game self-test (docs/selftest.md; idle until started)
    pog_parts_main                POG slot in the vanilla parts editor (jbeam/io hook), applies the player's picks
    pog_ui_panel                  control panel state and actions for the UI apps
    pog_debug_overlay             3D markers over police cars, only when switched on
    pog_ui_devtools               settings browser, test-tool registry, live readout, perf recorder, marks
vehicle VM: pog_driver            steering / throttle / brake controller in each police car
vehicle VM: pog_ballistics        traces rounds through a car and applies damage (loaded on first hit)
lua/common/pog_lib/                   pure modules shared by both VMs: require("pog_lib/ballistics") etc.
UI apps (Vue): PogControl (hub: Home / Settings / Tools), PogDebug (live readout), PogCops (police tests),
  PogWeapons (bullet test bench), PogGun (player gun HUD), PogDragy (performance meter)
```

## Dev tools (`pog_ui_devtools`)

- **Test buttons** live in one registry: `pog_ui_devtools.register{ id, group, label, hint, run = function(arg)
  return ok, note end, on = function() return bool end, danger = true }`. Groups `cops` and `heli` show in POG Cops
  and POG Control > Tools; every group shows in Tools. Add a button there, not in an app's Vue file. `label` may be
  a function (for "Start / Stop" buttons). `run` returns `false, "why"` on failure; the apps show it.
- **Settings** need nothing extra: anything defined with `pog_core_config.define` appears in POG Control >
  Settings, grouped by the key's first part (`pog_lib/settings_view` maps it to a tab; add new prefixes to
  `ORDER`/`LABELS` there).
- **Live readout**: POG Debug shows `pog_lib/debug_digest` of each subsystem's `pogStatus()`. The PIT, race-driver,
  box and helicopter sections list their scalar fields as they are, so new status fields appear by themselves.
- **Perf recorder**: `debug.perfLog` (chase | always | off) writes a `[perf]` line to beamng.log every
  `debug.perfLogSeconds` and `settings/pog/perf.json` at the end; `pog_ui_devtools.mark()` (key binding "POG dev:
  mark this moment") writes `=== MARK n ===` with the same figures.

## Rules

1. **Only `pog_adapter` touches the engine.** Systems pass plain data (`{x, y, z}` tables, vehicle ids) and never
   hold engine objects. Every adapter call is guarded and returns `nil, err` (or `false, err`) instead of raising.
   Each call is marked `[verified]` (measured in M0) or `[unverified]` (checked by the M1 run sheet).
2. **No work in BeamNG's `onUpdate` except in `pog_core_main`.** Periodic work goes through
   `pog_core_scheduler.every(name, hz, fn, {owner, budgetMs})`, which spreads tasks across frames and records the
   cost of each one for the debug overlay. The rare write that must land after the game's own per-frame writes
   (an audio parameter core_sounds sets in its `onPreRender`) uses `scheduler.onRender(name, fn, {owner})`, run by
   `pog_core_main.onDrawDebug`, which the game calls right after every extension's `onPreRender`.
3. **Systems talk through `pog_core_events`** (`"<system>.<what happened>"`), not by reaching into each other's
   state. Direct calls are fine for queries and commands with a clear owner (for example `pool.materialize`).
4. **Settings are declared by their owner** with `pog_core_config.define(key, spec)` (type, default, limits,
   description). Only values that differ from the default are saved, to `settings/pog/config.json`.
5. **Everything a subsystem changes is undone in `pogStop`.** Turning the mod off must leave the game as vanilla.
6. **Pure logic is separate from engine glue** so it can be unit-tested with `luajit tests/run.lua`. Engine glue
   is tested against `tests/support/fake_engine.lua`, which models the M0 findings (raw vs visual heading,
   teleports of inactive cars not sticking, garbage first velocity after a teleport).

## Subsystem contract

All optional, called by `pog_core_main` with a context `ctx = {log, events, config, scheduler, adapter, rng,
seed, levelName, version}`:

| Function | When |
|---|---|
| `pogStart(ctx)` | the mod is turned on, or the game starts with it on |
| `pogLevelReady(ctx)` | a level is loaded and the mod is on (also right after `pogStart` if a level is loaded) |
| `pogLevelEnd(ctx)` | the level is unloading, or the mod is turning off inside a level |
| `pogStop(ctx)` | the mod is turned off or unloading |
| `pogStatus()` | plain table for `pog_core_main.status()` and the debug overlay |

The `pog` prefix keeps these from colliding with BeamNG hooks, which the engine calls on every extension by name.
A subsystem may still define real BeamNG hooks (for example `onVehicleDestroyed`), but must ignore them while
it is not started.

## Events (M1)

| Event | Payload |
|---|---|
| `pog.started`, `pog.stopped` | `{version}` / `{}` |
| `pog.levelReady`, `pog.levelEnd` | `{level}` |
| `config.changed` | `{key, value, old}` |
| `pool.ready` | `{size, built, failed}` |
| `pool.materialized` | `{slot, vehId, pos, dir, speed}` |
| `pool.dematerialized` | `{slot, vehId}` |
| `drivers.modeChanged` | `{vehId, mode}` |
| `drivers.aborted` | `{vehId, reason}` |
| `dragy.runFinished` | the timeslip (see `pog_dragy_meter`) |
| `chase.stateChanged` | `{from, to, why, callsign}` |
| `chase.radio` | `{speaker, text, priority, t, duration}` |
| `chase.outcome` | scorecard `{kind, reason, callsign, durationS, topSpeedMph, offenses, points, level, at}` |
| `heli.launched`, `heli.arrived`, `heli.megaphone`, `heli.left` | `{eta}` / `{}` / `{line, text}` / `{why}` |
| `news.arrived`, `news.left` | `{}` / `{why}` |
| `weapons.shot` | `{shotId, weapon, shooterId, pellets}` |
| `weapons.hit` | `{kind = world\|vehicle, vehId, weapon, material, result, crossings, effects, ms}` |

UI events from the chase (M2): `PogChase` (2 Hz state), `PogRadio` (each transmission), `PogChaseOutcome`.

## UI

Lua pushes state with `guihooks.trigger(name, data)` (adapter `uiTrigger`); Vue apps listen with
`bridge.events.on(name, fn)` and call back with `bridge.api.engineLua(code)`. M0 showed polls can go unanswered
(about 11 %), so apps rely on pushed events and only poll as a fallback.

Form controls in the game's UI (the off-screen browser) need care; each app has the same `makeFields` helper:
- No native `<select>`: its list is an OS popup the game never draws, so it never opens. Use `fields.dropdown`
  (a button plus rows drawn by the app).
- A text or number box only gets keystrokes after the engine's `setCEFTyping(true)` (adapter `setTyping`), and
  must hand them back with `setCEFTyping(false)` on blur; the game sends `CEFTypingLostFocus` when it takes the
  keyboard back. Use `fields.box`, which also keeps the typed text while the app re-renders from live events
  (Vue writes the `value` prop back on every render) and commits on Enter or blur (Escape reverts).
- Sliders keep the dragged value in app state for the same reason (PogControl `st.slide`).

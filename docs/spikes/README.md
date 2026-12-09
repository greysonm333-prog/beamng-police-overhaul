# Milestone 0: technical spikes

A spike is a small probe that runs inside BeamNG and answers one question: does an
engine API we plan to depend on actually work in v0.40, and how well? Each spike
writes a JSON result file. Those files decide how the rest of the design is built.

## Running spikes

For a full session, follow the [run sheet](RUN_SHEET.md). The steps below explain the basics.

1. Install the mod zip (see the main README) **and the developer tools zip** next to it:
   `python3 tools/package.py --dev` writes `dist/pog_dev_<version>.zip`. The spikes moved out of the mod
   itself (`devmod/` in the repo) so they no longer ship or load with it. Remove the zip again afterwards.
2. Start BeamNG, choose **Freeroam**, load **West Coast USA**, and pick any car.
3. Open the Lua console with the `~` key. In the console's drop-down, make sure the
   context is **GE** (game engine), not a vehicle.
4. Type a command and press Enter:

   ```lua
   pog_spike_runner.list()        -- shows every spike
   pog_spike_runner.run("world")  -- runs one spike
   pog_spike_runner.runAll()      -- runs all of them, one after another
   ```

5. Watch the console. Each spike ends with a line like
   `spike 'world' done: 12 passed, 1 failed, 8.4 s. Result: settings/pog/spike_results/world.json`.
6. Send back the files in `<user folder>/settings/pog/spike_results/` and the game log
   `<user folder>/beamng.log`.

Some spikes need specific conditions (daylight, a straight road, traffic off). Their
own pages below say so.

## Spikes

| Spike | Question it answers | Instructions |
| --- | --- | --- |
| `world` | Can we read the road graph and afford line-of-sight raycasts at 10 Hz? | [world.md](world.md) |
| `ui` | Can a Vue HUD app receive data from Lua and send commands back? | [ui.md](ui.md) |
| `props` | Can we spawn, place, arm and retract spike strips from Lua? | [props.md](props.md) |
| `spawn` | Can we spawn police out of view without hitches, and switch off vanilla police? | [spawn.md](spawn.md) |
| `driver` | Can we steer a police car precisely enough for PIT and boxing? | [driver.md](driver.md) |
| `paint` | Can the livery engine bake bullet holes into car paint, on police cars too, fast enough? | [paint.md](paint.md) |

## Writing a spike

A spike is a GE extension at `mod/lua/ge/extensions/pog/spike/<name>.lua`:

```lua
local M = {}

M.spikeInfo = {
  description = "One line saying what this spike answers",
  timeout = 60, -- seconds before the runner gives up
}

function M.runSpike(ctx)
  ctx.check("road graph available", map ~= nil)
  ctx.after(2, function()
    ctx.record("nodes", 1234)
    ctx.finish()
  end)
end

return M
```

The full `ctx` API is documented at the top of
[`session.lua`](../../mod/lua/ge/extensions/pog/spike/session.lua). Rules:

- Use `pog_core_probe` to check an API exists before calling it, and record what you
  found with `ctx.check` or `ctx.record`.
- Clean up everything you spawn or change in a `ctx.onFinish` hook, so a failed spike
  leaves the game as it found it.
- Never block: long work is split across `ctx.after`, `ctx.every` or `ctx.onFrame`.

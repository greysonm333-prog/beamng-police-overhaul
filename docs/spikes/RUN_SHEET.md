# Milestone 0 run sheet

One session of about 30 minutes runs every spike in the order below. Each step links
to that spike's page for details. You do not need to rename result files: every run
saves `<name>.json` (latest run) **and** a timestamped copy such as
`spawn_20261207-031500.json`, so nothing is overwritten.

## Before you start

1. Download `pog_0.0.1.zip` from the pull request's CI run (**Checks > CI > Artifacts**),
   or build it with `python3 tools/package.py`.
2. In the BeamNG launcher choose **Manage User Folder > Open in Explorer**, then copy the
   zip into the `mods` folder there. Start the game.
3. Choose **Freeroam**, load **West Coast USA**, pick an ordinary car (not a police car),
   and leave **traffic off**.
4. Open the Lua console with `~`, set the drop-down to **GE**, and type
   `pog_spike_runner.list()`. You should see five spikes listed. If you see an error
   instead, stop and send `beamng.log`: the mod did not load.

## Runs

| # | Spike | Where you are | Command | Time | Details |
| --- | --- | --- | --- | --- | --- |
| 1 | HUD app | Anywhere, after adding both POG Dragy Probe apps to your HUD; drive around during the run | `pog_spike_runner.run("ui")` | 1 min | [ui.md](ui.md) |
| 2 | World | Stopped on a straight downtown street, chase camera | `pog_spike_runner.run("world")` | 20 s | [world.md](world.md) |
| 3 | Spawn, traffic off | Stopped on a town street among buildings, hands off | `pog_spike_runner.run("spawn", {traffic = false})` | 2 min | [spawn.md](spawn.md) |
| 4 | Spawn, traffic on | Same place; turn traffic on first and wait for cars | `pog_spike_runner.run("spawn", {traffic = true})` | 2 min | [spawn.md](spawn.md) |
| 5 | Spike strips | Traffic **off** again; stopped in the right lane of a long straight road (120 m clear ahead) | `pog_spike_runner.run("props")` | 5-7 min | [props.md](props.md) |
| 6 | Spike strips, drive-over | Same place | `pog_spike_runner.run("props", {driveOver = true})` | 2 min | [props.md](props.md) |
| 7 | Driver, our controller | Parked a few hundred metres from any big road, traffic off, hands off | `pog_spike_runner.run("driver")` | 1 min | [driver.md](driver.md) |
| 8 | Driver, vanilla AI | Same place | `pog_spike_runner.run("driver", {mode = "ai"})` | 1 min | [driver.md](driver.md) |
| 9 | Driver, PIT nudge (deliberate contact) | Same place | `pog_spike_runner.run("driver", {pitNudge = true})` | 1 min | [driver.md](driver.md) |

Wait for the console line `spike '<name>' done: ...` before starting the next run.
`pog_spike_runner.abort()` stops a run at any time; cleanup still happens.

## What to send back

- Everything in `<user folder>/settings/pog/spike_results/`.
- `<user folder>/beamng.log`.
- A screenshot of the two probe apps during run 1, and, if you can, a short video of
  runs 7 and 9.
- Anything that looked wrong, with the run number.

The safest way is to zip the `spike_results` folder with the log and drop it in the
project thread.

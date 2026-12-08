# Milestone 1 run sheet

About 30 minutes. Nothing to send back: when you're done, say so in the thread and the results are read
straight from your BeamNG user folder (`settings/pog/` and `beamng.log`).

## Before you start

1. Get `pog_0.1.0.zip` from the pull request (**Checks > CI > Artifacts**), or build it with
   `python3 tools/package.py`.
2. In your user folder's `mods` folder, **delete `pog_0.0.1.zip`** and copy in `pog_0.1.0.zip`.
3. Start the game. Choose **Freeroam > West Coast USA** with an ordinary car (not a police car).
   Loading takes 3-5 s longer than usual: that is the hidden police pool being built.
4. Open the UI apps menu (**Add app**) and add **POG Control**, **POG Dragy** and **POG Debug**.
5. In POG Control, check that it shows version 0.1.0, **On**, the level, and "6 parked".

## Runs

| # | What | How | Time |
|---|---|---|---|
| 1 | Status check | GE console (`~`, drop-down **GE**): `pog_core_main.dumpStatus()` | 10 s |
| 2 | Debug overlay | POG Control: turn **Debug overlay** on. POG Debug fills with frame time, tasks and pool counts | 30 s |
| 3 | Vanilla police off | Turn **traffic on** from the pause menu and drive around for a minute. You should see **no police cars** in traffic, and speeding past traffic should start no vanilla chase. Then run `pog_core_main.dumpStatus()` again | 2 min |
| 4 | Performance and placement | Traffic **off**. Stop on a town street with roads around you, hands off. Run `pog_spike_runner.run("perf")` (needs the developer tools zip `pog_dev_<version>.zip` in the mods folder since the spikes left the mod) and wait for `spike 'perf' done`. Police cars appear one by one up to 8 and drive off on their own | 2 min |
| 5 | Police driver | Long straight road, traffic off. Follow the commands below | 5 min |
| 6 | Dragy | Follow the Dragy steps below | 10 min |
| 7 | On/off switch | POG Control: switch the mod **Off**. Our police cars disappear and vanilla police switch back on (police cars in traffic return the next time traffic is spawned). Switch it **On** again: the pool rebuilds (a short freeze). Then `pog_core_main.dumpStatus()` | 1 min |

### Run 5: police driver

Stop on a straight road first (the car appears 25 m straight behind you). Paste these lines into the GE console
one at a time; the first line reads where you are now, so paste all of it again every time you want a new car:

```lua
p = pog_adapter.playerVehicleId(); pos = pog_adapter.position(p); d = pog_adapter.direction(p); pog_police_pool.materialize({x = pos.x - d.x * 25, y = pos.y - d.y * 25, z = pos.z}, d, 0)
cop = pog_police_pool.pogStatus().slots[1].vehId
pog_police_drivers.command(cop, {mode = "follow", targetId = p, gap = 12})
```

Drive at 30-50 mph for a minute, with a few gentle curves. With the overlay on, the label over the police car
shows its gap and side errors. Then try each of these for about 30 s:

```lua
pog_police_drivers.command(cop, {mode = "holdBeside", targetId = p, side = "left"})
pog_police_drivers.command(cop, {mode = "matchSpeed", targetId = p})
pog_police_drivers.command(cop, {mode = "stop"})
pog_police_drivers.command(cop, {mode = "aiTraffic"})
pog_core_main.dumpStatus()
```

If a police car ever drives badly or gets stuck, run `pog_police_drivers.command(cop, {mode = "stop"})` and then
`pog_core_main.dumpStatus()` straight away. To put it back in the hidden pool, run
`pog_police_pool.dematerialize(cop)`; the `materialize` and `follow` lines above bring it back.

### Run 6: Dragy

1. Stand still on flat road, launch hard, and hold it past 100 mph. Watch the meter go READY, then RUN. After the
   run, a timeslip pops up (0-60, 0-100 km/h, 60-100 if reached, trap speeds in mph first). It closes on its own
   after a few seconds, or when you click it.
2. Do a second run. Only a faster run gets a PB badge.
3. Do a quarter-mile run, a rolling 60-100 mph run, and a hard 60-0 stop.
4. Do one run uphill. It should show a slope flag and never count as a PB.
5. Change a part or a tuning value on the car (or switch cars). Its bests are kept separately. Switch back and
   the old bests return.
6. POG Control: switch the Dragy unit to km/h. The meter swaps the big and small numbers.

## Good to know

- `pog_spike_runner.abort()` stops the perf run; cleanup still happens.
- Runs leave files in `settings/pog/` (`status.json`, `spike_results/perf*.json`, `dragy/history.json`) and in
  `beamng.log` (lines tagged `pog.`).

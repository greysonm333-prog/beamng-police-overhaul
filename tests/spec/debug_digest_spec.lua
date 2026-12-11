local D = require("pog_lib/debug_digest")

local function chase()
  return {
    running = true, state = "pursuit", level = 4, points = 12.345, seen = true, picture = "fresh",
    force = { name = "drawn" }, armedSuspect = false, callsign = "Adam-12", driverMode = "race",
    unitVehId = 11, wrecks = 1, offenses = { "stolen" },
    backupUnits = { { vehId = 12, callsign = "Adam-14", driverMode = "aiFollow", tactic = "box" },
      { vehId = 13, callsign = "Adam-15", leaving = true } },
    roles = { { vehId = 11, callsign = "Adam-12", role = "primary" }, { vehId = 12, role = "secondary" },
      { vehId = 99, role = "post" } },
    history = { { from = "patrol", to = "stop" }, { from = "stop", to = "pursuit", why = "fled" } },
    radio = { { speaker = "Adam-12", text = "in pursuit" } },
    pit = { allowed = false, why = "too fast", maxSpeed = 40.123, nested = { x = 1 } },
    framePerf = { fps = 41.26, slowFrames = 3 },
    race = { on = true }, contain = { active = false },
    prediction = { interceptNode = "n1", interceptReachable = true },
  }
end

describe("debug digest", function()
  it("flattens scalar fields, sorted and rounded", function()
    local f = D.flat({ b = 1.23456, a = "x", c = { 1 }, d = 0 / 0 })
    expect(f).toEqual({ { k = "a", v = "x" }, { k = "b", v = 1.23 } })
    expect(D.flat(nil)).toBeNil()
    expect(D.flat({})).toBeNil()
  end)

  it("digests the chase, its units with poses, and the flat sections", function()
    local d = D.build({ running = true, chase = chase(), units = { [11] = { dist = 25, mph = 61 } } })
    expect(d.chase.state).toBe("pursuit")
    expect(d.chase.force).toBe("drawn")
    local c = chase()
    c.force = { shots = 2, force = { name = "free", level = 3 } } -- the shape pogStatus really has
    expect(D.build({ chase = c }).chase.force).toBe("free")
    expect(d.chase.points).toBe(12.3)
    expect(d.chase.history[2]).toBe("stop -> pursuit (fled)")
    expect(d.chase.radio[1]).toBe("Adam-12: in pursuit")
    expect(d.chase.intercept).toBe("reachable")
    expect(d.framePerf).toEqual({ { k = "fps", v = 41.26 }, { k = "slowFrames", v = 3 } })
    expect(#d.units).toBe(2)
    expect(d.units[1].role).toBe("primary")
    expect(d.units[1].dist).toBe(25)
    expect(d.units[1].lead).toBe(true)
    expect(d.units[2].tactic).toBe("box")
    expect(d.units[2].role).toBe("secondary")
    expect(d.pit).toEqual({ { k = "allowed", v = false }, { k = "maxSpeed", v = 40.12 },
      { k = "why", v = "too fast" } })
  end)

  it("lists only warnings and errors, newest last, and the top tasks", function()
    local log = {}
    for i = 1, 12 do log[i] = { level = i % 2 == 0 and "warn" or "info", tag = "t", message = "m" .. i } end
    local tasks = {}
    for i = 1, 10 do tasks[i] = { name = "task" .. i, avgMs = 1 / i, maxMs = 2 } end
    local d = D.build({ log = log, tasks = tasks })
    expect(#d.log).toBe(6)
    expect(d.log[6].message).toBe("m12")
    expect(#d.tasks).toBe(D.MAX_TASKS)
    expect(d.tasks[3].avgMs).toBe(0.333)
  end)

  it("digests perf and bullets, and is empty-safe", function()
    local d = D.build({ perf = { latest = { fps = 59.6, luaMB = 300.04 }, recording = true, samples = 4,
      trend = { durationS = 90, fpsStart = 70, fpsNow = 50, luaMBPerMin = 3.33 }, suspects = { "x" } },
      weapons = { running = true, inFlight = 2, holes = { worldHoles = 5 }, stats = { shots = 9 } } })
    expect(d.perf.fps).toBe(60)
    expect(d.perf.trend.minutes).toBe(1.5)
    expect(d.weapons.holes).toBe(5)
    expect(d.weapons.shots).toBe(9)
    local empty = D.build(nil)
    expect(empty.chase).toBeNil()
    expect(empty.units).toEqual({})
    expect(empty.running).toBe(false)
  end)
end)

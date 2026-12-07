local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, overlay, ctx, car, target
before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  core.config.defineAll(load("lua/ge/extensions/pog/core/main.lua").SETTINGS)
  overlay = load("lua/ge/extensions/pog/debug/overlay.lua")
  car = engine.addVehicle({ pos = { x = 5, y = 5, z = 0 } })
  target = engine.addVehicle({ pos = { x = 15, y = 5, z = 0 } })
  _G.pog_police_pool = { pogStatus = function()
    return { wanted = 2, counts = { parked = 1, active = 1 }, worstPlacementErrorM = 0.2, slots = {
      { slot = 1, vehId = car, state = "active", model = "fullsize" },
      { slot = 2, vehId = 999, state = "parked", model = "fullsize" },
    } }
  end }
  _G.pog_police_drivers = { pogStatus = function()
    return { units = { [car] = { mode = "follow", targetId = target, gapError = 0.12, lateralError = -0.03 } } }
  end }
  ctx = Fake.context(core)
end)

local function frames(n)
  for _ = 1, n do core.scheduler.update(1 / 60) end
end

describe("debug overlay", function()
  it("schedules nothing while off", function()
    overlay.pogStart(ctx)
    frames(10)
    expect(#engine.draws).toBe(0)
    expect(core.scheduler.count()).toBe(0)
  end)

  it("draws a marker, label and target line for each car in the world", function()
    overlay.pogStart(ctx)
    core.config.set("debug.overlay", true)
    frames(1)
    local kinds = {}
    for _, d in ipairs(engine.draws) do kinds[d[1]] = (kinds[d[1]] or 0) + 1 end
    expect(kinds).toEqual({ sphere = 1, text = 1, line = 1 })
    expect(engine.draws[2][3]).toContain("follow gap +0.12")
  end)

  it("pushes the panel and says when it is switched off", function()
    overlay.pogStart(ctx)
    core.config.set("debug.overlay", true)
    frames(2)
    local last
    for _, e in ipairs(engine.uiEvents) do if e.name == "PogDebug" then last = e.data end end
    expect(last.pool.worstPlacementErrorM).toBe(0.2)
    expect(last.frame.avgMs > 0).toBe(true)
    core.config.set("debug.overlay", false)
    expect(engine.uiEvents[#engine.uiEvents].data.off).toBe(true)
    expect(core.scheduler.count()).toBe(0)
  end)

  it("cleans up on stop", function()
    overlay.pogStart(ctx)
    core.config.set("debug.overlay", true)
    overlay.pogStop(ctx)
    expect(core.scheduler.count()).toBe(0)
    expect(core.events.count("config.changed")).toBe(0)
  end)
end)

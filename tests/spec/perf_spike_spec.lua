local Fake = require("fake_engine")
local load = require("modfile")
local Session = load("lua/ge/extensions/pog/spike/session.lua")

local engine, core, pool, spike

local function setup(poolSize)
  Fake.uninstall()
  local nodes = {}
  for i = 0, 20 do
    nodes["n" .. i] = { pos = { x = i * 30, y = 0, z = 0 }, links = { ["n" .. (i + 1)] = {}, ["n" .. (i - 1)] = {} } }
  end
  engine = Fake.install({ roadNodes = nodes })
  core = Fake.loadCore()
  _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
  pool = load("lua/ge/extensions/pog/police/pool.lua")
  _G.pog_police_pool = pool
  pool.onExtensionLoaded()
  core.config.set("pool.size", poolSize)
  _G.pog_core_main = { isRunning = function() return true end }
  _G.pog_spike_spawn_stats = load("lua/ge/extensions/pog/spike/spawn/stats.lua")
  _G.pog_spike_perf_analysis = load("lua/ge/extensions/pog/spike/perf/analysis.lua")
  engine.playerId = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
  local ctx = Fake.context(core)
  pool.pogStart(ctx)
  pool.pogLevelReady(ctx)
  spike = load("lua/ge/extensions/pog/spike/perf.lua")
end

local function run(params)
  local s = Session.new("perf", spike, { params = params })
  s:start()
  local t = 0
  while not s.finished and t < 300 do
    -- Frame time grows with active police cars: 8 ms + 1 ms per car.
    local active = pool.counts().active or 0
    local dt = (8 + active) / 1000
    core.scheduler.update(dt)
    s:step(dt)
    t = t + dt
  end
  return s.result
end

describe("perf spike (fake engine)", function()
  it("grows the pool, measures 0..N cars, recommends a cap and restores the pool size", function()
    setup(2)
    local r = run({ maxCars = 4, settleS = 0.2, measureS = 0.5, budgetMs = 3 })
    expect(r.status).toBe("done")
    expect(#r.records.samples).toBe(5)
    expect(r.records.analysis.costPerCarMs).toBeNear(1, 0.15)
    expect(r.records.analysis.recommendedCap).toBe(3)
    expect(core.config.get("pool.size")).toBe(2)
    expect(pool.counts().active or 0).toBe(0)
    for _, c in ipairs(r.checks) do
      expect(c.ok and true or c.name).toBe(true)
    end
  end)

  it("refuses to run while the mod is off", function()
    setup(2)
    _G.pog_core_main = { isRunning = function() return false end }
    local r = run({})
    expect(r.status).toBe("error")
  end)
end)

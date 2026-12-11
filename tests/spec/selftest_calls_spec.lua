-- pog_selftest_calls: every adapter call marked unverified has a probe; the probes judge what the (fake) game
-- answers; the self-test's "engine calls only" run writes the report and its rows.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, calls, ctx, player, target

local function v(x, y, z) return { x = x, y = y, z = z } end

--- Adapter functions marked unverified: a marker line inside a function belongs to it, one outside to the next
-- function declared after it (the doc comment above it). The file's header (first lines) is skipped.
local HEADER_LINES = 20
local function unverifiedFunctions()
  local lines = {}
  for l in io.lines("mod/lua/ge/extensions/pog/adapter.lua") do lines[#lines + 1] = l end
  local owner, funcs, inside = {}, {}, nil
  for i, l in ipairs(lines) do
    local name = l:match("^function M%.([%w_]+)")
    if name then
      inside = name
      funcs[#funcs + 1] = { name = name, line = i }
    end
    owner[i] = inside
    if l:match("^end") then inside = nil end
  end
  local set, list = {}, {}
  for i, l in ipairs(lines) do
    if i > HEADER_LINES and l:lower():find("unverified", 1, true) then
      local who = owner[i]
      if not who then
        for _, f in ipairs(funcs) do
          if f.line > i then who = f.name break end
        end
      end
      if who and not set[who] then
        set[who] = true
        list[#list + 1] = who
      end
    end
  end
  return list
end

-- A car's VM for queued chunks: electrics and obj:queueGameEngineLua (runs the answer in GE right away).
local function carEnv(id)
  local env = setmetatable({}, { __index = _G })
  env.electrics = { values = { lightbar = 0 } }
  function env.electrics.set_lightbar_signal(n) env.electrics.values.lightbar = n end
  env.electrics.values.gearIndex = 2
  env.input = { throttle = 0.25, brake = 0, steering = -0.1 }
  env.obj = { queueGameEngineLua = function(_, chunk) assert(loadstring(chunk))() end,
    getID = function() return id end }
  return env
end

local envs = {}
local function runCarLua()
  for id, chunks in pairs(engine.lua) do
    engine.lua[id] = {}
    envs[id] = envs[id] or carEnv(id)
    for _, chunk in ipairs(chunks) do
      local fn = assert(loadstring(chunk))
      setfenv(fn, envs[id])
      fn()
    end
  end
end

local function finish(run)
  local t = 0
  for _ = 1, 400 do
    runCarLua()
    if calls.step(run, t) then return true end
    t = t + 0.05
  end
  return false
end

local function byFn(run)
  local out = {}
  for _, r in ipairs(calls.results(run)) do out[r.fn] = r end
  return out
end

-- A fake game that answers every probed call the way the real one should.
local function completeGame()
  engine.night = false
  engine.camera.name = "orbit"
  engine.gameSettings.enableSeatOccupants = true
  _G.core_camera.getRight = function() return v(1, 0, 0) end
  _G.core_camera.getUp = function() return v(0, 0, 1) end
  _G.gameplay_walk = { isWalking = function() return false end }
  _G.map.objects = { [player] = { damage = 0 } }
  local car = engine.vehicle(player)
  car.obj.color = v(0.2, 0.3, 0.4)
  car.obj.getDirectionVectorUp = function() return v(0, 0, 1) end
  car.nodes = { [0] = v(1, 0, 0.5), [1] = v(-1, 0, 0.5), [2] = v(0, 0.8, 0.5), [7] = v(0, 0, 0.4) }
  car.vdataNodes = { { name = "ref", cid = 7 } }
  car.dyn.licenseDesign = "vehicles/common/licenseplates/default/licensePlate-default.json"
  engine.vehicle(target).dyn.licenseDesign = "vehicles/common/licenseplates/default/licensePlate-default.json"
  _G.pog_police_heli = nil
end

describe("selftest calls: coverage", function()
  it("finds the unverified functions of the adapter", function()
    local list = unverifiedFunctions()
    expect(#list >= 50).toBeTruthy()
    expect(list).toContain("isWalking")
    expect(list).toContain("spawnWalker")
  end)

  it("has a probe (or a stated reason) for every adapter function marked unverified", function()
    calls = load("lua/ge/extensions/pog/selftest/calls.lua")
    local covered, missing = calls.covered(), {}
    for _, fn in ipairs(unverifiedFunctions()) do
      if not covered[fn] and not calls.NOT_PROBED[fn] then missing[#missing + 1] = fn end
    end
    expect(table.concat(missing, ", ")).toBe("")
  end)

  it("only names functions the adapter has", function()
    calls = load("lua/ge/extensions/pog/selftest/calls.lua")
    local adapter = load("lua/ge/extensions/pog/adapter.lua")
    local unknown = {}
    for fn in pairs(calls.covered()) do
      if type(adapter[fn]) ~= "function" then unknown[#unknown + 1] = fn end
    end
    expect(table.concat(unknown, ", ")).toBe("")
  end)
end)

describe("selftest calls: probes", function()
  before_each(function()
    Fake.uninstall()
    engine = Fake.install()
    core = Fake.loadCore()
    calls = load("lua/ge/extensions/pog/selftest/calls.lua")
    _G.pog_selftest_calls = calls
    envs = {}
    player = engine.addVehicle({ pos = v(0, 0, 0), dir = v(1, 0, 0) })
    engine.playerId = player
    target = engine.addVehicle({ pos = v(0, 9, 0), dir = v(1, 0, 0) })
    _G.pog_police_heli = nil
  end)

  it("passes or runs every call on a game that answers them all", function()
    completeGame()
    local run = calls.newRun({ playerId = player, targetId = target, heliProbe = { materials = true } })
    expect(finish(run)).toBe(true)
    local bad = {}
    for _, r in ipairs(calls.results(run)) do
      if r.status == calls.FAIL then bad[#bad + 1] = r.fn .. ": " .. tostring(r.detail) end
    end
    expect(table.concat(bad, "; ")).toBe("")
    local r = byFn(run)
    expect(r.isWalking.status).toBe(calls.PASS)
    expect(r.vehicleNodeCid.detail).toContain("node \"ref\" = cid 7")
    expect(r.lightbarOff.status).toBe(calls.PASS)
    expect(r.lightbarOff.detail).toContain("level 1")
    expect(r.requestDriverInputs.status).toBe(calls.PASS)
    expect(r.requestDriverInputs.detail).toContain("throttle 0.25, brake 0.00, steering -0.10, gear 2")
    expect(r.writeJson.status).toBe(calls.PASS)
    expect(r.teleport.status).toBe(calls.PASS)
    expect(r.resetVehicle.status).toBe(calls.RAN) -- the fake car spawned where it stands
    expect(r.setPlateText.status).toBe(calls.PASS)
    expect(r.loadMaterials.status).toBe(calls.RAN)
    expect(r.cursor.status).toBe(calls.SKIP) -- no pointer in a test
    expect(r.vehicleDamage.detail).toContain("crash damage score 0")
    -- every probed function has a result
    local n = 0
    for _ in pairs(calls.covered()) do n = n + 1 end
    expect(#calls.results(run)).toBe(n)
  end)

  it("leaves nothing behind: props, emitters, views, figures, the walker and the light bar", function()
    completeGame()
    local before = engine.count()
    local run = calls.newRun({ playerId = player, targetId = target, heliProbe = { materials = true } })
    finish(run)
    expect(engine.count()).toBe(before)
    expect(core.adapter.emitterCount()).toBe(0)
    expect(core.adapter.renderViewActive(calls.VIEW_NAME)).toBe(false)
    expect(envs[target].electrics.values.lightbar).toBe(0)
    expect(engine.vehicle(player).meshAlpha[""]).toBe(1)
  end)

  it("fails a call the game does not have, and says which", function()
    completeGame()
    _G.gameplay_walk = nil
    _G.core_camera.getRight = nil
    local run = calls.newRun({ playerId = player, targetId = target })
    finish(run)
    local r = byFn(run)
    expect(r.isWalking.status).toBe(calls.FAIL)
    expect(r.isWalking.detail).toContain("gameplay_walk.isWalking is missing")
    expect(r.cameraBasis.status).toBe(calls.FAIL)
    expect(r.cameraBasis.detail).toContain("fallback")
  end)

  it("fails a readback that does not match", function()
    completeGame()
    engine.camera.name = "driver"
    engine.camera.inside = false -- first person, but the game says the camera is outside
    local run = calls.newRun({ playerId = player, targetId = target })
    finish(run)
    local r = byFn(run)
    expect(r.cameraInside.status).toBe(calls.FAIL)
    expect(r.cameraInside.detail).toContain("inside = false with the driver camera")
    expect(r.firstPersonView.status).toBe(calls.PASS) -- decided by the camera name
  end)

  it("records a probe that raises as a failure of its calls and goes on", function()
    completeGame()
    local real = core.adapter.liveBox
    core.adapter.liveBox = function() error("boom") end
    local run = calls.newRun({ playerId = player, targetId = target })
    finish(run)
    core.adapter.liveBox = real
    local r = byFn(run)
    expect(r.liveBox.status).toBe(calls.FAIL)
    expect(r.liveBox.detail).toContain("probe raised")
    expect(r.objectBox.status).toBe(calls.FAIL) -- same probe
    expect(r.spawnWalker.status).toBe(calls.PASS) -- later probes still ran
  end)

  it("skips the borrowed-car probes without a borrowed car, and says why", function()
    completeGame()
    local run = calls.newRun({ playerId = player })
    finish(run)
    local r = byFn(run)
    for _, fn in ipairs({ "teleport", "resetVehicle", "lightbarOff", "setSeatFigure", "setPlateText" }) do
      expect(r[fn].status).toBe(calls.SKIP)
      expect(r[fn].detail).toContain("police pool car")
    end
    expect(r.vehicleIds.status).toBe(calls.PASS)
  end)

  it("moves and repairs only the borrowed car, never the player's", function()
    completeGame()
    local at = engine.vehicle(player).pos
    local run = calls.newRun({ playerId = player, targetId = target })
    finish(run)
    expect(engine.vehicle(player).resets).toBe(0)
    expect(engine.vehicle(player).pos).toEqual(at)
    expect(engine.vehicle(target).resets).toBe(1)
  end)

  it("runs the borrowed-car probes one at a time", function()
    completeGame()
    local run = calls.newRun({ playerId = player, targetId = target })
    local t, overlap = 0, false
    for _ = 1, 400 do
      runCarLua()
      local pendingTarget = 0
      for _, l in ipairs(run.later) do
        if l.p and l.p.needs == "target" then pendingTarget = pendingTarget + 1 end
      end
      if pendingTarget > 1 then overlap = true end
      if calls.step(run, t) then break end
      t = t + 0.05
    end
    expect(overlap).toBe(false)
  end)

  it("makes a summary row and one row per failure for the self-test report", function()
    completeGame()
    _G.gameplay_walk = nil
    local checks = load("lua/ge/extensions/pog/selftest/checks.lua")
    local run = calls.newRun({ playerId = player, targetId = target })
    finish(run)
    local rows = calls.checkRows(run, checks)
    expect(rows[1].id).toBe("engine.unverified")
    expect(rows[1].status).toBe(checks.FAIL)
    expect(rows[1].detail).toContain("1 failed")
    expect(rows[1].detail).toContain(calls.REPORT_FILE)
    expect(rows[2].id).toBe("engine.isWalking")
    expect(#rows).toBe(2)
    local report = calls.report(run, { version = "t" })
    expect(report.counts.fail).toBe(1)
    expect(#report.results).toBe(report.counts.total)
    expect(report.legend.ran ~= nil).toBeTruthy()
  end)
end)

describe("selftest calls: in the self-test", function()
  local selftest, checks

  before_each(function()
    Fake.uninstall()
    engine = Fake.install()
    core = Fake.loadCore()
    calls = load("lua/ge/extensions/pog/selftest/calls.lua")
    _G.pog_selftest_calls = calls
    checks = load("lua/ge/extensions/pog/selftest/checks.lua")
    _G.pog_selftest_checks = checks
    _G.pog_weapons_main, _G.pog_weapons_gun, _G.pog_police_pool, _G.pog_core_main = nil, nil, nil, nil
    _G.pog_police_heli, _G.pog_selftest_carcheck = nil, nil
    selftest = load("lua/ge/extensions/pog/selftest/main.lua")
    _G.pog_selftest_main = selftest
    selftest.onExtensionLoaded()
    ctx = Fake.context(core, 3)
    ctx.version = "test"
    envs = {}
    player = engine.addVehicle({ pos = v(0, 0, 0), dir = v(1, 0, 0) })
    engine.playerId = player
    target = engine.addVehicle({ pos = v(0, 9, 0), dir = v(1, 0, 0) })
    completeGame()
    selftest.pogStart(ctx)
  end)

  local function runToEnd()
    for _ = 1, 60 * 60 do
      runCarLua()
      core.scheduler.update(1 / 60)
      if not selftest.pogStatus().running then return true end
    end
    return false
  end

  it("runs only the mod check and the engine calls with only = \"calls\", and writes engine_calls.json", function()
    expect(selftest.run({ only = "calls" })).toBe(true)
    expect(runToEnd()).toBe(true)
    local report = selftest.lastReport()
    local ids = {}
    for _, r in ipairs(report.results) do ids[r.id] = r end
    expect(ids["engine.unverified"] ~= nil).toBeTruthy()
    expect(ids.door).toBeNil() -- no shooting
    expect(report.only).toBe("calls")
    local file = engine.files[calls.REPORT_FILE]
    expect(file ~= nil).toBeTruthy()
    expect(file.counts.total > 50).toBeTruthy()
    expect(report.calls.total).toBe(file.counts.total)
  end)

  it("adds the last car check as a row", function()
    _G.pog_selftest_carcheck = { lastSummary = function()
      return { line = "5 of 5 cars measured; tier order as intended", ok = true, measured = 5, cars = 5 }
    end, pogStatus = function() return { running = false } end }
    selftest.run({ only = "calls" })
    runToEnd()
    local row
    for _, r in ipairs(selftest.lastReport().results) do if r.id == "police.carCheck" then row = r end end
    expect(row.status).toBe(checks.PASS)
    expect(row.detail).toContain("tier order as intended")
    _G.pog_selftest_carcheck = nil
  end)

  it("will not start while the car check runs", function()
    _G.pog_selftest_carcheck = { pogStatus = function() return { running = true } end, lastSummary = function() end }
    local ok, why = selftest.run()
    expect(ok).toBe(false)
    expect(why).toContain("car check")
    _G.pog_selftest_carcheck = nil
  end)
end)

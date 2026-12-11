-- pog_selftest_main end to end: real scheduler, events, adapter and bullet system on the fake engine,
-- with a stand-in for the target car's VM (pog_ballistics) that answers like a car would.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, weapons, selftest, checks, ctx, player, car

local DT = 1 / 60
local PSI = 6894.757
local RIFLE_MASS_BELOW = 0.005 -- kg; the 5.56 round (4 g) against the 9 mm (8 g)

local function v(x, y, z) return { x = x, y = y, z = z } end

--- The stand-in car. `opts` switch single behaviours for a test:
--   silent = never answers; noLeak = the tyre keeps its pressure; errors = Lua errors raised by a hit.
local function newCar(id, opts)
  opts = opts or {}
  local c = { id = id, glassHits = 0, brokenBeams = 0, gauge = 30 * PSI, errors = 0, plans = 0, states = 0,
    hits = {} }
  local function ray(z) return v(0, -5, z), v(0, -9, z) end
  function c.selfTestPlan(reqId)
    c.plans = c.plans + 1
    if opts.silent then return end
    local targets = {}
    local function add(tid, weapon, z, extra)
      local t = { id = tid, weapon = weapon, found = z ~= nil, tries = 1 }
      if z then t.from, t.to = ray(z) else t.reason = "this car has no " .. tid .. " in its hit model" end
      for k, val in pairs(extra or {}) do t[k] = val end
      targets[#targets + 1] = t
    end
    add("door", "pistol", 0.5)
    add("sideGlass", "pistol", 1.1, { pane = "doorglass_FR_break", breakGroup = "doorglass_FR" })
    add("windshield", "pistol", nil)
    add("tire", "pistol", 0.3, { wheelId = 0 })
    add("light", "pistol", nil)
    add("radiator", "rifle", nil)
    add("fuelTank", "rifle", nil)
    add("engine", "rifle", nil)
    _G.pog_selftest_main.onPlan({ reqId = reqId, vehId = id, ok = true, ms = 3, targets = targets })
  end
  function c.selfTestState(reqId, groups)
    c.states = c.states + 1
    c.watched = groups
    if opts.silent then return end
    _G.pog_selftest_main.onState({ reqId = reqId, vehId = id, ok = true,
      wheels = { { wheelId = 0, name = "FR", gaugePa = c.gauge } },
      groups = { { name = "doorglass_FR", beams = 4, broken = c.brokenBeams } },
      triggered = {}, glass = {}, effects = {}, errors = c.errors })
  end
  function c.hit(req)
    c.hits[#c.hits + 1] = req
    local z = req.origin.z
    local reply = { id = req.id, vehId = id, ok = true, stopped = true, ms = 0.5, holes = {} }
    local at = v(req.origin.x, -9, z)
    if math.abs(z - 0.5) < 0.05 then
      reply.crossings = { { pos = at, kind = "steel", result = "penetrate", speedIn = 350, speedOut = 200 } }
      reply.effects = { { type = "dent" } }
    elseif math.abs(z - 1.1) < 0.05 and req.mass < RIFLE_MASS_BELOW then
      reply.stopped = false
      reply.crossings = { { pos = at, kind = "glass", result = "penetrate", speedIn = 900, speedOut = 850 },
        { pos = v(0, -11, z), kind = "glass", result = "penetrate", speedIn = 850, speedOut = 800 } }
      reply.effects = {}
      reply.exit = { pos = v(0, -11.2, z), dir = v(0, -1, 0), speed = 800 }
    elseif math.abs(z - 1.1) < 0.05 then
      c.glassHits = c.glassHits + 1
      local shattered = c.glassHits >= 2
      if shattered then c.brokenBeams = 4 end
      reply.crossings = { { pos = at, kind = "glass", result = "penetrate", speedIn = 350, speedOut = 300 } }
      reply.effects = { { type = shattered and "glassShatter" or "glassCrack", kind = "glass",
        group = "doorglass_FR_break" } }
    elseif math.abs(z - 0.3) < 0.05 then
      if not opts.noLeak then c.gauge = 24 * PSI end
      reply.crossings = { { pos = at, kind = "tire", result = "penetrate", speedIn = 350, speedOut = 250 } }
      reply.effects = { { type = "puncture", wheelId = 0 } }
    else
      reply.crossings = {}
    end
    if opts.errors then c.errors = c.errors + 1 end
    _G.pog_weapons_main.onVehicleResult(reply)
  end
  function c.shot() end
  function c.impactSound() end
  function c.describe() end
  return c
end

local cars = {}

--- One frame: every car runs its queued Lua (against its stand-in), then the scheduler advances.
local function frame()
  for id, chunks in pairs(engine.lua) do
    if #chunks > 0 then
      engine.lua[id] = {}
      _G.pog_ballistics = cars[id] or { hit = function() end, selfTestPlan = function() end,
        selfTestState = function() end, shot = function() end, impactSound = function() end }
      for _, chunk in ipairs(chunks) do assert(loadstring(chunk))() end
      _G.pog_ballistics = nil
    end
  end
  core.scheduler.update(DT)
end

local function runToEnd(maxSeconds)
  for _ = 1, (maxSeconds or 40) / DT do
    if not selftest._state().run then return true end
    frame()
  end
  return false
end

local function byId(report)
  local out = {}
  for _, r in ipairs(report.results) do out[r.id] = r end
  return out
end

before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_weapons_gun, _G.pog_police_pool, _G.pog_core_main, _G.pog_weapons_audio = nil, nil, nil, nil
  _G.pog_selftest_calls, _G.pog_selftest_carcheck = nil, nil -- their own specs (selftest_calls, carcheck)
  _G.pog_weapons_holes = load("lua/ge/extensions/pog/weapons/holes.lua")
  weapons = load("lua/ge/extensions/pog/weapons/main.lua")
  _G.pog_weapons_main = weapons
  checks = load("lua/ge/extensions/pog/selftest/checks.lua")
  _G.pog_selftest_checks = checks
  selftest = load("lua/ge/extensions/pog/selftest/main.lua")
  _G.pog_selftest_main = selftest
  core.config.defineAll(weapons.SETTINGS)
  selftest.onExtensionLoaded()
  ctx = Fake.context(core, 5)
  ctx.version = "test"
  player = engine.addVehicle({ pos = v(0, 0, 0), dir = v(1, 0, 0) })
  engine.playerId = player
  cars = {}
  weapons.pogStart(ctx)
  selftest.pogStart(ctx)
end)

local function parkTarget(opts)
  car = engine.addVehicle({ pos = v(0, -10, 0), dir = v(1, 0, 0) })
  cars[car] = newCar(car, opts)
  core.scheduler.update(0.6) -- the bullet system refreshes its vehicle list
  return cars[car]
end

describe("selftest: full run on a parked car", function()
  it("shoots every part that has a ray and reports pass / skip with the numbers", function()
    local target = parkTarget()
    expect(selftest.run()).toBe(true)
    expect(runToEnd()).toBe(true)
    local report = selftest.lastReport()
    local r = byId(report)
    expect(r.target.status).toBe(checks.PASS)
    expect(r.target.detail).toContain("10 m away")
    expect(r.plan.detail).toContain("3 of 8 parts")
    expect(r.door.status).toBe(checks.PASS)
    expect(r.sideGlass.status).toBe(checks.PASS)
    expect(r.sideGlass.detail).toContain("after 2 round")
    expect(r.through.status).toBe(checks.PASS)
    expect(r.tire.status).toBe(checks.PASS)
    expect(r.windshield.status).toBe(checks.SKIP)
    expect(r.light.detail).toContain("no light")
    expect(r["sideGlass.game"].status).toBe(checks.PASS)
    expect(r["sideGlass.game"].detail).toContain("4 of 4 beams")
    expect(r["tire.game"].detail).toContain("30.0 psi before, 24.0 psi after")
    expect(r["car.errors"].status).toBe(checks.PASS)
    expect(r.world.status).toBe(checks.PASS)
    expect(r.perf.status).toBe(checks.PASS)
    expect(report.summary.fail).toBe(0)
    -- door 1 + glass 2 + through 1 + tyre 1 rounds reached the car, nothing more
    expect(#target.hits).toBe(5)
    expect(target.watched).toEqual({ "doorglass_FR" })
    expect(target.states).toBe(2)
  end)

  it("writes the report file, logs the table, toasts the total and tells the UI", function()
    parkTarget()
    local lines = {}
    core.log.setSink(function(_, tag, text) if tag == "selftest" then lines[#lines + 1] = text end end)
    local done
    core.events.on("selftest.done", function(p) done = p end)
    selftest.run()
    runToEnd()
    local file = engine.files[selftest.REPORT_FILE]
    expect(file ~= nil).toBeTruthy()
    expect(file.summary.line).toBe(selftest.lastReport().summary.line)
    expect(#file.eyes >= 3).toBeTruthy()
    expect(file.target.source).toBe("nearby")
    expect(done.summary.ok).toBe(true)
    expect(engine.messages[#engine.messages]).toContain("Self-test:")
    local ui = engine.uiEvents[#engine.uiEvents]
    expect(ui.name).toBe(selftest.UI_EVENT)
    expect(ui.data.running).toBe(false)
    expect(ui.data.summary).toContain("passed")
    expect(#ui.data.failed).toBe(0)
    local text = table.concat(lines, "\n")
    expect(text).toContain("self-test done")
    expect(text).toContain("PASS door")
  end)

  it("leaves a nearby car alone afterwards (no reset, it is not ours)", function()
    parkTarget()
    selftest.run()
    runToEnd()
    expect(engine.vehicle(car).resets).toBe(0)
    expect(selftest.pogStatus().running).toBe(false)
    for _, task in ipairs(core.scheduler.stats()) do expect(task.owner ~= "selftest").toBeTruthy() end
  end)

  it("shows progress while running", function()
    parkTarget()
    selftest.run()
    for _ = 1, 30 do frame() end
    local ui = selftest.uiState()
    expect(ui.running).toBe(true)
    expect(type(ui.step)).toBe("string")
    expect(ui.progress > 0 and ui.progress < 1).toBeTruthy()
    expect(selftest.run()).toBe(false) -- one at a time
  end)
end)

describe("selftest: when the game does not do what was asked", function()
  it("fails the tyre readback when the pressure holds", function()
    parkTarget({ noLeak = true })
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r.tire.status).toBe(checks.PASS)
    expect(r["tire.game"].status).toBe(checks.FAIL)
    expect(selftest.lastReport().summary.failed).toEqual({ "tire.game" })
    expect(selftest.uiState().failed[1].id).toBe("tire.game")
  end)

  it("fails the plan when the car never answers, and still checks the world", function()
    parkTarget({ silent = true })
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r.plan.status).toBe(checks.FAIL)
    expect(r.plan.detail).toContain("no answer")
    expect(r.door).toBeNil()
    expect(r.world.status).toBe(checks.PASS)
  end)

  it("fails on Lua errors raised in the car", function()
    parkTarget({ errors = true })
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r["car.errors"].status).toBe(checks.FAIL)
  end)

  it("skips a part with a wall in the line of fire and does not shoot at it", function()
    local target = parkTarget()
    -- a wall between the muzzle (y = -5) and the car (y = -9), only as tall as the door and tyre rays
    engine.planes = { { p = v(0, -7, 0), n = v(0, 1, 0) } }
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r.door.status).toBe(checks.SKIP)
    expect(r.door.detail).toContain("static geometry")
    expect(#target.hits).toBe(0)
  end)
end)

describe("selftest: lines of fire", function()
  it("does not fire a ray that would cross the player's own car", function()
    -- the target stands right behind the player's line: its rays (from y = -5 to y = -9) are clear, so park
    -- the player ON the ray instead
    local target = parkTarget()
    engine.vehicle(player).pos = v(0, -6.5, 0)
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r.door.status).toBe(checks.SKIP)
    expect(r.door.detail).toContain("your own car")
    expect(#target.hits).toBe(0)
  end)

  it("starts the road shot clear of the player's car (no round is handed to it)", function()
    selftest.run()
    runToEnd()
    expect(#(engine.lua[player] or {})).toBe(0)
    expect(weapons.pogStatus().stats.timeouts).toBe(0)
  end)

  it("tags its rounds so other systems can tell them from the player's shots", function()
    parkTarget()
    local tags = {}
    core.events.on("weapons.shot", function(p) tags[#tags + 1] = p.tag end)
    selftest.run()
    runToEnd()
    expect(#tags >= 6).toBeTruthy()
    for _, tag in ipairs(tags) do expect(tag).toContain("selftest:") end
  end)
end)

describe("selftest: target car", function()
  it("skips the shooting when there is no car to shoot, with advice", function()
    selftest.run()
    runToEnd()
    local r = byId(selftest.lastReport())
    expect(r.target.status).toBe(checks.SKIP)
    expect(r.target.detail).toContain("Park a second car")
    expect(r.plan).toBeNil()
    expect(r.world.status).toBe(checks.PASS)
    expect(selftest.lastReport().summary.fail).toBe(0)
  end)

  it("ignores a car that is driving past", function()
    local id = engine.addVehicle({ pos = v(0, -10, 0), dir = v(1, 0, 0) })
    engine.vehicle(id).vel = v(15, 0, 0)
    selftest.run()
    runToEnd()
    expect(byId(selftest.lastReport()).target.status).toBe(checks.SKIP)
  end)

  it("borrows a police pool car, repairs it and parks it again", function()
    -- the fake engine runs a car's queued Lua in _G: parking runs the light-bar check (alone, no other spec
    -- has defined electrics yet)
    local savedElectrics = rawget(_G, "electrics")
    _G.electrics = savedElectrics or { values = {}, set_lightbar_signal = function() end }
    _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
    local pool = load("lua/ge/extensions/pog/police/pool.lua")
    _G.pog_police_pool = pool
    pool.onExtensionLoaded()
    core.config.set("pool.size", 2)
    pool.pogStart(ctx)
    pool.pogLevelReady(ctx)
    for _ = 1, 60 * 21 do frame() end
    expect(pool.counts().parked).toBe(2)
    selftest.run()
    for _ = 1, 20 do frame() end
    local t = selftest._state().run.target
    expect(t.source).toBe("pool")
    cars[t.id] = newCar(t.id)
    local at = engine.vehicle(t.id).pos
    expect(math.abs(at.y)).toBeNear(9, 0.5) -- beside the player, selftest.targetDistance away
    runToEnd()
    local report = selftest.lastReport()
    expect(byId(report).target.detail).toContain("police pool car")
    expect(report.target.resetOk).toBe(true)
    expect(engine.vehicle(t.id).resets).toBe(1)
    expect(pool.counts().parked).toBe(2)
    pool.pogStop(ctx)
    _G.electrics = savedElectrics
  end)

  it("does not touch the pool when selftest.usePoolCar is off", function()
    local asked = 0
    _G.pog_police_pool = { isPoolVehicle = function() return false end,
      materialize = function() asked = asked + 1 end }
    core.config.set("selftest.usePoolCar", false)
    selftest.run()
    runToEnd()
    expect(asked).toBe(0)
  end)
end)

describe("selftest: lifecycle", function()
  it("refuses to run without a level or while the mod is off", function()
    ctx.levelName = nil
    local ok, why = selftest.run()
    expect(ok).toBe(false)
    expect(why).toContain("level")
    selftest.pogStop(ctx)
    ok, why = selftest.run()
    expect(ok).toBe(false)
    expect(why).toContain("off")
  end)

  it("reports what it has when aborted, and cleans up", function()
    parkTarget()
    selftest.run()
    for _ = 1, 40 do frame() end
    expect(selftest.abort()).toBe(true)
    local report = selftest.lastReport()
    expect(report.aborted).toBe(true)
    expect(#report.results > 0).toBeTruthy()
    expect(selftest.abort()).toBe(false)
    expect(selftest.pogStatus().running).toBe(false)
    expect(core.events.count("weapons.hit")).toBe(0)
  end)

  it("aborts at level end and on stop", function()
    parkTarget()
    selftest.run()
    for _ = 1, 10 do frame() end
    selftest.pogLevelEnd()
    expect(selftest.lastReport().aborted).toBe(true)
    selftest.run()
    selftest.pogStop(ctx)
    expect(selftest.pogStatus().running).toBe(false)
  end)

  it("ignores answers that belong to no request", function()
    parkTarget()
    selftest.onPlan({ reqId = 99, ok = true, targets = {} })
    selftest.onState({ reqId = 99, ok = true })
    selftest.run()
    selftest.onPlan({ reqId = 99, ok = true, targets = {} })
    expect(selftest._state().run.plan).toBeNil()
    selftest.abort()
  end)
end)

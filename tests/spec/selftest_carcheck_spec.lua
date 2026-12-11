-- pog_selftest_carcheck end to end on the fake engine: road search, a fresh car per config, the real vehicle
-- extension pog_carcheck driving a simple car model in a stand-in VM, Dragy timing, the report and the tier order.
local Fake = require("fake_engine")
local load = require("modfile")
local CC = require("pog_lib/car_check")

local engine, core, ctx, carcheck, checks
local DT = 1 / 60

local function v(x, y, z) return { x = x, y = y, z = z or 0 } end

-- Performance of the stand-in cars by config: acceleration at rest (m/s^2) and top speed (m/s).
local PERF = {
  police_v8_awd_A = { aMax = 6.0, vTop = 58 }, pog_patrol = { aMax = 6.3, vTop = 60 },
  pog_sportgt = { aMax = 7.5, vTop = 68 }, pog_battlehawk = { aMax = 8.5, vTop = 74 },
  pog_kc8x = { aMax = 9.0, vTop = 76 },
}

-- A stand-in vehicle VM per car: the real pog_carcheck extension, with obj / input / ai / extensions bound to
-- a bicycle-model car that moves the fake engine's vehicle.
local vms = {}
local function newVm(id)
  local veh = engine.vehicle(id)
  local perf = PERF[veh.config] or { aMax = 6, vTop = 55 }
  local vm = { id = id, h = math.atan2(veh.dir.y, veh.dir.x), v = 0, inputs = { steering = 0, throttle = 0,
    brake = 0, parkingbrake = 0 }, perf = perf, gaveInput = false }
  local env = setmetatable({}, { __index = _G })
  env.obj = {
    getID = function() return id end,
    getPosition = function() return v(veh.pos.x, veh.pos.y, veh.pos.z) end,
    getDirectionVector = function() return v(math.cos(vm.h), math.sin(vm.h), 0) end,
    getVelocity = function() return v(math.cos(vm.h) * vm.v, math.sin(vm.h) * vm.v, 0) end,
    queueGameEngineLua = function(_, chunk) assert(loadstring(chunk))() end,
  }
  env.input = { event = function(name, value) vm.inputs[name] = value vm.gaveInput = true end }
  env.ai = { setMode = function() end }
  env.FILTER_AI = 2
  env.extensions = { load = function(name)
    assert(name == "pog_carcheck")
    local chunk = assert(loadfile("mod/lua/vehicle/extensions/pog/carcheck.lua"))
    setfenv(chunk, env)
    env.pog_carcheck = chunk()
  end }
  vm.env = env
  vms[id] = vm
  return vm
end

local function physics(vm)
  local veh = engine.vehicle(vm.id)
  if not veh then return end
  local i = vm.inputs
  local left = i.steering * -1 -- this car turns left for negative input, as vanilla
  vm.h = vm.h + vm.v * math.tan(left * CC.MAX_WHEEL_ANGLE) / 2.8 * DT
  local a = i.throttle * vm.perf.aMax * (1 - vm.v / vm.perf.vTop) - i.brake * 9 - i.parkingbrake * 9
  vm.v = math.max(0, vm.v + a * DT)
  veh.pos = v(veh.pos.x + math.cos(vm.h) * vm.v * DT, veh.pos.y + math.sin(vm.h) * vm.v * DT, veh.pos.z)
  veh.dir = v(math.cos(vm.h), math.sin(vm.h), 0)
  veh.vel = v(math.cos(vm.h) * vm.v, math.sin(vm.h) * vm.v, 0)
end

local function frame()
  for id, chunks in pairs(engine.lua) do
    engine.lua[id] = {}
    local vm = vms[id] or newVm(id)
    for _, chunk in ipairs(chunks) do
      local fn = assert(loadstring(chunk))
      setfenv(fn, vm.env)
      fn()
    end
  end
  for id, vm in pairs(vms) do
    if engine.vehicle(id) then
      if vm.env.pog_carcheck then vm.env.pog_carcheck.updateGFX(DT) end
      physics(vm)
    end
  end
  core.scheduler.update(DT)
end

local function runToEnd(maxFrames)
  for _ = 1, maxFrames or 60 * 60 * 8 do
    frame()
    if not carcheck.pogStatus().running then return true end
  end
  return false
end

-- A level with a 3 km straight highway (nodes every 25 m) and a short side street.
local function highway()
  local nodes = {}
  for i = 0, 120 do
    nodes["hw" .. i] = { pos = v(i * 25, 0, 0), radius = 6, links = {} }
    if i > 0 then nodes["hw" .. (i - 1)].links["hw" .. i] = { drivability = 1 } end
  end
  for i = 1, 8 do
    nodes["st" .. i] = { pos = v(500, i * 25, 0), radius = 4, links = {} }
    nodes[i == 1 and "hw20" or ("st" .. (i - 1))].links["st" .. i] = { drivability = 1 }
  end
  return nodes
end

local function setup(roadNodes)
  Fake.uninstall()
  engine = Fake.install({ roadNodes = roadNodes or highway() })
  core = Fake.loadCore()
  vms = {}
  _G.pog_chase_roads = load("lua/ge/extensions/pog/chase/roads.lua")
  _G.pog_dragy_meter = load("lua/ge/extensions/pog/dragy/meter.lua")
  _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
  _G.pog_police_pool, _G.pog_chase_main, _G.pog_selftest_main = nil, nil, nil
  checks = load("lua/ge/extensions/pog/selftest/checks.lua")
  carcheck = load("lua/ge/extensions/pog/selftest/carcheck.lua")
  _G.pog_selftest_carcheck = carcheck
  ctx = Fake.context(core, 2)
  ctx.version = "test"
  local player = engine.addVehicle({ pos = v(0, 200, 0), dir = v(1, 0, 0) })
  engine.playerId = player
  carcheck.pogStart(ctx)
end

describe("car check: the cars", function()
  before_each(function() setup() end)

  it("checks the pool's distinct cars, slowest tier first", function()
    _G.pog_police_pool = { pogStatus = function() return { slots = {
      { model = "etkc", config = "pog_kc8x", tier = "pursuit", state = "parked" },
      { model = "bastion", config = "police_v8_awd_A", tier = "patrol", state = "parked" },
      { model = "bastion", config = "police_v8_awd_A", tier = "patrol", state = "parked" },
      { model = "bastion", config = "pog_sportgt", tier = "fast", state = "failed" },
    } } end }
    local list = carcheck.carList()
    expect(#list).toBe(2)
    expect(list[1].label).toBe("bastion/police_v8_awd_A")
    expect(list[2].tierRank).toBe(3)
  end)

  it("falls back to the tier list without a pool", function()
    local list = carcheck.carList()
    expect(#list).toBe(5)
    expect(list[1].tier).toBe("patrol")
    expect(list[5].tier).toBe("pursuit")
  end)
end)

describe("car check: a run", function()
  before_each(function() setup() end)

  it("times every car on the straight, removes it, and finds the tiers in order", function()
    local before = engine.count()
    local ok, note = carcheck.run()
    expect(ok).toBe(true)
    expect(note).toContain("5 cars")
    expect(runToEnd()).toBe(true)
    expect(engine.count()).toBe(before) -- every test car removed
    local report = engine.files[carcheck.REPORT_FILE]
    expect(report ~= nil).toBeTruthy()
    expect(report.route.lengthM).toBeNear(3000, 1)
    expect(#report.cars).toBe(5)
    for _, c in ipairs(report.cars) do
      expect(c.ok).toBe(true)
      local perf = PERF[c.config]
      -- 0-60 mph of a v' = a (1 - v / vTop) car: -tau ln(1 - 26.82 / vTop), tau = vTop / a
      local tau = perf.vTop / perf.aMax
      expect(c.zeroTo60).toBeNear(-tau * math.log(1 - 60 * CC.MPH / perf.vTop), 0.15)
      expect(c.topMps <= perf.vTop + 0.01).toBeTruthy()
      expect(c.topMps > perf.vTop * 0.9).toBeTruthy()
      expect(c.quarterS ~= nil).toBeTruthy()
      expect(c.maxLat < 1).toBeTruthy()
    end
    expect(report.order.ok).toBe(true)
    expect(report.summary.ok).toBe(true)
    expect(report.summary.line).toContain("5 of 5 cars measured; tier order as intended")
    expect(engine.messages[#engine.messages]).toContain("Car check:")
    local row = checks.evalCarCheck(carcheck.lastSummary())
    expect(row.status).toBe(checks.PASS)
  end)

  it("reports a faster tier that is slower", function()
    PERF.pog_kc8x = { aMax = 5, vTop = 50 }
    carcheck.run()
    runToEnd()
    PERF.pog_kc8x = { aMax = 9.0, vTop = 76 }
    local s = carcheck.lastSummary()
    expect(s.ok).toBe(false)
    expect(#s.violations > 0).toBeTruthy()
    expect(table.concat(s.violations, " ")).toContain("etkc/pog_kc8x")
    local row = checks.evalCarCheck(s)
    expect(row.status).toBe(checks.FAIL)
    expect(row.detail).toContain("etkc/pog_kc8x")
  end)

  it("ends a run early once the top speed is reached", function()
    carcheck.run()
    runToEnd()
    local report = engine.files[carcheck.REPORT_FILE]
    local first = report.cars[1] -- the slowest car plateaus well before the end of the road
    expect(first.endReason).toBe("topSpeed")
    expect(first.topReached).toBe(true)
  end)

  it("can be stopped; the car is removed and what was measured is reported", function()
    local before = engine.count()
    carcheck.run()
    for _ = 1, 60 * 70 do frame() end
    expect(carcheck.pogStatus().running).toBe(true)
    expect(carcheck.abort()).toBe(true)
    expect(engine.count()).toBe(before)
    local s = carcheck.lastSummary()
    expect(s.line).toContain("stopped early")
  end)

  it("refuses with traffic on, during a chase, twice, and without a level", function()
    engine.trafficState = "on"
    local ok, why = carcheck.run()
    expect(ok).toBe(false)
    expect(why).toContain("traffic off")
    engine.trafficState = "off"
    _G.pog_chase_main = { wanted = function() return { state = "pursuit" } end }
    ok, why = carcheck.run()
    expect(ok).toBe(false)
    expect(why).toContain("chase")
    _G.pog_chase_main = nil
    expect(carcheck.run()).toBe(true)
    ok, why = carcheck.run()
    expect(ok).toBe(false)
    expect(why).toContain("already running")
    carcheck.abort()
    ctx.levelName = nil
    ok = carcheck.run()
    expect(ok).toBe(false)
  end)

  it("says so when the level has no long straight road", function()
    local nodes = {}
    for i = 0, 10 do
      nodes["r" .. i] = { pos = v(i * 25, 0, 0), radius = 5, links = {} }
      if i > 0 then nodes["r" .. (i - 1)].links["r" .. i] = { drivability = 1 } end
    end
    setup(nodes)
    carcheck.run()
    expect(runToEnd(600)).toBe(true)
    local s = carcheck.lastSummary()
    expect(s.line).toContain("no usable road")
    expect(checks.evalCarCheck(s).status).toBe(checks.FAIL)
  end)

  it("reads the last result back from its file after a restart", function()
    engine.files[carcheck.REPORT_FILE] = { summary = { line = "from file", ok = true, measured = 1, cars = 1 } }
    expect(carcheck.lastSummary().line).toBe("from file")
  end)
end)

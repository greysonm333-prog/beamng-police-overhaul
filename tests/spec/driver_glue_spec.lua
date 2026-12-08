-- End-to-end smoke test of the driver spike glue against a fake engine.
--
-- The fake engine is deliberately simple: kinematic bicycle cars on a flat
-- straight road, a vehicle VM per car (its own Lua environment running
-- driverCar.lua and driverControl.lua), and command queues between GE and the
-- cars that are executed like BeamNG's queueLuaCommand / queueGameEngineLua.
-- It proves the glue runs end to end without Lua errors, wires messages in
-- both directions, measures, and cleans up. It says nothing about whether the
-- real engine APIs behave like the fakes; that is what the spike is for.

local modfile = require("modfile")
local Session = modfile("lua/ge/extensions/pog/spike/session.lua")

local DT = 1 / 60
local STEER_RATE = 4.0       -- input units per second
local MAX_WHEEL = 0.55       -- rad at full input
local WHEELBASE = 2.9
local REF_FROM_FRONT = 1.2   -- m from the front bumper back to obj:getPosition()
local LENGTH, WIDTH = 5.0, 2.0

local GE_GLOBALS = { "vec3", "quatFromDir", "core_vehicles", "be", "map", "pog_core_probe",
  "pog_spike_driver_straight", "pog_spike_driver_metrics", "pog_spike_driver" }

local function makeWorld(opts)
  opts = opts or {}
  local world = { cars = {}, nextId = 1000, deleted = {}, entered = {}, geQueue = {} }

  -- Road graph: a 2 km straight along +x, two lanes each way.
  local nodes = {}
  for i = 0, 40 do
    nodes["n" .. i] = { pos = { x = i * 50, y = 0, z = 0 }, radius = 7.2, links = {} }
  end
  for i = 0, 39 do
    nodes["n" .. i].links["n" .. (i + 1)] = { drivability = 1 }
  end

  local player = { x = 0, y = opts.playerY or 500, h = 0, v = 0 }
  local function vehicleObject(car)
    local o = {}
    function o.getPosition() return { x = car.x, y = car.y, z = 0 } end
    function o.getDirectionVector() return { x = math.cos(car.h), y = math.sin(car.h), z = 0 } end
    function o.getVelocity() return { x = car.v * math.cos(car.h), y = car.v * math.sin(car.h), z = 0 } end
    function o.getID() return car.id end
    function o.delete() world.deleted[car.id] = true; world.cars[car.id] = nil end
    function o.queueLuaCommand(cmd) table.insert(car.queue, cmd) end
    function o.getSpawnWorldOOBB()
      return { getPoint = function(_, i) -- box:getPoint(i)
        local s = (i % 2 == 0) and REF_FROM_FRONT or REF_FROM_FRONT - LENGTH
        local y = (math.floor(i / 2) % 2 == 0) and WIDTH / 2 or -WIDTH / 2
        local c, sn = math.cos(car.h), math.sin(car.h)
        return { x = car.x + c * s - sn * y, y = car.y + sn * s + c * y, z = (i >= 4) and 1.5 or 0 }
      end }
    end
    -- method-call syntax: obj:getPosition() passes obj as self; ignore it
    return setmetatable({}, { __index = function(_, k)
      local f = o[k]
      if type(f) ~= "function" then return nil end
      return function(_, ...) return f(...) end
    end })
  end

  local function vehicleVm(car)
    local env = setmetatable({}, { __index = _G })
    env._G = env
    env.FILTER_PAD = 1
    env.extensions = { load = function(name)
      if env[name] then return end
      local path = name == "pog_spike_driverCar" and "lua/vehicle/extensions/pog/spike/driverCar.lua"
        or "lua/vehicle/extensions/pog/spike/driverControl.lua"
      local chunk = assert(loadfile("devmod/" .. path))
      setfenv(chunk, env)
      local mod = chunk()
      env[name] = mod
      if type(mod.onExtensionLoaded) == "function" then mod.onExtensionLoaded() end
    end }
    env.input = { event = function(name, value) car.inputs[name] = value end }
    env.electrics = { values = { steering_input = 0 } }
    env.ai = {
      setMode = function(m) car.aiMode = m end,
      setSpeedMode = function(m) car.aiSpeedMode = m end,
      setSpeed = function(v) car.aiSpeed = v * (opts.aiSpeedScale or 1) end,
      setTarget = function(n) car.aiTarget = n end,
      setTargetObjectID = function(id) car.aiTargetId = id end,
      driveInLane = function() end,
    }
    env.obj = setmetatable({}, { __index = function(_, k)
      local fns = {
        getPosition = function() return { x = car.x, y = car.y, z = 0 } end,
        getDirectionVector = function() return { x = math.cos(car.h), y = math.sin(car.h), z = 0 } end,
        getVelocity = function() return { x = car.v * math.cos(car.h), y = car.v * math.sin(car.h), z = 0 } end,
        getID = function() return car.id end,
        getFrontPosition = function()
          return { x = car.x + math.cos(car.h) * REF_FROM_FRONT, y = car.y + math.sin(car.h) * REF_FROM_FRONT, z = 0 }
        end,
        queueGameEngineLua = function(cmd) table.insert(world.geQueue, cmd) end,
      }
      local f = fns[k]
      return f and function(_, ...) return f(...) end or nil
    end })
    car.env = env
  end

  local function spawn(_, options)
    local id = world.nextId
    world.nextId = id + 1
    local d = options.rot.dir
    local h = math.atan2(d.y, d.x) + (opts.spawnFlipped and math.pi or 0)
    -- options.pos is the requested position of obj:getPosition().
    local car = { id = id, x = options.pos.x, y = options.pos.y, h = h, v = 0, steer = 0,
      inputs = {}, queue = {}, name = options.vehicleName }
    world.cars[id] = car
    vehicleVm(car)
    car.obj = vehicleObject(car)
    return car.obj
  end

  world.globals = {
    vec3 = function(x, y, z) return { x = x, y = y, z = z } end,
    quatFromDir = function(dir) return { dir = dir } end,
    core_vehicles = { spawnNewVehicle = spawn },
    be = setmetatable({}, { __index = function(_, k)
      if k == "getPlayerVehicle" then
        return function() return world.playerObj end
      elseif k == "enterVehicle" then
        return function(_, _, veh) table.insert(world.entered, veh) end
      end
    end }),
    map = { getMap = function() return { nodes = nodes } end },
  }
  world.playerObj = vehicleObject(player)
  player.id = 1

  function world.step(dt)
    for _, car in pairs(world.cars) do
      while #car.queue > 0 do
        local cmd = table.remove(car.queue, 1)
        local chunk = assert(loadstring(cmd))
        setfenv(chunk, car.env)
        chunk()
      end
    end
    for _, car in pairs(world.cars) do
      if car.aiMode == "manual" and car.aiSpeed then
        car.v = math.min(car.aiSpeed, car.v + 2.5 * dt)
      elseif car.aiMode == "follow" or car.aiMode == "chase" then
        car.v = math.min(car.aiSpeed or 0, car.v + 2.5 * dt)
      else
        local i = car.inputs
        local raw = i.steering or 0
        car.steer = car.steer + math.max(-STEER_RATE * dt, math.min(STEER_RATE * dt, raw - car.steer))
        -- Negative input = left, as believed for BeamNG, unless the test flips it.
        local wheel = -car.steer * MAX_WHEEL * (opts.positiveIsLeft and -1 or 1)
        local accel = (i.throttle or 0) * 4 - (i.brake or 0) * 8 - (i.parkingbrake or 0) * 6
        car.v = math.max(0, car.v + accel * dt)
        car.h = car.h + car.v / WHEELBASE * math.tan(wheel) * dt
      end
      car.x = car.x + car.v * math.cos(car.h) * dt
      car.y = car.y + car.v * math.sin(car.h) * dt
    end
    -- Physics for every car first, then each vehicle VM's frame hook.
    for _, car in pairs(world.cars) do
      if car.env.pog_spike_driverCar then
        car.env.pog_spike_driverCar.updateGFX(dt)
      end
    end
    while #world.geQueue > 0 do
      assert(loadstring(table.remove(world.geQueue, 1)))()
    end
  end

  return world
end

local function runSpike(params, worldOpts, maxSeconds)
  local world = makeWorld(worldOpts)
  local saved = {}
  for _, k in ipairs(GE_GLOBALS) do saved[k] = rawget(_G, k) end
  for k, v in pairs(world.globals) do rawset(_G, k, v) end
  rawset(_G, "pog_core_probe", modfile("lua/ge/extensions/pog/core/probe.lua"))
  rawset(_G, "pog_spike_driver_straight", modfile("lua/ge/extensions/pog/spike/driver/straight.lua"))
  rawset(_G, "pog_spike_driver_metrics", modfile("lua/ge/extensions/pog/spike/driver/metrics.lua"))
  local spike = modfile("lua/ge/extensions/pog/spike/driver.lua")
  rawset(_G, "pog_spike_driver", spike)

  local ok, err = pcall(function()
    local session = Session.new("driver", spike, { params = params })
    session:start()
    local steps = 0
    while not session.finished and steps < (maxSeconds or 120) / DT do
      world.step(DT)
      session:step(DT)
      steps = steps + 1
    end
    session:finish("aborted") -- no-op if the spike already finished
    world.session = session
  end)
  for _, k in ipairs(GE_GLOBALS) do rawset(_G, k, saved[k]) end
  if not ok then error(err, 0) end
  return world.session, world
end

local function checkMap(result)
  local out = {}
  for _, c in ipairs(result.checks) do out[c.name] = c end
  return out
end

local function failedNames(result)
  local out = {}
  for _, c in ipairs(result.checks) do
    if not c.ok then out[#out + 1] = c.name .. " (" .. tostring(c.detail) .. ")" end
  end
  return out
end

describe("driver spike glue (fake engine)", function()
  it("runs the input-mode sequence end to end and cleans up", function()
    local session, world = runSpike({ mode = "input" })
    local result = session.result
    expect(result.status).toBe("done")
    expect(failedNames(result)).toEqual({})
    local checks = checkMap(result)
    expect(checks["vehicle extension loaded in both cars"].ok).toBe(true)
    expect(checks["cleanup: spawned cars deleted"].ok).toBe(true)
    expect(result.records.phasesCompleted.release).toBe(true)
    expect(result.records.phases.pitSetup.latRmsSteady < 0.25).toBe(true)
    expect(result.records.vehicleLoopHzMin > 50).toBe(true)
    expect(result.records.poseConsistencyLatMeanM < 0.05).toBe(true)
    expect(next(world.cars)).toBeNil()
    expect(world.entered[#world.entered]).toBe(world.playerObj)
    expect(result.records.lastTelemetry.probe).toBe("done")
    expect(result.records.lastTelemetry.inputForLeft).toBe(-1)
  end)

  it("detects the opposite steering sign and still holds position", function()
    local session = runSpike({ mode = "input" }, { positiveIsLeft = true })
    expect(session.result.status).toBe("done")
    expect(session.result.records.lastTelemetry.inputForLeft).toBe(1)
    expect(session.result.records.phases.pitSetup.latRmsSteady < 0.25).toBe(true)
  end)

  it("makes contact with the opt-in nudge", function()
    local session = runSpike({ mode = "input", pitNudge = true })
    local result = session.result
    expect(result.status).toBe("done")
    expect(checkMap(result)["[input] nudge made contact"].ok).toBe(true)
  end)

  it("runs ai mode with the same measurements", function()
    local session, world = runSpike({ mode = "ai" })
    expect(session.result.status).toBe("done")
    expect(session.result.records.phases.follow.samples > 100).toBe(true)
    expect(next(world.cars)).toBeNil()
  end)

  it("retries the spawn with a flipped rotation when the car faces backwards", function()
    local session, world = runSpike({ mode = "input", watch = false }, { spawnFlipped = true }, 20)
    local check = checkMap(session.result)["police spawned facing along the road"]
    -- The fake turns every spawn around, so the first attempt faces backwards
    -- and the flipped retry faces forwards.
    expect(check.ok).toBe(true)
    expect(check.detail).toContain("quatFromDir(-dir)")
    expect(session.result.status).toBe("aborted")
    expect(checkMap(session.result)["cleanup: spawned cars deleted"].ok).toBe(true)
    expect(next(world.cars)).toBeNil()
    expect(world.deleted[1000]).toBe(true) -- the backwards car from the first attempt
  end)

  it("aborts above 45 mph and still cleans up", function()
    local session, world = runSpike({ mode = "input" }, { aiSpeedScale = 2 })
    expect(session.result.status).toBe("aborted")
    expect(checkMap(session.result)["speed stayed under 45 mph"].ok).toBe(false)
    expect(next(world.cars)).toBeNil()
  end)

  it("refuses to spawn when the player's car is on the test road", function()
    local session, world = runSpike({ mode = "input" }, { playerY = 3 })
    expect(session.result.status).toBe("error")
    expect(checkMap(session.result)["your car is clear of the test road"].ok).toBe(false)
    expect(world.nextId).toBe(1000) -- nothing spawned
  end)
end)

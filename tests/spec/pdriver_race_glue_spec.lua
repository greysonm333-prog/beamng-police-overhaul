-- Vehicle-side glue (pog_driver) in race mode against a fake vehicle VM: corridors from GE, the game's
-- grip and wheel-slip readings, the AI input filter, telemetry. Proves the wiring; says nothing about
-- the real engine (every engine read here is marked [unverified] in the glue).

local modfile = require("modfile")
local Drive = require("sim_drive")

local DT = 1 / 60
local WHEELBASE, MAX_WHEEL = 2.9, 0.55
local ACCEL, BRAKE = 6.0, 9.0   -- m/s^2 at full pedal

local car, inputs, filters, geChunks, telemetry, glue, saved, world

local GLOBALS = { "obj", "input", "ai", "electrics", "extensions", "FILTER_PAD", "FILTER_AI", "log",
  "pog_driver_control", "pog_police_drivers", "sensors", "wheels", "thrusters", "vec3" }

local function install(opts)
  opts = opts or {}
  saved = {}
  for _, k in ipairs(GLOBALS) do saved[k] = rawget(_G, k) end
  car = { x = opts.x or 0, y = opts.y or 0, h = 0, v = opts.v or 0, id = 1001 }
  world = { grip = opts.grip, gz = -9.81, slip = 0 }
  inputs = { steering = 0, throttle = 0, brake = 0, parkingbrake = 0 }
  filters, geChunks, telemetry = {}, {}, {}
  _G.obj = {
    getID = function() return car.id end,
    getPosition = function() return { x = car.x, y = car.y, z = 0 } end,
    getDirectionVector = function() return { x = math.cos(car.h), y = math.sin(car.h), z = 0 } end,
    getDirectionVectorUp = function() return { x = 0, y = 0, z = 1 } end,
    getVelocity = function() return { x = car.v * math.cos(car.h), y = car.v * math.sin(car.h), z = 0 } end,
    queueGameEngineLua = function(_, chunk) geChunks[#geChunks + 1] = chunk end,
  }
  if opts.grip ~= false then
    _G.obj.getStaticFrictionCoef = function() return world.grip or 1.0 end
  end
  _G.input = { event = function(name, value, filter)
    inputs[name] = value
    filters[name] = filter
  end }
  _G.ai = { setMode = function() end, setSpeedMode = function() end, setSpeed = function() end,
    driveInLane = function() end, setTarget = function() end, setTargetObjectID = function() end }
  _G.electrics = { values = {}, set_lightbar_signal = function() end, setLightsState = function() end }
  _G.FILTER_PAD = 1
  _G.FILTER_AI = "FILTER_AI"
  _G.log = function() end
  if opts.sensors ~= false then
    _G.sensors = setmetatable({}, { __index = function(_, k) if k == "gz" then return world.gz end end })
    local function wheel(driven)
      return setmetatable({ isBroken = false, isPropulsed = driven, downForceRaw = 4000 },
        { __index = function(_, k) if k == "lastSlip" then return driven and world.slip or 0 end end })
    end
    _G.wheels = { wheels = { [0] = wheel(false), [1] = wheel(false), [2] = wheel(true), [3] = wheel(true) } }
  else
    _G.sensors, _G.wheels = nil, nil
  end
  world.pushes = {}
  _G.vec3 = function(x, y, z) return { x = x, y = y, z = z } end
  _G.thrusters = { applyAccel = function(a, dt) world.pushes[#world.pushes + 1] = { a = a, dt = dt } end }
  _G.pog_driver_control = modfile("lua/vehicle/extensions/pog/driver/control.lua")
  _G.extensions = { load = function() end }
  _G.pog_police_drivers = { onTelemetry = function(id, t) telemetry[#telemetry + 1] = { id = id, t = t } end }
  glue = modfile("lua/vehicle/extensions/pog/driver.lua")
  glue.onExtensionLoaded()
end

local function uninstall()
  for _, k in ipairs(GLOBALS) do _G[k] = saved[k] end
end

local function step()
  local pedal = (inputs.throttle or 0) * ACCEL - (inputs.brake or 0) * BRAKE
  if (inputs.parkingbrake or 0) > 0.5 then pedal = -BRAKE end
  car.v = math.max(0, car.v + pedal * DT)
  local wheel = -(inputs.steering or 0) * MAX_WHEEL
  car.h = car.h + car.v / WHEELBASE * math.tan(wheel) * DT
  car.x, car.y = car.x + car.v * math.cos(car.h) * DT, car.y + car.v * math.sin(car.h) * DT
  glue.updateGFX(DT)
  for _, chunk in ipairs(geChunks) do assert(loadstring(chunk))() end
  geChunks = {}
end

local TRACK = Drive.track({ { "s", 2000 } }, 5)
local seq = 0

local function corridor(extra)
  seq = seq + 1
  local t = { seq = seq, flat = Drive.window(TRACK, math.max(0, car.x), 200), vEnd = 20 }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

local function race(cmd)
  glue.configure({ unitId = 7, cfgSeq = 1, length = 5, width = 2, front = 2.5, steerSign = -1 })
  local c = { mode = "race", cmdSeq = 1 }
  for k, v in pairs(cmd or {}) do c[k] = v end
  return glue.command(c)
end

local function run(seconds, each)
  for i = 1, math.floor(seconds * 60) do
    if i % 30 == 1 then glue.setCorridor(corridor()) end
    if each then each(i) end
    step()
  end
  return telemetry[#telemetry].t
end

describe("pog_driver glue: race mode", function()
  before_each(function() seq = 0 end)

  it("refuses a corridor before it is configured or while not racing", function()
    install()
    expect(glue.setCorridor(corridor())).toBe(false)
    glue.configure({ unitId = 7, steerSign = -1 })
    expect(glue.setCorridor(corridor())).toBe(false)
    glue.command({ mode = "race" })
    expect(glue.setCorridor(corridor())).toBe(true)
    uninstall()
  end)

  it("drives the corridor and reports the race state to GE", function()
    install({ v = 10 })
    expect(race()).toBe(true)
    local last = run(8)
    expect(car.v > 30).toBe(true)
    expect(math.abs(car.y) < 0.5).toBe(true)
    expect(last.mode).toBe("race")
    expect(last.raceState).toBe("drive")
    expect(last.corridorSeq).toBe(seq)
    expect(last.badCorridors).toBe(0)
    expect(last.stale).toBe(false)
    expect(type(last.remaining)).toBe("number")
    expect(type(last.gripScale)).toBe("number")
    uninstall()
  end)

  it("sends race inputs through the game's AI input filter, other modes through the pad filter", function()
    install({ v = 10 })
    race()
    run(1)
    expect(filters.steering).toBe("FILTER_AI")
    expect(filters.throttle).toBe("FILTER_AI")
    expect(filters.brake).toBe("FILTER_AI")
    glue.command({ mode = "stop" })
    step()
    expect(filters.steering).toBe(1)
    expect(filters.brake).toBe(1)
    uninstall()
  end)

  it("can be told to use the pad filter for race inputs", function()
    install({ v = 10 })
    glue.configure({ unitId = 7, steerSign = -1, raceInputs = "pad" })
    glue.command({ mode = "race" })
    run(1)
    expect(filters.steering).toBe(1)
    uninstall()
  end)

  it("counts malformed corridors and drops old ones", function()
    install({ v = 10 })
    race()
    expect(glue.setCorridor({ seq = 5, flat = { 1, 2, 3 } })).toBe(false)
    expect(glue.setCorridor("nonsense")).toBe(false)
    expect(glue.setCorridor(corridor({ seq = 9 }))).toBe(true)
    expect(glue.setCorridor(corridor({ seq = 8 }))).toBe(false)
    step()
    for _ = 1, 15 do step() end
    local last = telemetry[#telemetry].t
    expect(last.badCorridors).toBe(2)
    expect(last.corridorSeq).toBe(9)
    uninstall()
  end)

  it("passes the obstacles of a corridor on: stops behind a car parked across the lane", function()
    install({ v = 15 })
    race()
    for i = 1, 60 * 12 do
      if i % 30 == 1 then
        glue.setCorridor(corridor({ obstacles = { { x = 150, y = 0, vx = 0, vy = 0, length = 4.6, width = 9 } } }))
      end
      step()
    end
    expect(car.v < 0.5).toBe(true)
    expect(car.x + 2.5 < 150 - 2.3).toBe(true)
    expect(car.x > 100).toBe(true)
    uninstall()
  end)

  -- Greyson 2026-12-11: "medium rubber banding with setting to adjust ingame".
  it("pushes a far-behind car forward on the throttle and down into the road, each frame, with its corridor's boost",
      function()
    install({ v = 10 })
    race()
    local last = run(2)
    expect(#world.pushes).toBe(0)
    expect(last.boost).toBe(0)
    for i = 1, 120 do
      if i % 30 == 1 then glue.setCorridor(corridor({ boost = 0.5 })) end
      step()
    end
    expect(#world.pushes > 100).toBe(true)
    local p = world.pushes[#world.pushes]
    expect(p.dt).toBeNear(DT, 1e-9)
    expect(p.a.z).toBeNear(-0.5 * 0.3 * 9.81, 1e-6)
    expect(p.a.x > 0.5).toBe(true) -- on the throttle, gaining speed down the straight
    expect(telemetry[#telemetry].t.boost).toBe(0.5)
    local n = #world.pushes
    glue.setCorridor(corridor({ boost = 0 }))
    step()
    step()
    expect(#world.pushes).toBe(n)
    uninstall()
  end)

  it("drives on without the push when the game has no thrusters module", function()
    install({ v = 10 })
    _G.thrusters = nil
    race()
    for i = 1, 120 do
      if i % 30 == 1 then glue.setCorridor(corridor({ boost = 0.5 })) end
      step()
    end
    local last = telemetry[#telemetry].t
    expect(last.boost).toBe(0)
    expect(last.boostErrors > 0).toBe(true)
    expect(car.v > 15).toBe(true)
    uninstall()
  end)

  it("feeds the suspect to the race driver: holds the ordered gap", function()
    install({ v = 20 })
    race({ gap = 10 })
    local tx, tseq = 60, 0
    local last = run(25, function()
      tx = tx + 22 * DT
      tseq = tseq + 1
      glue.setTarget({ seq = tseq, rearX = tx, rearY = 0, fx = 1, fy = 0, vx = 22, vy = 0, length = 4.6, width = 1.9 })
    end)
    local gap = tx - (car.x + 2.5)
    -- 10 m ordered + the headway at the default aggression 0.75 (0.35 s calm .. 0.12 s hot: 0.18 s) at 22 m/s
    expect(gap).toBeNear(10 + 0.18 * 22, 1.5)
    expect(last.gap).toBeNear(gap, 1.5)
    uninstall()
  end)

  it("reads the road grip the game reports", function()
    install({ v = 10, grip = 0.5 })
    race()
    local last = run(3)
    expect(last.grip).toBeNear(0.5 * 0.95, 0.03)
    uninstall()
  end)

  it("drives without a grip reading or wheel data", function()
    install({ v = 10, grip = false, sensors = false })
    race()
    local last = run(5)
    expect(last.raceState).toBe("drive")
    expect(last.grip).toBeNil()
    expect(car.v > 20).toBe(true)
    expect(last.engineErrors).toBe(0)
    uninstall()
  end)

  it("eases the throttle when the driven wheels spin", function()
    install({ v = 10 })
    race()
    run(1)
    local free = inputs.throttle
    world.slip = 6 -- m/s of slip at the driven wheels
    for _ = 1, 20 do step() end
    expect(free > 0.5).toBe(true)
    expect(inputs.throttle < free * 0.5).toBe(true)
    uninstall()
  end)

  it("lets go of the pedals in the air", function()
    install({ v = 25 })
    race()
    run(1)
    world.gz = 2.0 -- the game's AI treats sensors.gz > 0.1 as off the ground
    for _ = 1, 30 do step() end
    expect(inputs.throttle).toBe(0)
    expect(inputs.brake).toBe(0)
    uninstall()
  end)

  it("reports a race driver fault as an abort and stops", function()
    install({ v = 0 })
    race()
    for i = 1, 60 * 6 do
      if i % 30 == 1 then glue.setCorridor(corridor()) end
      inputs.throttle = 0 -- a wall: the car never moves
      glue.updateGFX(DT)
      for _, chunk in ipairs(geChunks) do assert(loadstring(chunk))() end
      geChunks = {}
    end
    local last = telemetry[#telemetry].t
    expect(last.aborted).toBe(true)
    expect(last.abortReason).toBe("stuck")
    expect(last.mode).toBe("stop")
    uninstall()
  end)
end)

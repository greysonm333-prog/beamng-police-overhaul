-- Vehicle-side glue (pog_driver) against a fake vehicle VM: a kinematic bicycle car
-- driven by input.event, vanilla ai/electrics stubs, and a GE queue that runs the
-- telemetry chunks. Proves the wiring and safety paths; says nothing about the real engine.

local modfile = require("modfile")

local DT = 1 / 60
local WHEELBASE, MAX_WHEEL = 2.9, 0.55
local ACCEL, BRAKE = 6.0, 9.0   -- m/s^2 at full pedal

local car, inputs, aiCalls, geChunks, telemetry, glue, saved

local GLOBALS = { "obj", "input", "ai", "electrics", "extensions", "FILTER_PAD", "log", "pog_driver_control",
  "pog_police_drivers" }

local function install(opts)
  saved = {}
  for _, k in ipairs(GLOBALS) do saved[k] = rawget(_G, k) end
  car = { x = opts.x or 0, y = opts.y or 0, h = 0, v = opts.v or 0, id = 1001 }
  inputs = { steering = 0, throttle = 0, brake = 0, parkingbrake = 0 }
  aiCalls, geChunks, telemetry = {}, {}, {}
  _G.obj = {
    getID = function() return car.id end,
    getPosition = function() return { x = car.x, y = car.y, z = 0 } end,
    getDirectionVector = function() return { x = math.cos(car.h), y = math.sin(car.h), z = 0 } end,
    getVelocity = function() return { x = car.v * math.cos(car.h), y = car.v * math.sin(car.h), z = 0 } end,
    queueGameEngineLua = function(_, chunk) geChunks[#geChunks + 1] = chunk end,
  }
  _G.input = { event = function(name, value) inputs[name] = value end }
  _G.ai = {
    setMode = function(m) aiCalls[#aiCalls + 1] = m end,
    setSpeedMode = function() end, setSpeed = function() end, driveInLane = function() end,
    setTarget = function(n) aiCalls[#aiCalls + 1] = "target:" .. tostring(n) end,
    setTargetObjectID = function(id) aiCalls[#aiCalls + 1] = "targetId:" .. tostring(id) end,
  }
  _G.electrics = { values = {}, set_lightbar_signal = function(n) car.lightbar = n end,
    setLightsState = function(n) car.headlights = n end }
  _G.FILTER_PAD = 1
  _G.log = function() end
  _G.pog_driver_control = modfile("lua/vehicle/extensions/pog/driver/control.lua")
  _G.extensions = { load = function() end }
  _G.pog_police_drivers = { onTelemetry = function(id, t) telemetry[#telemetry + 1] = { id = id, t = t } end }
  glue = modfile("lua/vehicle/extensions/pog/driver.lua")
  glue.onExtensionLoaded()
end

local function uninstall()
  for _, k in ipairs(GLOBALS) do _G[k] = saved[k] end
end

-- One frame: physics from the current inputs (raw steering > 0 turns right), then the glue.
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

local seq = 0
local function target(x, y, v)
  seq = seq + 1
  return { seq = seq, rearX = x - 2.3, rearY = y, frontX = x + 2.3, frontY = y, fx = 1, fy = 0, vx = v, vy = 0,
    length = 4.6, width = 1.9, yawRate = 0, t = seq * DT }
end

describe("pog_driver glue", function()
  before_each(function() seq = 0 end)

  it("follows a target on a straight road and reports telemetry to GE", function()
    install({ x = -40, y = 1.0, v = 12 })
    expect(glue.configure({ unitId = 1001, cfgSeq = 1, length = 5, width = 2, front = 2.5, steerSign = -1 }))
      .toBe(true)
    expect(glue.command({ mode = "follow", gap = 10, cmdSeq = 1 })).toBe(true)
    local tx = 0
    for _ = 1, 60 * 25 do
      tx = tx + 15 * DT
      if seq % 2 == 0 then glue.setTarget(target(tx, 0, 15)) else seq = seq + 1 end
      step()
    end
    local last = telemetry[#telemetry].t
    expect(last.mode).toBe("follow")
    expect(last.cmdSeq).toBe(1)
    expect(math.abs(last.gapError) < 0.5).toBe(true)
    expect(math.abs(last.lateralError) < 0.3).toBe(true)
    expect(aiCalls[1]).toBe("disabled")
    uninstall()
  end)

  it("rejects malformed or out-of-order targets", function()
    install({})
    glue.configure({ unitId = 1, steerSign = -1 })
    expect(glue.setTarget({ seq = 1, rearX = 0 / 0 })).toBe(false)
    expect(glue.setTarget(target(10, 0, 0))).toBe(true)
    local old = target(20, 0, 0)
    old.seq = 0
    expect(glue.setTarget(old)).toBe(false)
    expect(glue.command({ mode = "teleport" })).toBe(false)
    uninstall()
  end)

  it("brakes when target updates stop", function()
    install({ v = 15 })
    glue.configure({ unitId = 1, steerSign = -1 })
    glue.command({ mode = "follow", gap = 10 })
    glue.setTarget(target(30, 0, 15))
    for _ = 1, 60 * 4 do step() end
    expect(car.v < 1).toBe(true)
    uninstall()
  end)

  it("hands the car to vanilla AI in aiTraffic and parks it on release", function()
    install({ v = 5 })
    glue.configure({ unitId = 1, steerSign = -1 })
    glue.command({ mode = "aiTraffic" })
    expect(aiCalls[#aiCalls]).toBe("traffic")
    glue.release()
    for _ = 1, 60 * 3 do step() end
    expect(glue.state().attached).toBe(false)
    expect(car.v).toBe(0)
    uninstall()
  end)

  it("drives vanilla AI to a road node (aiGoto) and after a vehicle (aiFollow)", function()
    install({ v = 5 })
    glue.configure({ unitId = 1, steerSign = -1 })
    glue.command({ mode = "aiGoto", node = "n42" })
    expect(aiCalls[#aiCalls - 1]).toBe("target:n42")
    expect(aiCalls[#aiCalls]).toBe("manual")
    glue.command({ mode = "aiGoto", node = "n43" }) -- same mode, new node: re-applied
    expect(aiCalls[#aiCalls - 1]).toBe("target:n43")
    glue.command({ mode = "aiFollow", targetId = 2002 })
    expect(aiCalls[#aiCalls - 1]).toBe("targetId:2002")
    expect(aiCalls[#aiCalls]).toBe("follow")
    glue.command({ mode = "aiChase", targetId = 2003 })
    expect(aiCalls[#aiCalls - 1]).toBe("targetId:2003")
    expect(aiCalls[#aiCalls]).toBe("chase")
    uninstall()
  end)

  it("switches the light bar and turns it off on release", function()
    install({ v = 0 })
    glue.configure({ unitId = 1, steerSign = -1 })
    glue.setLights(2)
    glue.setHeadlights(2)
    expect(car.lightbar).toBe(2)
    expect(car.headlights).toBe(2)
    glue.release()
    expect(car.lightbar).toBe(0)
    expect(car.headlights).toBe(0)
    uninstall()
  end)

  it("survives broken engine calls without raising", function()
    install({ v = 10 })
    _G.input.event = function() error("input broken") end
    glue.configure({ unitId = 1, steerSign = -1 })
    glue.command({ mode = "stop" })
    for _ = 1, 30 do step() end
    expect(telemetry[#telemetry].t.engineErrors > 0).toBe(true)
    uninstall()
  end)
end)

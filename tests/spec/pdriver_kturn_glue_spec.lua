-- Vehicle-side glue (pog_driver) in kturn mode against a fake vehicle VM with an arcade or a realistic gearbox:
-- the three-point turn's legs, reverse gear, the pedal swap. Proves the wiring against our model of the
-- gearbox; the real gearbox calls are [unverified] in the glue.

local modfile = require("modfile")

local DT = 1 / 60
local WHEELBASE, MAX_WHEEL, FRONT = 2.9, 0.6, 2.45
local ACCEL, BRAKE = 4.0, 8.0

local car, inputs, geChunks, telemetry, glue, saved, gearbox, shifts

local GLOBALS = { "obj", "input", "ai", "electrics", "extensions", "FILTER_PAD", "FILTER_AI", "log",
  "pog_driver_control", "pog_police_drivers", "controller" }

-- gearbox: "arcade" (brake held at a standstill selects reverse and swaps the pedals; throttle at a standstill
-- selects drive) or "realistic" (only shiftToGearIndex changes gear; throttle drives in either gear).
local function install(kind, halfWidth)
  saved = {}
  for _, k in ipairs(GLOBALS) do saved[k] = rawget(_G, k) end
  car = { x = 0, y = -halfWidth / 2, h = 0, v = 0, id = 1001, gear = 1, held = 0 }
  gearbox, shifts = kind, {}
  inputs = { steering = 0, throttle = 0, brake = 0, parkingbrake = 0 }
  geChunks, telemetry = {}, {}
  _G.obj = {
    getID = function() return car.id end,
    getPosition = function() return { x = car.x, y = car.y, z = 0 } end,
    getDirectionVector = function() return { x = math.cos(car.h), y = math.sin(car.h), z = 0 } end,
    getVelocity = function() return { x = car.v * math.cos(car.h), y = car.v * math.sin(car.h), z = 0 } end,
    queueGameEngineLua = function(_, chunk) geChunks[#geChunks + 1] = chunk end,
  }
  _G.input = { event = function(name, value) inputs[name] = value end }
  _G.ai = { setMode = function() end, setSpeedMode = function() end, setSpeed = function() end,
    driveInLane = function() end, setTarget = function() end, setTargetObjectID = function() end }
  _G.electrics = { values = setmetatable({}, { __index = function(_, k)
    if k == "gearIndex" then return car.gear end
  end }), set_lightbar_signal = function() end, setLightsState = function() end }
  _G.controller = { mainController = { gearboxBehavior = kind,
    shiftToGearIndex = function(i) shifts[#shifts + 1] = i; car.gear = i end } }
  _G.FILTER_PAD, _G.FILTER_AI, _G.log = 1, "FILTER_AI", function() end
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
  local thr, brk = inputs.throttle or 0, inputs.brake or 0
  local stopped = math.abs(car.v) < 0.05
  if gearbox == "arcade" and stopped then
    if brk > 0.5 and thr == 0 and car.gear > 0 then
      car.held = car.held + DT
      if car.held > 0.3 then car.gear, car.held = -1, 0 end
    elseif thr > 0.5 and brk == 0 and car.gear < 0 then
      car.gear = 1
    else
      car.held = 0
    end
  end
  local go, stop = thr, brk
  if gearbox == "arcade" and car.gear < 0 then go, stop = brk, thr end
  if (inputs.parkingbrake or 0) > 0.5 then stop = 1 end
  local dir = car.gear < 0 and -1 or 1
  car.v = car.v + dir * go * ACCEL * DT
  local b = math.min(math.abs(car.v), stop * BRAKE * DT)
  car.v = car.v - (car.v > 0 and b or -b)
  local wheel = -(inputs.steering or 0) * MAX_WHEEL
  car.h = car.h + car.v / WHEELBASE * math.tan(wheel) * DT
  car.x, car.y = car.x + car.v * math.cos(car.h) * DT, car.y + car.v * math.sin(car.h) * DT
  glue.updateGFX(DT)
  for _, chunk in ipairs(geChunks) do assert(loadstring(chunk))() end
  geChunks = {}
end

local function kturn(halfWidth)
  glue.configure({ unitId = 7, cfgSeq = 1, length = 4.9, width = 1.9, front = FRONT, steerSign = -1 })
  return glue.command({ mode = "kturn", cmdSeq = 1, ax = 0, ay = 0, ex = 1, ey = 0, halfWidth = halfWidth })
end

local function runUntilDone(seconds)
  for _ = 1, math.floor(seconds / DT) do
    step()
    local last = telemetry[#telemetry]
    if last and last.t.kturnResult then return last.t end
  end
  return telemetry[#telemetry] and telemetry[#telemetry].t
end

describe("pog_driver glue: three-point turn", function()
  it("turns round on a 9 m road with an arcade gearbox (brake held for reverse, pedals swapped)", function()
    install("arcade", 4.5)
    expect(kturn(4.5)).toBe(true)
    local t = runUntilDone(30)
    expect(t.kturnResult).toBe("done")
    expect(t.kturnLegs >= 3).toBe(true)
    expect(math.cos(car.h) < -0.9).toBe(true)
    expect(#shifts).toBe(0)
    uninstall()
  end)

  it("turns round with a realistic gearbox by asking for reverse and drive", function()
    install("realistic", 4.5)
    kturn(4.5)
    local t = runUntilDone(30)
    expect(t.kturnResult).toBe("done")
    expect(shifts[1]).toBe(-1)
    expect(shifts[2]).toBe(1)
    uninstall()
  end)

  it("refuses a kturn without its road", function()
    install("arcade", 4.5)
    glue.configure({ unitId = 7, cfgSeq = 1, length = 4.9, width = 1.9, front = FRONT, steerSign = -1 })
    expect(glue.command({ mode = "kturn", ax = 0, ay = 0, ex = 1, ey = 0 })).toBe(false)
    uninstall()
  end)
end)

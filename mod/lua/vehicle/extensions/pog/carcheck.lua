-- pog_carcheck: vehicle-side driver of the self-test's car check (vehicle VM of the car being measured).
--
-- Loaded by the GE subsystem pog_selftest_carcheck into a car it spawned for the check:
--   if not pog_carcheck then extensions.load("pog_carcheck") end
--   pog_carcheck.hold()                 -- brakes on while the car settles after the spawn
--   pog_carcheck.start({ route = { x1, y1, z1, ... }, report = "pog_selftest_carcheck.onTelemetry" })
--   pog_carcheck.stop()                 -- brake to a stop now
-- Every graphics frame it drives the car with pog_lib/car_check (full throttle along the route, pure-pursuit
-- steering, lift for a curve only when the road demands it, stop before the route ends) and reports to GE at
-- 10 Hz: report(vehId, { s, lat, v, thr, brk, full, st, why (stop reason), sign, flip, n, err }).
--
-- Engine calls: obj:getPosition / getDirectionVector / getVelocity, obj:getID, obj:queueGameEngineLua
-- [verified M0]; input.event(name, value, FILTER_AI) [the race driver's inputs: used in game since PR 30, its
-- value read from the game's inputFilters.lua 0.40.6]; ai.setMode("disabled") [verified M0].
-- luacheck: read globals obj input ai FILTER_AI

local CC = require("pog_lib/car_check")

local M = {}

local TELEMETRY_INTERVAL = 0.1   -- s between reports to GE (10 Hz)
local AI_FILTER_FALLBACK = "FILTER_AI" -- FILTER_AI's value (game Lua 0.40.6 inputFilters.lua:11)
local MAX_PLAUSIBLE_SPEED = 150  -- m/s; faster readings are garbage (M0 bug 5)

local state = { driver = nil, report = nil, holding = false, timer = 0, frames = 0, errors = 0, lastError = nil }

local function filter() return rawget(_G, "FILTER_AI") or AI_FILTER_FALLBACK end

local function send(steer, throttle, brake, parkingbrake)
  local ok, err = pcall(function()
    local f = filter()
    input.event("steering", steer, f)
    input.event("throttle", throttle, f)
    input.event("brake", brake, f)
    input.event("parkingbrake", parkingbrake, f)
  end)
  if not ok then
    state.errors = state.errors + 1
    state.lastError = tostring(err)
  end
end

local function myId()
  local ok, id = pcall(function() return obj:getID() end)
  return ok and tonumber(id) or -1
end

local function pose()
  local ok, p = pcall(function()
    local pos, dir, vel = obj:getPosition(), obj:getDirectionVector(), obj:getVelocity()
    return { pos = { x = pos.x, y = pos.y, z = pos.z }, dir = { x = dir.x, y = dir.y, z = dir.z },
      speed = math.sqrt(vel.x * vel.x + vel.y * vel.y) }
  end)
  if not ok or p.speed ~= p.speed or p.speed > MAX_PLAUSIBLE_SPEED then return nil end
  return p
end

local function num(v)
  if v ~= v or v == math.huge or v == -math.huge then return "0" end
  return string.format("%.3f", v)
end

local function report(out, p)
  if not state.report then return end
  local d = state.driver
  local chunk = string.format(
    "%s(%d,{s=%s,lat=%s,v=%s,thr=%s,brk=%s,full=%s,st=%q,why=%q,sign=%d,flip=%s,n=%d,err=%d})",
    state.report, myId(), num(out.s), num(out.lat), num(p.speed), num(out.throttle), num(out.brake),
    tostring(out.full == true), out.state, d.stopReason or "", d.sign, tostring(d.flipped), state.frames,
    state.errors)
  pcall(function() obj:queueGameEngineLua(chunk) end)
end

--- Brakes on and the vanilla AI off while the car settles after its spawn.
function M.hold()
  pcall(function() ai.setMode("disabled") end)
  state.holding, state.driver = true, nil
  send(0, 0, 1, 1)
end

--- Start the run. t = { route = flat x, y, z list, report = "module.fn" in GE, vMax, aBrake }.
function M.start(t)
  local d, err = CC.newDriver(type(t) == "table" and t.route or nil, { vMax = t and t.vMax, aBrake = t and t.aBrake })
  if not d then
    state.lastError = err
    return false
  end
  pcall(function() ai.setMode("disabled") end)
  state.driver, state.holding, state.timer, state.frames = d, false, 0, 0
  state.report = type(t.report) == "string" and t.report or nil
  return true
end

--- Brake to a stop now.
function M.stop()
  if state.driver then CC.stop(state.driver, "asked") else send(0, 0, 1, 1) end
end

function M.updateGFX(dt)
  local d = state.driver
  if not d then
    if state.holding then send(0, 0, 1, 1) end
    return
  end
  local p = pose()
  if not p then return end
  local out = CC.drive(d, p, dt or 0)
  send(out.steer, out.throttle, out.brake, out.parkingbrake)
  state.frames = state.frames + 1
  state.timer = state.timer + (dt or 0)
  if state.timer >= TELEMETRY_INTERVAL or out.state == "done" then
    state.timer = 0
    report(out, p)
  end
  if out.state == "done" then
    state.driver, state.holding = nil, true -- parked: brakes stay on until the car is removed
  end
end

function M.status()
  local d = state.driver
  return { running = d ~= nil, state = d and d.state, sign = d and d.sign, flipped = d and d.flipped,
    frames = state.frames, errors = state.errors, lastError = state.lastError }
end

function M.onExtensionUnloaded()
  if state.driver or state.holding then send(0, 0, 0, 0) end
  state.driver, state.holding = nil, false
end

return M

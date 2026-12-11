-- pog_driver: vehicle-side glue of the police driver (vehicle VM, one per police car).
--
-- Loaded into a police car by the GE subsystem pog_police_drivers with
--   pog_adapter.queueLua(id, 'extensions.load("pog_driver")')
-- and then driven only through these calls (pog_adapter.callVehicleExtension):
--   pog_driver.configure(t)   own dims, settings, tuning overrides, known steering sign
--   pog_driver.command(t)     { mode, gap, side, along, speedCap, cmdSeq }
--   pog_driver.setTarget(t)   target pose, ~30 Hz while a target mode is active
--   pog_driver.release()      brake to a stop, park, go quiet
-- The control law lives in pog_driver_control (driver/control.lua, pure). This file
-- reads the car's own pose, runs the controller every graphics frame (updateGFX; M0
-- measured ~130 Hz and 0.2 ms per step), applies the inputs, and reports telemetry to
-- GE at 5 Hz: pog_police_drivers.onTelemetry(vehId, {...}), built only from numbers,
-- booleans and identifier strings (pog_driver_control.encode).
--
-- Engine calls (see docs/driver.md, API assumptions):
--   [verified in M0]  extensions.load in the vehicle VM, updateGFX hook, obj:getID,
--                     obj:getPosition, obj:getDirectionVector, obj:getVelocity,
--                     obj:queueGameEngineLua, input.event(name, value, FILTER_PAD),
--                     ai.setMode("disabled")
--   [unverified]      ai.setMode("traffic"), ai.setSpeedMode("limit") / ai.setSpeed in
--                     traffic mode (M0 used them in "follow" mode only), the onReset hook,
--                     electrics.values.steering_input (diagnostic only)
-- Every engine call is guarded; a failure is counted and reported, never raised.

--   [unverified]      race mode (read in the game's own vehicle Lua 0.40.6, not yet run by us):
--                     input.event(name, value, "FILTER_AI") (ai.lua:437, input.lua:642: steering only
--                     rate-capped, pedals unfiltered), obj:getStaticFrictionCoef() (ai.lua:5208),
--                     wheels.wheels[i].lastSlip / .downForceRaw / .isPropulsed / .isBroken and
--                     sensors.gz <= 0.1 = on the ground (ai.lua:538-565)
-- luacheck: read globals FILTER_PAD FILTER_AI sensors wheels thrusters

local M = {}

local RB = require("pog_lib/rubber_band")

local CONTROL_EXT = "pog_driver_control"
local TELEMETRY_INTERVAL = 0.2    -- s between telemetry messages to GE (5 Hz)
local PAD_FILTER_FALLBACK = 1     -- FILTER_PAD's value (atlas 0.40.5 inputFilters.lua) if the global is missing
local AI_FILTER_FALLBACK = "FILTER_AI" -- FILTER_AI's value (game Lua 0.40.6 inputFilters.lua:11)
local AIRBORNE_GZ = 0.1           -- m/s^2; the game's AI treats sensors.gz above this as off the ground
local MAX_PLAUSIBLE_SPEED = 150   -- m/s; faster readings are garbage (M0 bug 5), same limit as pog_adapter
local TELEPORT_MARGIN = 10        -- m; a frame-to-frame jump this much beyond speed * dt is a teleport
local MAX_TARGET_EXTRAPOLATION = 0.5 -- s; never extrapolate a target pose further than this
local DEFAULT_DIMS = { length = 5.0, width = 2.0 } -- m, if configure sends none (GE warns about it)

local ctl = nil                   -- controller state (nil until configure)
local attached = false            -- configured and not yet released to quiet
local unitId = nil                -- GE-side unit id, echoed in telemetry
local cfgSeq, cmdSeq = 0, 0       -- last configure / command sequence numbers, echoed as acks
local aiMode = nil                -- vanilla AI mode we last set
local lights = 0                  -- light bar state we last set
local headlights = nil            -- headlight state we last set (nil: never touched)
local knownSteerSign = nil        -- probe result, kept for later configures in this VM
local inputsSent = false          -- the idle hand-off write has been made

local target = nil                -- latest target pose from GE
local targetAge = math.huge       -- s since it arrived
local targetSeq = -1              -- its sequence number
local badTargets = 0              -- rejected setTarget calls
local corridorSeq = -1            -- sequence number of the last corridor taken (race mode)
local badCorridors = 0            -- rejected setCorridor calls
local raceInputsPad = false       -- configure{raceInputs = "pad"}: race inputs through the pad filter too

local prevPos, prevHeading = nil, nil
local yawRate = 0
local invalidSamples, engineErrors = 0, 0
local lastError = nil             -- identifier of the last problem, for telemetry
local loopCount, loopTime, computeMs = 0, 0, 0
local telemetryTimer = 0
local lastOut = nil

local function C()
  return rawget(_G, CONTROL_EXT)
end

-- The input filter for our inputs: the pad filter (smoothed, [verified M0]) or, for race mode, the one the
-- game's own AI uses (steering rate-capped only, pedals as sent, no steering assistance on top).
local function filterValue(kind)
  if kind == "ai" and not raceInputsPad then
    return rawget(_G, "FILTER_AI") or AI_FILTER_FALLBACK
  end
  return rawget(_G, "FILTER_PAD") or PAD_FILTER_FALLBACK
end

local function myId()
  local ok, id = pcall(function() return obj:getID() end)
  return ok and tonumber(id) or -1
end

local function fail(reason)
  engineErrors = engineErrors + 1
  lastError = reason
end

local function sendInputs(steer, throttle, brake, parkingbrake, kind)
  local ok = pcall(function()
    local f = filterValue(kind)
    input.event("steering", steer, f)
    input.event("throttle", throttle, f)
    input.event("brake", brake, f)
    input.event("parkingbrake", parkingbrake, f)
  end)
  if not ok then
    fail("inputEvent")
  end
  return ok
end

-- [verified M0] ai.setMode, ai.setSpeedMode, ai.setSpeed, ai.driveInLane, ai.setTarget(node) with
-- ai.setMode("manual") (target set first), ai.setTargetObjectID. [unverified] ai.setMode("follow")
-- as a pursuit driver at speed.
local function setAi(mode, cmd)
  local speedCap = cmd and cmd.speedCap
  local hot = cmd and cmd.hot           -- pursuit: no speed limit, whole road (racing line)
  local ok = pcall(function()
    if mode == "manual" then
      -- [atlas 0.40.5 vehicle/ai] speed modes: "limit" = drive up to setSpeed, "legal" = road limits,
      -- "off" = no limit.
      if speedCap then
        ai.setSpeedMode("limit")
        ai.setSpeed(speedCap)
      else
        ai.setSpeedMode(hot and "off" or "legal")
      end
      ai.driveInLane(hot and "off" or "on")
      ai.setTarget(cmd.node)
      ai.setMode("manual")
    elseif mode == "follow" or mode == "chase" then
      -- [unverified] "chase" is a documented vanilla AI mode (documentation.beamng.com/tutorials/ai), target
      -- set like follow.
      ai.setSpeedMode(speedCap and "limit" or "off")
      if speedCap then ai.setSpeed(speedCap) end
      ai.setTargetObjectID(cmd.targetId)
      ai.setMode(mode)
    else
      ai.setMode(mode)
      if mode == "traffic" and speedCap then
        ai.setSpeedMode("limit")
        ai.setSpeed(speedCap)
      end
    end
  end)
  if ok and cmd and cmd.aggression and mode ~= "traffic" and mode ~= "disabled" then
    -- [unverified] ai.setAggression (0.3 normal .. 1 limit of grip; atlas 0.40.5). Applied after setMode,
    -- which re-initialises the AI. Kept separate so a missing function does not undo the mode.
    if not pcall(function() ai.setAggression(cmd.aggression) end) then
      fail("aiAggression")
    end
  end
  if ok and mode ~= "traffic" and mode ~= "disabled" then
    pcall(function() ai.setAvoidCars("on") end) -- [unverified] steer around traffic in manual mode too
  end
  if ok then
    aiMode = mode
  else
    fail("aiSetMode")
  end
  return ok
end

local function toGE(chunk)
  local ok = pcall(function() obj:queueGameEngineLua(chunk) end)
  if not ok then
    fail("queueGameEngineLua")
  end
end

-- Apply the vanilla AI mode and the one-off input write a mode needs on entry.
local function enterMode(mode, cmd)
  local spec = C().MODES[mode]
  if not spec.drives then
    -- Hand-off: zero our inputs once, before vanilla AI takes over, so neither the
    -- driverless car nor the AI inherits a pedal; a parked car keeps its parking brake.
    sendInputs(0, 0, 0, (ctl and ctl.parked) and 1 or 0)
  end
  inputsSent = not spec.drives
  -- AI modes with parameters are re-applied on every command (GE only sends on change).
  local parametric = mode == "aiGoto" or mode == "aiFollow" or mode == "aiChase"
    or (mode == "aiTraffic" and cmd and cmd.speedCap)
  if spec.ai ~= aiMode or parametric then
    setAi(spec.ai, cmd)
  end
end

local function resetStream()
  target, targetAge, targetSeq = nil, math.huge, -1
  corridorSeq = -1
  prevPos, prevHeading, yawRate = nil, nil, 0
  lastOut = nil
end

-- Engine hook: extension loaded. Make sure the pure controller is available.
function M.onExtensionLoaded()
  if not C() then
    pcall(function() extensions.load(CONTROL_EXT) end)
  end
  if not C() then
    lastError = "controlMissing"
  end
end

--- Configure (or re-configure) this car. t = { cfgSeq, unitId, length, width, front,
-- maxSpeed, raceMaxSpeed, followGap, lateralGap, steerProbe, steerSign (+1/-1 if known),
-- tuning = { <pog_driver_control.DEFAULTS key> = value },
-- raceTuning = { <pog_lib/race_driver DEFAULTS key> = value }, raceInputs = "pad" (race inputs through
-- the pad filter instead of the AI one) }. Resets the controller to idle.
function M.configure(t)
  local Ctl = C()
  if not Ctl or type(t) ~= "table" then
    lastError = Ctl and "badConfigure" or "controlMissing"
    return false
  end
  local overrides = {}
  if type(t.tuning) == "table" then
    for k, v in pairs(t.tuning) do
      overrides[k] = v
    end
  end
  for _, key in ipairs({ "maxSpeed", "raceMaxSpeed", "followGap", "lateralGap", "steerProbe" }) do
    if t[key] ~= nil then
      overrides[key] = t[key]
    end
  end
  ctl = Ctl.new(overrides, type(t.raceTuning) == "table" and t.raceTuning or nil)
  raceInputsPad = t.raceInputs == "pad"
  if not Ctl.setOwnDims(ctl, { length = t.length or DEFAULT_DIMS.length, width = t.width or DEFAULT_DIMS.width,
    front = t.front }) then
    lastError = "badDims"
  end
  Ctl.setSteerSign(ctl, t.steerSign or knownSteerSign)
  unitId = tonumber(t.unitId)
  cfgSeq = tonumber(t.cfgSeq) or 0
  cmdSeq = 0
  attached = true
  resetStream()
  telemetryTimer = TELEMETRY_INTERVAL -- report (and ack) on the next frame
  enterMode("idle")
  return true
end

--- Change mode. t = { mode, gap, side, along, speedCap, cmdSeq }. Unknown or invalid
-- commands are refused (telemetry: lastError = "badCommand"); the car keeps its mode.
function M.command(t)
  local Ctl = C()
  if not ctl or not Ctl or type(t) ~= "table" then
    lastError = "notConfigured"
    return false
  end
  local ok = Ctl.setMode(ctl, t)
  if not ok then
    lastError = "badCommand"
    return false
  end
  cmdSeq = tonumber(t.cmdSeq) or cmdSeq
  attached = true
  enterMode(ctl.mode, ctl.cmd)
  return true
end

local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local TARGET_FIELDS = { "rearX", "rearY", "fx", "fy", "vx", "vy", "length", "width" }

--- Latest target pose. t = { seq, rearX, rearY, frontX, frontY, fx, fy, vx, vy, length,
-- width, yawRate, t }. Rejected if a field is not a finite number or seq is old.
function M.setTarget(t)
  if type(t) ~= "table" then
    badTargets = badTargets + 1
    return false
  end
  for _, key in ipairs(TARGET_FIELDS) do
    if not finite(t[key]) then
      badTargets = badTargets + 1
      return false
    end
  end
  local seq = tonumber(t.seq) or 0
  if seq <= targetSeq then
    return false -- duplicate or out of order
  end
  target = {
    rearX = t.rearX, rearY = t.rearY, fx = t.fx, fy = t.fy, vx = t.vx, vy = t.vy,
    length = t.length, width = t.width, yawRate = finite(t.yawRate) and t.yawRate or 0,
  }
  targetSeq = seq
  targetAge = 0
  return true
end

--- Headlights: 0 off, 1 low beam, 2 high beam. [unverified: electrics.setLightsState, atlas 0.40.5]
function M.setHeadlights(n)
  n = tonumber(n)
  if n ~= 0 and n ~= 1 and n ~= 2 then
    lastError = "badHeadlights"
    return false
  end
  local ok = pcall(function() electrics.setLightsState(n) end)
  if ok then
    headlights = n
  else
    fail("headlights")
  end
  return ok
end

--- Light bar: 0 off, 1 lights, 2 lights and siren. [verified M0: electrics.set_lightbar_signal (snake case)]
function M.setLights(n)
  n = tonumber(n)
  if n ~= 0 and n ~= 1 and n ~= 2 then
    lastError = "badLights"
    return false
  end
  local ok = pcall(function() electrics.set_lightbar_signal(n) end)
  if ok then
    lights = n
  else
    fail("lightbar")
  end
  return ok
end

--- Hand the car back: brake to a standstill, set the parking brake, go idle and stop
-- reporting (the final telemetry says attached = false).
function M.release()
  if not ctl or not C() then
    return false
  end
  C().release(ctl)
  enterMode(ctl.mode)
  if lights ~= 0 then
    M.setLights(0)
  end
  if headlights and headlights ~= 0 then
    M.setHeadlights(0)
  end
  if not C().MODES[ctl.mode].drives then
    attached = false
  end
  telemetryTimer = TELEMETRY_INTERVAL
  return true
end

local function vec(v)
  return v.x, v.y
end

--- Race mode: the road ahead from GE. t = { seq, flat = { x, y, z, roomLeft, roomRight, speedCap, ... }
-- (6 numbers per centre point), obstacles = { { x, y, vx, vy, length, width }, ... }, vEnd = speed
-- allowed at its end }. Refused (and counted, telemetry badCorridors) when malformed; dropped when
-- older than the last one or when the car is not in race mode.
function M.setCorridor(t)
  local Ctl = C()
  if not ctl or not Ctl then
    return false
  end
  if type(t) ~= "table" then
    badCorridors = badCorridors + 1
    return false
  end
  local seq = tonumber(t.seq) or 0
  if seq <= corridorSeq then
    return false
  end
  local ok, why = Ctl.setCorridor(ctl, t.flat, { obstacles = t.obstacles, vEnd = t.vEnd, boost = t.boost })
  if not ok then
    if why == "bad corridor" then
      badCorridors = badCorridors + 1
    end
    return false
  end
  corridorSeq = seq
  return true
end

-- Race mode's extra readings, each optional (the race driver copes without): the tyre-road friction
-- under the car, wheel slip (m/s; load-weighted mean of all wheels, and the worst driven wheel) and
-- whether the car is off the ground. The same reads the game's AI makes. [unverified in game]
local function raceSensors(inp)
  pcall(function()
    local mu = obj:getStaticFrictionCoef()
    if finite(mu) and mu > 0 then inp.grip = mu end
  end)
  pcall(function()
    inp.airborne = sensors.gz > AIRBORNE_GZ
    local list = wheels.wheels
    local total, load, driven = 0, 0, 0
    local i = 0
    while list[i] do
      local w = list[i]
      if not w.isBroken and finite(w.lastSlip) then
        local down = finite(w.downForceRaw) and math.max(0, w.downForceRaw) or 1
        total, load = total + w.lastSlip * down, load + down
        if w.isPropulsed then driven = math.max(driven, w.lastSlip) end
      end
      i = i + 1
    end
    if load > 0 then
      inp.wheelSlip, inp.driveSlip = total / load, driven
    end
  end)
end

-- Three-point turn gears (pog_lib/kturn.pedals). [unverified: electrics.values.gearIndex (< 0 reverse) and
-- controller.mainController.gearboxBehavior ("arcade" | "realistic"), atlas 0.40.5 vehicleController; arcade
-- selecting reverse when the brake is held at a standstill and then swapping the pedals (the game's own AI
-- reverses that way); controller.mainController.shiftToGearIndex(i) for other gearboxes]
local kturnGear = { swapped = nil, pushFor = 0 }
local KT_SWAP_TEST_S = 0.8        -- s of reverse pedal without moving back before the pedal swap is flipped

local function kturnPedals(out, speed, along, dt)
  local gear = { index = 1, arcade = true, swapped = kturnGear.swapped }
  pcall(function()
    local gi = electrics.values.gearIndex
    if finite(gi) then gear.index = gi end
  end)
  pcall(function()
    local beh = controller.mainController.gearboxBehavior
    if type(beh) == "string" then gear.arcade = beh == "arcade" end
  end)
  local want = out.kturnWant
  local p = C().kturnPedals(want, gear, speed)
  if p.shift then
    pcall(function() controller.mainController.shiftToGearIndex(p.shift) end)
  end
  -- Reverse with a pedal that does not move it back: the guess about the swap was wrong; try the other one.
  if gear.index < 0 and want.dir < 0 and want.go > 0 and along > -0.2 then
    kturnGear.pushFor = kturnGear.pushFor + dt
    if kturnGear.pushFor >= KT_SWAP_TEST_S then
      kturnGear.swapped = kturnGear.swapped == false -- assumed swapped (nil) -> not; not -> swapped
      kturnGear.pushFor = 0
    end
  else
    kturnGear.pushFor = 0
  end
  out.throttle, out.brake, out.parkingbrake = p.throttle, p.brake, p.parkingbrake
  out.gearIndex = gear.index
end

-- Rubber band (pog_lib/rubber_band; Greyson's pick 2026-12-11): a far-behind cop in race mode is pushed forward
-- while on the throttle and down into the road. [unverified: thrusters.applyAccel(accel, dt) (atlas 0.40.5
-- vehicle/thrusters.md: an acceleration in m/s2 on the node cluster of the ref node for dt s, renewed every
-- frame here), obj:getDirectionVectorUp]
local boostState = { applied = 0, errors = 0 }

local function rubberBand(out, pose, inp, dt)
  local meta = ctl.mode == "race" and out.drive and ctl.race and ctl.race.meta
  local boost = meta and meta.boost or 0
  if boost <= 0 then
    boostState.applied = 0
    return
  end
  local ok, err = pcall(function()
    local f, u = obj:getDirectionVector(), obj:getDirectionVectorUp()
    local a = RB.accel(boost, { fx = f.x, fy = f.y, fz = f.z, ux = u.x, uy = u.y, uz = u.z,
      throttle = out.throttle, brake = out.brake, airborne = inp.airborne,
      speed = pose.vx * pose.fx + pose.vy * pose.fy, maxSpeed = ctl.race.cfg.maxSpeed })
    if a then
      thrusters.applyAccel(vec3(a.x, a.y, a.z), dt)
    end
  end)
  if ok then
    boostState.applied = boost
  else
    boostState.applied = 0
    boostState.errors = boostState.errors + 1
    lastError = "rubberBand"
    if boostState.errors == 1 then
      pcall(function() log("E", "pog.driver", "rubber band failed: " .. tostring(err)) end)
    end
  end
end

-- Own pose: front-bumper centre, unit heading, velocity, speed. nil if unreadable.
local function ownPose()
  local ok, pose = pcall(function()
    local px, py = vec(obj:getPosition())
    local dx, dy = vec(obj:getDirectionVector())
    local vx, vy = vec(obj:getVelocity())
    return { px = px, py = py, dx = dx, dy = dy, vx = vx, vy = vy }
  end)
  if not ok or not finite(pose.px) or not finite(pose.py) or not finite(pose.dx) or not finite(pose.dy) then
    return nil
  end
  local Ctl = C()
  local fx, fy, len = Ctl.unit(pose.dx, pose.dy)
  if len == 0 then
    return nil
  end
  local vx, vy = finite(pose.vx) and pose.vx or 0, finite(pose.vy) and pose.vy or 0
  local front = ctl.own.front
  return {
    x = pose.px + fx * front, y = pose.py + fy * front, fx = fx, fy = fy, vx = vx, vy = vy,
    speed = math.sqrt(vx * vx + vy * vy), refX = pose.px, refY = pose.py,
  }
end

-- Target pose extrapolated by its age (a 30 Hz stream feeding a ~130 Hz loop).
local function extrapolatedTarget()
  if not target then
    return nil
  end
  local age = math.min(targetAge, MAX_TARGET_EXTRAPOLATION)
  local h = C().heading(target.fx, target.fy) + target.yawRate * age
  return {
    rearX = target.rearX + target.vx * age, rearY = target.rearY + target.vy * age,
    fx = math.cos(h), fy = math.sin(h), vx = target.vx, vy = target.vy,
    length = target.length, width = target.width, yawRate = target.yawRate,
  }
end

local function sendTelemetry()
  local t = {
    unitId = unitId, cfgSeq = cfgSeq, cmdSeq = cmdSeq, targetSeq = targetSeq, attached = attached,
    loopHz = loopTime > 0 and loopCount / loopTime or 0, computeMs = computeMs,
    targetAge = targetAge < math.huge and targetAge or -1, badTargets = badTargets,
    corridorSeq = corridorSeq, badCorridors = badCorridors,
    invalidSamples = invalidSamples, engineErrors = engineErrors, lastError = lastError, aiMode = aiMode,
    lights = lights, headlights = headlights, boost = boostState.applied, boostErrors = boostState.errors,
  }
  if ctl then
    t.mode, t.probe, t.steerSign = ctl.mode, ctl.probe.state, ctl.inputForLeft
    t.aborted, t.abortReason, t.parked = ctl.aborted, ctl.abortReason, ctl.parked
    local d = ctl.abortDetail -- numbers only: encode() drops free text
    if d then
      t.abortErr, t.abortS, t.abortY, t.abortHeadingDeg = d.err, d.s, d.y, d.headingDeg
      t.abortSpeed, t.abortTrail = d.speed, d.trail
    end
  end
  if lastOut then
    t.gapError, t.lateralError, t.stale = lastOut.gapError, lastOut.lateralError, lastOut.stale
    t.steer, t.throttle, t.brake, t.parkingbrake = lastOut.steer, lastOut.throttle, lastOut.brake, lastOut.parkingbrake
    t.speed, t.speedCmd = lastOut.speed, lastOut.speedCmd
    t.pitPhase, t.pitResult = lastOut.pitPhase, lastOut.pitResult
    t.raceState, t.gap, t.remaining = lastOut.raceState, lastOut.gap, lastOut.remaining
    t.grip, t.gripScale = lastOut.grip, lastOut.gripScale
    t.kturnPhase, t.kturnLegs, t.kturnResult = lastOut.kturnPhase, lastOut.kturnLegs, lastOut.kturnResult
    t.kturnWhy = lastOut.kturnWhy
    t.gearIndex = lastOut.gearIndex
  end
  local okE, echo = pcall(function() return electrics.values.steering_input end)
  if okE and finite(echo) then
    t.steerEcho = echo
  end
  toGE(string.format("if pog_police_drivers then pog_police_drivers.onTelemetry(%d,%s) end", myId(), C().encode(t)))
  loopCount, loopTime, computeMs = 0, 0, 0
end

-- Remember the probe result for this car (survives re-configures in this VM).
local function rememberSign()
  if ctl.probe.state == C().PROBE.done then
    knownSteerSign = ctl.inputForLeft
  end
end

local function controlStep(dt)
  local Ctl = C()
  local pose = ownPose()
  if not pose then
    fail("ownPose")
    return
  end
  -- Reject garbage samples (M0 bug 5: the first velocity after a teleport can read
  -- ~98,000 m/s) and detect teleports, which invalidate everything position-based.
  if pose.speed > MAX_PLAUSIBLE_SPEED then
    invalidSamples = invalidSamples + 1
    return
  end
  if prevPos then
    local jump = math.sqrt((pose.refX - prevPos.x) ^ 2 + (pose.refY - prevPos.y) ^ 2)
    if jump > pose.speed * dt + TELEPORT_MARGIN then
      Ctl.onTeleport(ctl)
      prevHeading = nil
    end
  end
  prevPos = { x = pose.refX, y = pose.refY }
  local heading = Ctl.heading(pose.fx, pose.fy)
  yawRate = prevHeading and Ctl.yawRate(prevHeading, heading, dt) or 0
  prevHeading = heading
  pose.yawRate = yawRate

  local t0 = os.clock()
  local inp = { police = pose, target = extrapolatedTarget(), targetAge = targetAge }
  if ctl.mode == "race" then
    raceSensors(inp)
  end
  local out = Ctl.update(ctl, inp, dt)
  if out.kturnWant then
    kturnPedals(out, pose.speed, pose.vx * pose.fx + pose.vy * pose.fy, dt)
  else
    kturnGear.swapped, kturnGear.pushFor = nil, 0
  end
  rubberBand(out, pose, inp, dt)
  computeMs = math.max(computeMs, (os.clock() - t0) * 1000)
  out.speed = pose.speed
  lastOut = out
  rememberSign()
  if out.drive then
    sendInputs(out.steer, out.throttle, out.brake, out.parkingbrake, out.filter)
  elseif not inputsSent then
    enterMode(ctl.mode, ctl.cmd)
  end
  if out.released then
    enterMode("idle")
    attached = false
    telemetryTimer = TELEMETRY_INTERVAL
  end
end

--- Engine hook: every graphics frame in the vehicle VM.
function M.updateGFX(dt)
  if not ctl or type(dt) ~= "number" or dt <= 0 then
    return
  end
  local wasAttached = attached
  targetAge = targetAge + dt
  if attached then
    loopCount, loopTime = loopCount + 1, loopTime + dt
    local ok, err = pcall(controlStep, dt)
    if not ok then
      -- A bug in the controller must not leave a pedal pressed.
      lastError = "controlStep"
      engineErrors = engineErrors + 1
      sendInputs(0, 0, 0, 1)
      pcall(function() log("E", "pog.driver", "control step failed: " .. tostring(err)) end)
      C().release(ctl)
    end
  end
  if wasAttached then
    telemetryTimer = telemetryTimer + dt
    if telemetryTimer >= TELEMETRY_INTERVAL then
      telemetryTimer = 0
      sendTelemetry()
    end
  end
end

--- Engine hook: vehicle reset (I key, recovery). The car jumped: re-latch everything.
function M.onReset()
  if ctl and C() then
    C().onTeleport(ctl)
  end
  prevPos, prevHeading = nil, nil
end

--- Engine hook: release the controls if the extension is unloaded while driving.
function M.onExtensionUnloaded()
  if attached then
    if aiMode ~= nil and aiMode ~= "disabled" then
      setAi("disabled")
    end
    if lights ~= 0 then
      M.setLights(0)
    end
    if headlights and headlights ~= 0 then
      M.setHeadlights(0)
    end
    sendInputs(0, 0, 0, 1)
  end
  attached = false
end

--- Test and debug view of the glue state.
function M.state()
  return { attached = attached, mode = ctl and ctl.mode, cfgSeq = cfgSeq, cmdSeq = cmdSeq, aiMode = aiMode,
    targetSeq = targetSeq, targetAge = targetAge, lastError = lastError, knownSteerSign = knownSteerSign,
    ctl = ctl }
end

return M

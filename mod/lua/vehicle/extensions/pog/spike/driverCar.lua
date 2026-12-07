-- pog_spike_driverCar: vehicle-side glue for the driver spike (vehicle VM).
--
-- Loaded into a spawned car by the GE spike (pog_spike_driver) with
--   veh:queueLuaCommand('extensions.load("pog_spike_driverCar")')
-- and then given a role:
--   * "target": vanilla AI drives to a road-graph node at a steady speed.
--   * "police", mode "input": AI disabled; our controller (driverControl.lua)
--     steers and works the pedals from the target pose GE streams at 20+ Hz.
--   * "police", mode "ai": vanilla AI follow/chase; we only report loop stats.
--
-- Every engine call is guarded. Results go back to GE as
--   pog_spike_driver.onCarReport(id, name, ok, detail)     -- one-off findings
--   pog_spike_driver.onCarTelemetry(id, {...})              -- ~10 Hz state
-- built only from numbers and known identifiers (see driverControl.luaLiteral).
--
-- Unverified in v0.40 (see docs/spikes/driver.md, API assumptions):
--   obj:getPosition/getDirectionVector/getVelocity/getID/getFrontPosition,
--   obj:queueGameEngineLua, input.event(name, value, filter), FILTER_PAD,
--   ai.setMode/setSpeedMode/setSpeed/setTarget/setTargetObjectID/driveInLane,
--   electrics.values.steering_input.

-- luacheck: read globals FILTER_PAD

local M = {}

local CONTROL_EXT = "pog_spike_driverControl"
local TELEMETRY_INTERVAL = 0.1   -- s between telemetry messages to GE
local TARGET_TIMEOUT = 0.5       -- s without a target pose before the police car brakes
local DEFAULT_PAD_FILTER = 1     -- numeric value BeamNGpy passes to input.event (FILTER_PAD)

local role = nil                 -- nil, "target" or "police"
local mode = nil                 -- "input" or "ai" (police only)
local ctl = nil                  -- controller state (input mode)
local frontS, frontY = 0, 0      -- police front-bumper offset from obj:getPosition(), set by GE
local filter = DEFAULT_PAD_FILTER
local aiPitMode = "chase"

local target = nil               -- latest target pose from GE
local targetAge = math.huge      -- s since that pose arrived
local msgCount, maxMsgGap, sinceMsg = 0, 0, 0
local loopCount, loopTime, worstDt = 0, 0, 0
local telemetryTimer = 0
local lastOut = nil
local prevHeading = nil
local yawRate = 0
local computeMs = 0
local linkLost = false

local function control()
  return rawget(_G, CONTROL_EXT)
end

local function myId()
  local ok, id = pcall(function() return obj:getID() end)
  return ok and tonumber(id) or -1
end

local function toGE(command)
  pcall(function() obj:queueGameEngineLua(command) end)
end

-- Send a one-off finding to GE. `name` and `detail` are serialised with %q.
local function report(name, ok, detail)
  toGE(string.format("if pog_spike_driver then pog_spike_driver.onCarReport(%d, %q, %s, %q) end",
    myId(), tostring(name), ok and "true" or "false", tostring(detail or "")))
end

-- Call fn under pcall and report the outcome as `name`. Returns ok.
local function try(name, fn, ...)
  local ok, err = pcall(fn, ...)
  report(name, ok, ok and "ok" or tostring(err))
  return ok
end

local function aiCall(method, ...)
  local fn = type(ai) == "table" and ai[method] or nil
  if type(fn) ~= "function" then
    error("ai." .. method .. " missing")
  end
  return fn(...)
end

local function sendInput(name, value)
  input.event(name, value, filter)
end

local function zeroInputs(parking)
  pcall(sendInput, "steering", 0)
  pcall(sendInput, "throttle", 0)
  pcall(sendInput, "brake", 0)
  pcall(sendInput, "parkingbrake", parking or 0)
end

local function vec2(v)
  return v.x, v.y
end

-- Own pose: front-bumper centre, unit heading, velocity, speed.
local function ownPose()
  local C = control()
  local px, py = vec2(obj:getPosition())
  local dx, dy = vec2(obj:getDirectionVector())
  local vx, vy = vec2(obj:getVelocity())
  local fx, fy = C.unit(dx, dy)
  local frontX = px + fx * frontS - fy * frontY
  local frontY2 = py + fy * frontS + fx * frontY
  return { frontX = frontX, frontY = frontY2, fx = fx, fy = fy, vx = vx, vy = vy }, math.sqrt(vx * vx + vy * vy)
end

local function resetStats()
  msgCount, maxMsgGap, sinceMsg = 0, 0, 0
  loopCount, loopTime, worstDt = 0, 0, 0
  computeMs = 0
end

-- Engine hook: extension loaded. Make sure the pure controller is available.
function M.onExtensionLoaded()
  if not control() and type(extensions) == "table" and type(extensions.load) == "function" then
    pcall(extensions.load, CONTROL_EXT)
  end
  report("vehicle extension loaded", control() ~= nil,
    control() and "controller available" or "pog_spike_driverControl did not load")
end

-- Make this car the steady-speed target. destNode is a road-graph node id
-- (string from GE), speed in m/s.
function M.startTarget(destNode, speed)
  role, mode = "target", nil
  zeroInputs(0)
  try("target ai.setSpeedMode('set')", aiCall, "setSpeedMode", "set")
  try("target ai.setSpeed", aiCall, "setSpeed", speed)
  try("target ai.driveInLane('on')", aiCall, "driveInLane", "on")
  try("target ai.setTarget(node)", aiCall, "setTarget", destNode)
  -- ai.setTarget is documented by BeamNGpy for "manual" mode; set the mode last.
  try("target ai.setMode('manual')", aiCall, "setMode", "manual")
end

-- Make this car the police car. opts (from GE, numbers and known strings):
--   mode = "input" | "ai", frontS, frontY (front bumper offset from obj:getPosition()),
--   inputFilter = "pad" | "ai", targetId, aiMode, aiPitMode, aiSpeedCap,
--   plus any driverControl.defaults key as an override.
function M.startPolice(opts)
  local C = control()
  role, mode = "police", opts.mode
  frontS, frontY = opts.frontS or 0, opts.frontY or 0
  target, targetAge, linkLost, prevHeading, lastOut = nil, math.huge, false, nil, nil
  resetStats()

  report("input.event present", type(input) == "table" and type(input.event) == "function", type(input))
  if opts.inputFilter == "ai" then
    filter = "FILTER_AI"
  else
    filter = rawget(_G, "FILTER_PAD") or DEFAULT_PAD_FILTER
  end
  report("input filter", true, tostring(filter))
  local okF, hasF = pcall(function() return obj.getFrontPosition ~= nil end)
  report("obj:getFrontPosition present", okF and hasF, "diagnostic only, compared with our bumper estimate")

  if mode == "input" then
    if not C then
      report("police controller", false, "pog_spike_driverControl missing; car left idle")
      role = nil
      return
    end
    try("police ai.setMode('disabled')", aiCall, "setMode", "disabled")
    local overrides = {}
    for k, v in pairs(opts) do
      if C.defaults[k] ~= nil and type(v) == "number" then
        overrides[k] = v
      end
    end
    ctl = C.newController(overrides)
    C.setPhase(ctl, "warmup")
    zeroInputs(0)
  else
    ctl = nil
    aiPitMode = opts.aiPitMode or "chase"
    try("police ai.setSpeedMode('limit')", aiCall, "setSpeedMode", "limit")
    try("police ai.setSpeed", aiCall, "setSpeed", opts.aiSpeedCap)
    try("police ai.setTargetObjectID", aiCall, "setTargetObjectID", opts.targetId)
    try("police ai.setMode('" .. tostring(opts.aiMode) .. "')", aiCall, "setMode", opts.aiMode)
  end
end

-- Switch the police phase (names from driverControl.phases).
function M.setPhase(phase)
  if role ~= "police" then
    return
  end
  if mode == "input" and ctl then
    control().setPhase(ctl, phase)
  elseif mode == "ai" then
    if phase == "pitSetup" then
      try("police ai.setMode('" .. aiPitMode .. "')", aiCall, "setMode", aiPitMode)
    elseif phase == "release" then
      try("police ai.setMode('disabled') for release", aiCall, "setMode", "disabled")
    end
  end
end

-- Latest target pose from GE: front-bumper centre, unit heading, velocity,
-- length (m) and yaw rate (rad/s, + = left).
function M.setTarget(frontX, frontY2, fx, fy, vx, vy, length, targetYawRate)
  target = { frontX = frontX, frontY = frontY2, fx = fx, fy = fy, vx = vx, vy = vy, length = length,
    yawRate = targetYawRate or 0 }
  if msgCount > 0 and sinceMsg > maxMsgGap then
    maxMsgGap = sinceMsg
  end
  msgCount = msgCount + 1
  sinceMsg = 0
  targetAge = 0
end

-- Stop everything this extension does and release the controls.
function M.stop()
  if role == "police" and mode == "ai" then
    pcall(aiCall, "setMode", "disabled")
  end
  if role ~= nil then
    zeroInputs(1)
  end
  role, mode, ctl, target = nil, nil, nil, nil
end

local function sendTelemetry()
  local C = control()
  local t = {
    role = role, mode = mode,
    loopHz = loopTime > 0 and loopCount / loopTime or 0,
    worstDtMs = worstDt * 1000,
    msgHz = loopTime > 0 and msgCount / loopTime or 0,
    maxMsgGapMs = maxMsgGap * 1000,
    computeMs = computeMs,
    linkLost = linkLost,
  }
  if lastOut then
    t.steer, t.throttle, t.brake, t.leftCmd = lastOut.steer, lastOut.throttle, lastOut.brake, lastOut.leftCmd
    t.eLat, t.eLong, t.probe = lastOut.eLat, lastOut.eLong, lastOut.probeState
    t.aborted = lastOut.aborted
    t.abortReason = lastOut.abortReason
    t.frontX, t.frontY = lastOut.ownFrontX, lastOut.ownFrontY
  end
  if ctl then
    t.phase = ctl.phase
    t.inputForLeft = ctl.inputForLeft
    t.yawPlus, t.yawMinus = ctl.probe.yawPlus, ctl.probe.yawMinus
  end
  local okE, steerEcho = pcall(function() return electrics.values.steering_input end)
  if okE and type(steerEcho) == "number" then
    t.steerEcho = steerEcho
  end
  local okF, fp = pcall(function() return obj:getFrontPosition() end)
  if okF and fp ~= nil then
    t.getFrontX, t.getFrontY = fp.x, fp.y
  end
  toGE(string.format("if pog_spike_driver then pog_spike_driver.onCarTelemetry(%d, %s) end",
    myId(), C and C.luaLiteral(t) or "{}"))
  loopCount, loopTime, msgCount, maxMsgGap, worstDt = 0, 0, 0, 0, 0
end

local function controlStep(dt)
  local C = control()
  local pose, speed = ownPose()
  local heading = C.heading(pose.fx, pose.fy)
  if prevHeading then
    yawRate = C.yawRate(prevHeading, heading, dt)
  end
  prevHeading = heading

  if not target or targetAge > TARGET_TIMEOUT then
    -- No fresh target pose: hold the wheel straight and brake to a stop.
    linkLost = target ~= nil
    local th, br, pb = C.standstillPedals(ctl.cfg, speed, 0, ctl.cfg.releaseBrake)
    sendInput("steering", 0)
    sendInput("throttle", th)
    sendInput("brake", br)
    sendInput("parkingbrake", pb)
    return
  end

  -- Extrapolate the target pose by its age so a 30 Hz stream feeds a faster loop.
  local tp = {
    frontX = target.frontX + target.vx * targetAge, frontY = target.frontY + target.vy * targetAge,
    fx = target.fx, fy = target.fy, vx = target.vx, vy = target.vy, length = target.length,
  }
  local t0 = os.clock()
  local out = C.update(ctl, { police = pose, target = tp, yawRate = yawRate, targetYawRate = target.yawRate }, dt)
  computeMs = math.max(computeMs, (os.clock() - t0) * 1000)
  local th, br, pb = C.standstillPedals(ctl.cfg, speed, out.throttle, out.brake)
  sendInput("steering", out.steer)
  sendInput("throttle", th)
  sendInput("brake", br)
  sendInput("parkingbrake", pb)
  out.ownFrontX, out.ownFrontY = pose.frontX, pose.frontY
  lastOut = out
end

-- Engine hook: every graphics frame in the vehicle VM.
function M.updateGFX(dt)
  if role ~= "police" or not dt or dt <= 0 then
    return
  end
  loopCount = loopCount + 1
  loopTime = loopTime + dt
  worstDt = math.max(worstDt, dt)
  sinceMsg = sinceMsg + dt
  targetAge = targetAge + dt

  if mode == "input" and ctl then
    local ok, err = pcall(controlStep, dt)
    if not ok then
      report("police control step", false, tostring(err))
      zeroInputs(1)
      role = nil
      return
    end
  end

  telemetryTimer = telemetryTimer + dt
  if telemetryTimer >= TELEMETRY_INTERVAL then
    telemetryTimer = 0
    sendTelemetry()
  end
end

-- Engine hook: release the controls if the extension is unloaded mid-run.
function M.onExtensionUnloaded()
  M.stop()
end

return M

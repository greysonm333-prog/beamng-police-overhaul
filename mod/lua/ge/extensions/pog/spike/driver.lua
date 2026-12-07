-- pog_spike_driver: can we steer a police car precisely enough for PIT and boxing?
--
-- Console (GE):
--   pog_spike_runner.run("driver")                                 -- our controller ("input" mode)
--   pog_spike_runner.run("driver", {mode = "ai"})                   -- vanilla AI follow/chase, same metrics
--   pog_spike_runner.run("driver", {mode = "input", pitNudge = true}) -- opt-in contact test
--
-- What it does:
--   1. Finds the longest straight on the road graph (driver/straight.lua, spread over frames).
--   2. Spawns a target car and a police car in the rightmost lane, police behind.
--   3. Target: vanilla AI at a steady 30 mph. Police: our controller (vehicle extension
--      pog_spike_driverCar, target pose streamed from here at 30 Hz) or vanilla AI.
--   4. Phases: warmup (target reaches speed, steering-sign probe) -> follow 10 m behind
--      at 0 offset for 10 s -> PIT setup (2.2 m lateral, police front bumper level with
--      the target's rear axle) for 10 s -> optional 1 s nudge -> release and brake.
--   5. Measures errors here, from GE poses, the same way for every mode
--      (driver/metrics.lua), aborts above 45 mph or when unstable, and cleans up.
--
-- Parameters (all optional): mode ("input"|"ai"), pitNudge (bool), side (1 = police on the
-- target's left, -1 = right), targetMph (20..35), followGap (m), pitLateral (m),
-- sendHz (20..60), watch (bool, camera follows the police car), policeModel, policeConfig,
-- targetModel, targetConfig, aiMode ("follow"), aiPitMode ("chase"), inputFilter ("pad"|"ai").
--
-- Engine calls are unverified in v0.40 unless docs/spikes/driver.md says otherwise; each
-- one is guarded and its outcome recorded.

local M = {}

M.dependencies = { "pog_core_probe", "pog_spike_driver_straight", "pog_spike_driver_metrics" }

M.spikeInfo = {
  description = "Hold follow / PIT positions on a moving target at 30 mph; optional PIT nudge",
  timeout = 200,
}

-- Phase durations (s).
local FOLLOW_SECONDS = 10
local PIT_SECONDS = 10
local NUDGE_SECONDS = 1.0
local RELEASE_SECONDS = 3.0
local WARMUP_MAX_SECONDS = 35
local WARMUP_STABLE_SECONDS = 2     -- target speed must be steady this long before "follow"
local TARGET_SPEED_TOLERANCE = 1.0  -- m/s

-- Road and spawn layout.
local SEARCH_BUDGET = 250           -- straight-finder work units per frame
local TARGET_SPAWN_ALONG = 45       -- m along the straight
local POLICE_SPAWN_ALONG = 25       -- m along the straight
local ROAD_MARGIN = 60              -- m kept free at the start and the end of the straight
local ACCEL_DISTANCE = 120          -- m the target needs to reach speed (estimate)
local PLAYER_CLEARANCE = 15         -- m, the player's car must be further than this from the straight
local SPAWN_SETTLE_SECONDS = 1.5    -- s after a spawn before reading its pose
local EXT_LOAD_SECONDS = 0.5        -- s after loading the vehicle extension before starting it
local REPORT_WAIT_SECONDS = 4       -- s to wait for both cars to confirm the extension loaded
local Z_LIFT = 0.5                  -- m above the road node when spawning

-- Safety.
local ABORT_SPEED = 20.1            -- m/s (45 mph), either car
local UNSTABLE_YAW_RATE = 1.2       -- rad/s, police outside nudge/release
local AI_SPEED_CAP = 17.9           -- m/s (40 mph) for vanilla AI in "ai" mode

-- Pass thresholds (see docs/spikes/driver.md for why these numbers).
local LOOP_HZ_MIN = 20
local FOLLOW_LAT_RMS_MAX = 0.30
local FOLLOW_LONG_RMS_MAX = 1.0
local PIT_LAT_RMS_MAX = 0.25
local PIT_LAT_MAX_MAX = 0.50
local PIT_LONG_RMS_MAX = 0.50
local PIT_SETTLE_MAX = 6.0
local CONTACT_MARGIN = 0.10         -- m, geometric "contact" tolerance
local PIT_YAW_EFFECT_DEG = 15       -- target yaw change that counts as a PIT effect

-- Fallback car size when the bounding box cannot be read.
local FALLBACK_LENGTH, FALLBACK_WIDTH, FALLBACK_REF_FROM_FRONT = 5.2, 2.0, -1.5

-- Defaults shared with driverControl.defaults (GE-side copy for the metrics).
local REAR_AXLE_FRACTION = 0.22
local DEFAULT_FOLLOW_GAP = 10.0
local DEFAULT_PIT_LATERAL = 2.2

local MEASURED_PHASES = { follow = true, pitSetup = true, nudge = true, release = true }

local run = nil -- state of the active run; nil when idle

local function probe() return rawget(_G, "pog_core_probe") end
local function straightLib() return rawget(_G, "pog_spike_driver_straight") end
local function metricsLib() return rawget(_G, "pog_spike_driver_metrics") end

local function clampNum(v, lo, hi, default)
  v = tonumber(v) or default
  return math.max(lo, math.min(hi, v))
end

local function readParams(p)
  p = p or {}
  local mode = p.mode == "ai" and "ai" or "input"
  return {
    mode = mode,
    pitNudge = p.pitNudge == true and mode == "input",
    side = (tonumber(p.side) or 1) < 0 and -1 or 1,
    targetSpeed = clampNum(p.targetMph, 20, 35, 30) / 2.236936,
    followGap = clampNum(p.followGap, 4, 25, DEFAULT_FOLLOW_GAP),
    pitLateral = clampNum(p.pitLateral, 1.8, 4, DEFAULT_PIT_LATERAL),
    sendHz = clampNum(p.sendHz, 20, 60, 30),
    watch = p.watch ~= false,
    policeModel = type(p.policeModel) == "string" and p.policeModel or "fullsize",
    policeConfig = type(p.policeConfig) == "string" and p.policeConfig or "vehicles/fullsize/police.pc",
    targetModel = type(p.targetModel) == "string" and p.targetModel or "fullsize",
    targetConfig = type(p.targetConfig) == "string" and p.targetConfig or nil,
    aiMode = p.aiMode == "chase" and "chase" or "follow",
    aiPitMode = p.aiPitMode == "follow" and "follow" or "chase",
    inputFilter = p.inputFilter == "ai" and "ai" or "pad",
  }
end

---------------------------------------------------------------------------
-- engine glue (all guarded)
---------------------------------------------------------------------------

local function xy(v)
  return { x = tonumber(v.x), y = tonumber(v.y), z = tonumber(v.z) or 0 }
end

-- Pose of a vehicle object: position, unit heading, velocity. nil on failure.
local function readPose(veh)
  local ok, pose = pcall(function()
    local pos, dir, vel = xy(veh:getPosition()), xy(veh:getDirectionVector()), xy(veh:getVelocity())
    local fx, fy = metricsLib().unit(dir.x, dir.y)
    return { pos = pos, fx = fx, fy = fy, vx = vel.x, vy = vel.y, speed = math.sqrt(vel.x ^ 2 + vel.y ^ 2) }
  end)
  return ok and pose or nil
end

local function readCorners(veh)
  local ok, corners = pcall(function()
    local box = veh:getSpawnWorldOOBB()
    local out = {}
    for i = 0, 7 do
      out[#out + 1] = xy(box:getPoint(i))
    end
    return out
  end)
  return ok and corners or nil
end

local function vehId(veh)
  local ok, id = pcall(function() return veh:getID() end)
  return ok and tonumber(id) or nil
end

local function queueLua(veh, command)
  if not veh then return false end
  local ok = pcall(function() veh:queueLuaCommand(command) end)
  return ok
end

local function deleteVeh(veh)
  if not veh then return true end
  local ok = pcall(function() veh:delete() end)
  return ok
end

local function spawnRotation(fx, fy, flipped)
  local s = flipped and -1 or 1
  return quatFromDir(vec3(s * fx, s * fy, 0), vec3(0, 0, 1))
end

-- Spawn a car. Tries the config, then the bare model. Returns veh, detail.
local function spawnCar(model, config, x, y, z, rot, name)
  local P = probe()
  local function attempt(cfg)
    local options = { pos = vec3(x, y, z), rot = rot, autoEnterVehicle = false, cling = true, vehicleName = name }
    if cfg then options.config = cfg end
    return P.call(core_vehicles.spawnNewVehicle, model, options)
  end
  local r = attempt(config)
  if r.ok and r.value then
    return r.value, "spawned " .. model .. (config and (" with " .. config) or "")
  end
  if config then
    local r2 = attempt(nil)
    if r2.ok and r2.value then
      return r2.value, "config failed (" .. tostring(r.error) .. "), spawned bare " .. model
    end
  end
  return nil, tostring(r.error or "spawnNewVehicle returned nil")
end

---------------------------------------------------------------------------
-- run state helpers
---------------------------------------------------------------------------

local function carPoints(veh, ext)
  local pose = readPose(veh)
  if not pose then return nil end
  local pts = metricsLib().carPoints(pose.pos.x, pose.pos.y, pose.fx, pose.fy, ext)
  pts.vx, pts.vy, pts.speed = pose.vx, pose.vy, pose.speed
  pts.heading = math.atan2(pose.fy, pose.fx)
  return pts
end

local function metricCfg(r)
  return { followGap = r.p.followGap, pitLateral = r.p.pitLateral, side = r.p.side,
    rearAxleFraction = REAR_AXLE_FRACTION }
end

local function setPhase(r, phase)
  r.phase = phase
  r.phaseStart = r.ctx.elapsed()
  r.ctx.log("phase -> " .. phase)
  queueLua(r.police, string.format("pog_spike_driverCar.setPhase(%q)", phase))
  if MEASURED_PHASES[phase] and not r.series[phase] then
    r.series[phase] = metricsLib().newSeries()
  end
  if phase == "nudge" then
    r.nudgeHeading = r.lastTarget and r.lastTarget.heading or nil
  end
end

local function stopRun(r, status, reason)
  if reason then
    r.ctx.warn(reason)
  end
  r.ctx.finish(status)
end

---------------------------------------------------------------------------
-- evaluation (runs from onFinish, whatever ended the run)
---------------------------------------------------------------------------

local function evaluate(r)
  local ctx, Mx = r.ctx, metricsLib()
  local tag = r.p.mode == "ai" and "[ai] " or "[input] "
  local summaries = {}
  for phase, series in pairs(r.series) do
    summaries[phase] = Mx.summarize(series)
  end
  ctx.record("phases", summaries)
  ctx.record("phasesCompleted", r.completed)
  ctx.record("geSendHz", Mx.rateHz(r.sendRate))
  ctx.record("geSendMaxGapMs", r.sendRate.maxGap * 1000)
  ctx.record("geFrameWorkMsMax", r.frameWorkMax)
  ctx.record("vehicleLoopHzMin", r.loopHzMin)
  ctx.record("vehicleLoopHzMean", r.loopHzN > 0 and r.loopHzSum / r.loopHzN or nil)
  ctx.record("vehicleMsgHzMin", r.msgHzMin)
  ctx.record("vehicleComputeMsMax", r.computeMsMax)
  ctx.record("maxSpeedMph", r.maxSpeed * Mx.MPS_TO_MPH)
  ctx.record("policeMaxYawRate", r.maxYawRate)
  if r.poseDiffN > 0 then
    ctx.record("poseConsistencyLatMeanM", r.poseDiffLat / r.poseDiffN)
    ctx.record("poseConsistencyLongMeanM", r.poseDiffLong / r.poseDiffN)
  end
  if r.frontPosDiffN > 0 then
    ctx.record("getFrontPositionVsOursMeanM", r.frontPosDiff / r.frontPosDiffN)
  end
  if r.telemetry then
    ctx.record("lastTelemetry", r.telemetry)
  end

  if r.completed.warmup and r.p.mode == "input" then
    ctx.check(tag .. "vehicle control loop >= " .. LOOP_HZ_MIN .. " Hz",
      (r.loopHzMin or 0) >= LOOP_HZ_MIN, string.format("min %.1f Hz", r.loopHzMin or 0))
    ctx.check(tag .. "target pose stream >= " .. LOOP_HZ_MIN .. " Hz at the car",
      (r.msgHzMin or 0) >= LOOP_HZ_MIN * 0.9, string.format("min %.1f Hz", r.msgHzMin or 0))
  end

  local follow, pit = summaries.follow, summaries.pitSetup
  if r.completed.follow and follow then
    ctx.check(tag .. "follow lateral RMS <= " .. FOLLOW_LAT_RMS_MAX .. " m",
      (follow.latRmsSteady or math.huge) <= FOLLOW_LAT_RMS_MAX, string.format("%.3f m", follow.latRmsSteady or -1))
    ctx.check(tag .. "follow gap RMS <= " .. FOLLOW_LONG_RMS_MAX .. " m",
      (follow.longRmsSteady or math.huge) <= FOLLOW_LONG_RMS_MAX, string.format("%.3f m", follow.longRmsSteady or -1))
  end
  if r.completed.pitSetup and pit then
    ctx.check(tag .. "PIT lateral RMS <= " .. PIT_LAT_RMS_MAX .. " m",
      (pit.latRmsSteady or math.huge) <= PIT_LAT_RMS_MAX, string.format("%.3f m", pit.latRmsSteady or -1))
    ctx.check(tag .. "PIT lateral max <= " .. PIT_LAT_MAX_MAX .. " m",
      (pit.latMaxSteady or math.huge) <= PIT_LAT_MAX_MAX, string.format("%.3f m", pit.latMaxSteady or -1))
    ctx.check(tag .. "PIT longitudinal RMS <= " .. PIT_LONG_RMS_MAX .. " m",
      (pit.longRmsSteady or math.huge) <= PIT_LONG_RMS_MAX, string.format("%.3f m", pit.longRmsSteady or -1))
    ctx.check(tag .. "PIT position settles within " .. PIT_SETTLE_MAX .. " s",
      (pit.settleTime or math.huge) <= PIT_SETTLE_MAX,
      pit.settleTime and string.format("%.2f s", pit.settleTime) or "never settled")
  end

  ctx.record("contactBeforeNudge", r.contactBefore)
  ctx.record("contactDuringNudge", r.contactNudge)
  ctx.record("closestGapM", r.closestGap)
  ctx.record("collisionTableSource", r.collisionSource)
  if r.p.pitNudge and r.completed.nudge then
    local yaw = r.nudgeHeading and Mx.maxYawChangeDeg(r.nudgeHeading, r.targetHeadings) or nil
    ctx.record("targetYawChangeDeg", yaw)
    ctx.check(tag .. "nudge made contact", r.contactNudge,
      string.format("closest gap %.2f m, collision table: %s", r.closestGap or -1, tostring(r.collisionHit)))
    ctx.record("pitEffect", yaw ~= nil and yaw >= PIT_YAW_EFFECT_DEG)
  end
  if r.completed.warmup then
    ctx.check(tag .. "no unintended contact before the nudge", not r.contactBefore,
      string.format("closest gap before nudge %.2f m", r.closestGapBefore or -1))
  end
end

local function cleanup(r)
  local ctx = r.ctx
  run = nil
  for _, veh in ipairs({ r.police, r.target }) do
    queueLua(veh, "if pog_spike_driverCar then pog_spike_driverCar.stop() end")
  end
  -- Each step is guarded on its own so a failure cannot skip deleting the cars.
  local okCam, camErr = pcall(function()
    if not r.originalPlayer then return end
    -- Restore the player's car if we (be:enterVehicle) or the spawn itself
    -- (autoEnterVehicle ignored) moved the player into a spawned car.
    local current = probe().callMethod("be", "getPlayerVehicle", 0)
    local currentId = current.ok and current.value and vehId(current.value) or nil
    if r.watching or currentId ~= vehId(r.originalPlayer) then
      local res = probe().callMethod("be", "enterVehicle", 0, r.originalPlayer)
      ctx.check("cleanup: camera back in your car", res.ok, res.error)
    end
  end)
  if not okCam then
    ctx.check("cleanup: camera back in your car", false, tostring(camErr))
  end
  local okP, okT = deleteVeh(r.police), deleteVeh(r.target)
  ctx.check("cleanup: spawned cars deleted", okP and okT, string.format("police %s, target %s",
    tostring(okP), tostring(okT)))
  r.police, r.target = nil, nil
end

---------------------------------------------------------------------------
-- per-frame work while driving
---------------------------------------------------------------------------

local function checkCollisionTable(r)
  -- Unverified: GE's map.objects[id].objectCollisions (filled by the vehicle's mapmgr).
  local ok, hit = pcall(function()
    local entry = map.objects[r.policeId]
    if type(entry) ~= "table" or type(entry.objectCollisions) ~= "table" then
      return nil
    end
    return entry.objectCollisions[r.targetId] ~= nil
  end)
  if ok and hit ~= nil then
    r.collisionSource = "map.objects[id].objectCollisions"
    return hit
  end
  return nil
end

-- Stream the target pose to the police car. Reads a fresh pose instead of
-- reusing the last frame's, which would add a frame of uncompensated latency
-- (~0.2 m of gap bias at 30 mph and 60 fps).
local function sendPose(r)
  local t = carPoints(r.target, r.targetExt)
  if not t then return end
  metricsLib().tick(r.sendRate, r.ctx.elapsed())
  queueLua(r.police, string.format("pog_spike_driverCar.setTarget(%.4f,%.4f,%.6f,%.6f,%.4f,%.4f,%.4f,%.5f)",
    t.frontX, t.frontY, t.fx, t.fy, t.vx, t.vy, t.length, r.targetYawRate or 0))
end

local function frameUpdate(r, dt)
  local t0 = os.clock()
  local ctx, Mx, S = r.ctx, metricsLib(), straightLib()
  local police, target = carPoints(r.police, r.policeExt), carPoints(r.target, r.targetExt)
  if not police or not target then
    stopRun(r, "error", "lost a spawned car (deleted or invalid)")
    return false
  end
  if r.lastTarget and dt > 0 then
    r.targetYawRate = Mx.wrapAngle(target.heading - r.lastTarget.heading) / dt
  end
  local policeYawRate = 0
  if r.lastPolice and dt > 0 then
    policeYawRate = Mx.wrapAngle(police.heading - r.lastPolice.heading) / dt
  end
  r.lastTarget, r.lastPolice = target, police
  r.maxSpeed = math.max(r.maxSpeed, police.speed, target.speed)

  -- Safety.
  if police.speed > ABORT_SPEED or target.speed > ABORT_SPEED then
    ctx.check("speed stayed under 45 mph", false, string.format("police %.1f, target %.1f m/s",
      police.speed, target.speed))
    stopRun(r, "aborted", "speed limit exceeded")
    return false
  end
  local inManoeuvre = r.phase == "nudge" or r.phase == "release"
  if r.phase ~= "warmup" and not inManoeuvre then
    r.maxYawRate = math.max(r.maxYawRate, math.abs(policeYawRate))
    if math.abs(policeYawRate) > UNSTABLE_YAW_RATE then
      ctx.check("police stayed stable", false, string.format("yaw rate %.2f rad/s", policeYawRate))
      stopRun(r, "aborted", "police car unstable")
      return false
    end
  end
  local along = S.project(r.chain.points, target.frontX, target.frontY)
  if along > r.chain.length - ROAD_MARGIN then
    ctx.check("straight was long enough for the whole sequence", false,
      string.format("ran out of road in phase %s", r.phase))
    stopRun(r, "done", "ran out of straight road")
    return false
  end

  -- Contact.
  local touching, gap = Mx.rectsTouch(police, target, CONTACT_MARGIN)
  local tableHit = checkCollisionTable(r)
  r.closestGap = math.min(r.closestGap or math.huge, gap)
  if inManoeuvre then
    r.contactNudge = r.contactNudge or touching or tableHit == true
    r.collisionHit = r.collisionHit or tableHit
    r.targetHeadings[#r.targetHeadings + 1] = target.heading
  elseif r.phase ~= "warmup" or r.ctx.elapsed() - r.phaseStart > 1 then
    r.closestGapBefore = math.min(r.closestGapBefore or math.huge, gap)
    r.contactBefore = r.contactBefore or touching or tableHit == true
  end

  -- Measurement.
  local now = ctx.elapsed()
  local phaseT = now - r.phaseStart
  if r.series[r.phase] then
    local eLat, eLong = Mx.errors(metricCfg(r), r.phase, police, target)
    Mx.addSample(r.series[r.phase], phaseT, eLat, eLong)
  end

  -- Phase machine.
  if r.phase == "warmup" then
    if math.abs(target.speed - r.p.targetSpeed) < TARGET_SPEED_TOLERANCE then
      r.speedStableSince = r.speedStableSince or now
    else
      r.speedStableSince = nil
    end
    local probeDone = r.p.mode == "ai"
      or (r.telemetry and (r.telemetry.probe == "done" or r.telemetry.probe == "inconclusive"))
    if r.speedStableSince and now - r.speedStableSince >= WARMUP_STABLE_SECONDS and probeDone then
      r.completed.warmup = true
      ctx.check("target reached a steady " .. string.format("%.0f mph", r.p.targetSpeed * Mx.MPS_TO_MPH), true,
        string.format("after %.1f s", phaseT))
      setPhase(r, "follow")
    elseif phaseT > WARMUP_MAX_SECONDS then
      ctx.check("target reached a steady speed and the steering probe finished", false,
        string.format("target %.1f m/s, probe %s", target.speed, tostring(r.telemetry and r.telemetry.probe)))
      r.completed.warmup = true
      setPhase(r, "follow")
    end
  elseif r.phase == "follow" and phaseT >= FOLLOW_SECONDS then
    r.completed.follow = true
    setPhase(r, "pitSetup")
  elseif r.phase == "pitSetup" and phaseT >= PIT_SECONDS then
    r.completed.pitSetup = true
    if r.p.pitNudge then
      setPhase(r, "nudge")
    else
      setPhase(r, "release")
    end
  elseif r.phase == "nudge" and phaseT >= NUDGE_SECONDS then
    r.completed.nudge = true
    setPhase(r, "release")
  elseif r.phase == "release" and phaseT >= RELEASE_SECONDS then
    r.completed.release = true
    r.frameWorkMax = math.max(r.frameWorkMax, (os.clock() - t0) * 1000)
    ctx.finish("done")
    return false
  end
  r.frameWorkMax = math.max(r.frameWorkMax, (os.clock() - t0) * 1000)
end

---------------------------------------------------------------------------
-- set-up sequence
---------------------------------------------------------------------------

local function startDriving(r)
  local ctx = r.ctx
  if not (r.loaded[r.policeId] and r.loaded[r.targetId]) then
    ctx.check("vehicle extension loaded in both cars", false, string.format("police %s, target %s",
      tostring(r.loaded[r.policeId]), tostring(r.loaded[r.targetId])))
    stopRun(r, "error", "vehicle extension did not confirm loading")
    return
  end
  ctx.check("vehicle extension loaded in both cars", true)
  local S = straightLib()
  local destNode = r.chain.nodes[#r.chain.nodes]
  queueLua(r.target, string.format("pog_spike_driverCar.startTarget(%q, %.3f)", tostring(destNode), r.p.targetSpeed))

  local Mx = metricsLib()
  local opts = {
    mode = r.p.mode, frontS = r.policeExt.sMax, frontY = (r.policeExt.yMin + r.policeExt.yMax) / 2,
    inputFilter = r.p.inputFilter, targetId = r.targetId, aiMode = r.p.aiMode, aiPitMode = r.p.aiPitMode,
    aiSpeedCap = AI_SPEED_CAP, followGap = r.p.followGap, pitLateral = r.p.pitLateral, side = r.p.side,
  }
  queueLua(r.police, "pog_spike_driverCar.startPolice(" .. Mx.luaLiteral(opts) .. ")")
  ctx.record("straightNodesAhead", #S.nodesAfter(r.chain, TARGET_SPAWN_ALONG))
  setPhase(r, "warmup")
  if r.p.mode == "input" then
    ctx.every(1 / r.p.sendHz, function()
      if run ~= r then return false end
      sendPose(r)
    end)
  end
  ctx.onFrame(function(dt)
    if run ~= r then return false end
    return frameUpdate(r, dt)
  end)
end

local function measureCar(r, veh, label)
  local Mx = metricsLib()
  local pose = readPose(veh)
  local corners = readCorners(veh)
  local ext = pose and corners and Mx.extentsFromCorners(corners, pose.pos, pose.fx, pose.fy) or nil
  if ext and ext.sMax - ext.sMin > 2 and ext.sMax - ext.sMin < 8 then
    r.ctx.check(label .. " size read from getSpawnWorldOOBB", true,
      string.format("length %.2f m, width %.2f m, front %.2f m ahead of position",
        ext.sMax - ext.sMin, ext.yMax - ext.yMin, ext.sMax))
    return ext
  end
  r.ctx.check(label .. " size read from getSpawnWorldOOBB", false, "using an assumed 5.2 x 2.0 m box")
  return Mx.assumedExtents(FALLBACK_LENGTH, FALLBACK_WIDTH, FALLBACK_REF_FROM_FRONT)
end

local function loadVehicleExtensions(r)
  r.policeExt = measureCar(r, r.police, "police")
  r.targetExt = measureCar(r, r.target, "target")
  r.ctx.record("policeExtents", r.policeExt)
  r.ctx.record("targetExtents", r.targetExt)
  for _, veh in ipairs({ r.police, r.target }) do
    queueLua(veh, 'extensions.load("pog_spike_driverCar")')
  end
  if r.p.watch then
    local res = probe().callMethod("be", "enterVehicle", 0, r.police)
    r.watching = res.ok
    r.ctx.check("camera moved to the police car (be:enterVehicle)", res.ok, res.error)
  end
  r.ctx.after(EXT_LOAD_SECONDS + REPORT_WAIT_SECONDS, function()
    if run == r then startDriving(r) end
  end)
end

local function placeAt(r, along)
  local x, y, z, fx, fy = straightLib().pointAtDistance(r.chain.points, along)
  local off = r.laneOffset
  return x - fy * off, y + fx * off, z + Z_LIFT, fx, fy
end

local function spawnTarget(r)
  local x, y, z, fx, fy = placeAt(r, TARGET_SPAWN_ALONG)
  local veh, detail = spawnCar(r.p.targetModel, r.p.targetConfig, x, y, z, spawnRotation(fx, fy, r.flipped),
    "pog_spike_target")
  r.target = veh
  r.targetId = veh and vehId(veh)
  r.ctx.check("target spawned", veh ~= nil, detail)
  if not veh then
    stopRun(r, "error", "could not spawn the target")
    return
  end
  r.ctx.after(SPAWN_SETTLE_SECONDS, function()
    if run == r then loadVehicleExtensions(r) end
  end)
end

-- Spawn the police car, then check which rotation convention points it along
-- the road (unverified: quatFromDir(dir, up) facing `dir`); retry flipped once.
local function spawnPolice(r, flipped)
  local x, y, z, fx, fy = placeAt(r, POLICE_SPAWN_ALONG)
  local veh, detail = spawnCar(r.p.policeModel, r.p.policeConfig, x, y, z, spawnRotation(fx, fy, flipped),
    "pog_spike_police")
  r.police = veh
  r.policeId = veh and vehId(veh)
  if not veh then
    r.ctx.check("police spawned", false, detail)
    stopRun(r, "error", "could not spawn the police car")
    return
  end
  r.ctx.after(SPAWN_SETTLE_SECONDS, function()
    if run ~= r then return end
    local pose = readPose(veh)
    local dot = pose and (pose.fx * fx + pose.fy * fy) or 0
    if dot > 0.9 then
      r.flipped = flipped
      r.ctx.check("police spawned facing along the road", true, detail .. string.format(
        "; rotation %s; heading dot %.3f", flipped and "quatFromDir(-dir)" or "quatFromDir(dir)", dot))
      spawnTarget(r)
    elseif not flipped then
      r.ctx.log(string.format("police faces the wrong way (dot %.2f); retrying with a flipped rotation", dot))
      deleteVeh(veh)
      r.police = nil
      spawnPolice(r, true)
    else
      r.ctx.check("police spawned facing along the road", false, string.format("heading dot %.3f", dot))
      stopRun(r, "error", "could not orient the spawned car")
    end
  end)
end

local function playerClear(r)
  local res = probe().callMethod("be", "getPlayerVehicle", 0)
  r.originalPlayer = res.ok and res.value or nil
  local pose = r.originalPlayer and readPose(r.originalPlayer)
  if not pose then
    r.ctx.log("no player vehicle found; skipping the clearance check")
    return true
  end
  local _, _, dist = straightLib().project(r.chain.points, pose.pos.x, pose.pos.y)
  r.ctx.record("playerDistanceToStraightM", dist)
  return r.ctx.check("your car is clear of the test road", dist > PLAYER_CLEARANCE,
    string.format("%.0f m from the straight (need > %d m)", dist, PLAYER_CLEARANCE))
end

local function onStraightFound(r, search)
  local ctx, S = r.ctx, straightLib()
  local chain = search.best
  ctx.record("searchEdges", search.edgeCount)
  ctx.record("searchChainsTried", search.chainsTried)
  ctx.record("searchFrameMsMax", r.searchFrameMax)
  ctx.record("searchSeconds", ctx.elapsed() - r.searchStart)
  if not ctx.check("found a straight multi-lane road", chain ~= nil, chain and "" or "no qualifying road") then
    stopRun(r, "error")
    return
  end
  r.chain = chain
  local start = chain.points[1]
  local required = S.requiredLength(r.p.targetSpeed,
    FOLLOW_SECONDS + PIT_SECONDS + NUDGE_SECONDS + RELEASE_SECONDS + WARMUP_STABLE_SECONDS + 10,
    ACCEL_DISTANCE, ROAD_MARGIN)
  ctx.record("straight", { length = chain.length, nodes = #chain.nodes, minLanes = chain.minLanes,
    halfWidth = chain.minRadius, startX = start.x, startY = start.y, startZ = start.z,
    firstNode = tostring(chain.nodes[1]), lastNode = tostring(chain.nodes[#chain.nodes]) })
  ctx.check("straight is long enough (estimate)", chain.length >= required,
    string.format("%.0f m found, ~%.0f m wanted; the run ends early if the road runs out", chain.length, required))
  r.laneOffset = S.rightLaneOffset(chain.minRadius, S.defaults.laneWidth)
  if not playerClear(r) then
    stopRun(r, "error", "move your car away from the straight and run again (see the result for its location)")
    return
  end
  spawnPolice(r, false)
end

local function startSearch(r)
  local ctx, P, S = r.ctx, probe(), straightLib()
  local res = P.callPath("map.getMap")
  local nodes = res.ok and type(res.value) == "table" and res.value.nodes or nil
  if not ctx.check("map.getMap().nodes available", type(nodes) == "table", res.error) then
    stopRun(r, "error")
    return
  end
  local search = S.newSearch(nodes)
  r.searchStart, r.searchFrameMax = ctx.elapsed(), 0
  ctx.onFrame(function()
    if run ~= r then return false end
    local t0 = os.clock()
    local done = S.step(search, SEARCH_BUDGET)
    r.searchFrameMax = math.max(r.searchFrameMax, (os.clock() - t0) * 1000)
    if done then
      onStraightFound(r, search)
      return false
    end
  end)
end

---------------------------------------------------------------------------
-- callbacks from the vehicle VM (via obj:queueGameEngineLua)
---------------------------------------------------------------------------

-- One-off finding from a car: becomes a check named "<role>: <name>".
function M.onCarReport(id, name, ok, detail)
  local r = run
  if not r then return end
  local label = (id == r.policeId and "police car: ") or (id == r.targetId and "target car: ") or "car: "
  if name == "vehicle extension loaded" then
    r.loaded[id] = ok and true or false
  end
  r.ctx.check(label .. tostring(name), ok, detail)
  if not ok and (name == "police control step" or name == "police controller") then
    stopRun(r, "aborted", "police controller stopped: " .. tostring(detail))
  end
end

-- Periodic state from the police car.
function M.onCarTelemetry(id, t)
  local r = run
  if not r or id ~= r.policeId or type(t) ~= "table" then return end
  r.telemetry = t
  if r.phase ~= "warmup" or r.ctx.elapsed() - r.phaseStart > 2 then
    if type(t.loopHz) == "number" and t.loopHz > 0 then
      r.loopHzMin = math.min(r.loopHzMin or math.huge, t.loopHz)
      r.loopHzSum, r.loopHzN = r.loopHzSum + t.loopHz, r.loopHzN + 1
    end
    if r.p.mode == "input" and type(t.msgHz) == "number" then
      r.msgHzMin = math.min(r.msgHzMin or math.huge, t.msgHz)
    end
  end
  if type(t.computeMs) == "number" then
    r.computeMsMax = math.max(r.computeMsMax, t.computeMs)
  end
  -- Pose consistency: the car's own front-bumper estimate versus ours, split
  -- into lateral (latency-free on a straight) and along-track parts.
  local p = r.lastPolice
  if p and type(t.frontX) == "number" and type(t.frontY) == "number" then
    local ds, dy = metricsLib().toFrame(t.frontX, t.frontY, p.frontX, p.frontY, p.fx, p.fy)
    r.poseDiffLat, r.poseDiffLong = r.poseDiffLat + math.abs(dy), r.poseDiffLong + math.abs(ds)
    r.poseDiffN = r.poseDiffN + 1
    if type(t.getFrontX) == "number" and type(t.getFrontY) == "number" then
      r.frontPosDiff = r.frontPosDiff + math.sqrt((t.getFrontX - t.frontX) ^ 2 + (t.getFrontY - t.frontY) ^ 2)
      r.frontPosDiffN = r.frontPosDiffN + 1
    end
  end
  if t.aborted then
    r.ctx.check("police controller did not self-abort", false, tostring(t.abortReason))
    stopRun(r, "aborted", "police controller aborted: " .. tostring(t.abortReason))
  elseif t.linkLost then
    r.linkLostSeen = true
  end
end

---------------------------------------------------------------------------
-- entry point
---------------------------------------------------------------------------

function M.runSpike(ctx)
  local P = probe()
  if not (P and straightLib() and metricsLib()) then
    ctx.check("driver spike helpers loaded", false, "pog_core_probe / driver straight / driver metrics missing")
    ctx.finish("error")
    return
  end
  local p = readParams(ctx.params)
  ctx.record("settings", p)
  local apis = P.describeAll({ "map.getMap", "core_vehicles.spawnNewVehicle", "be", "quatFromDir", "vec3",
    "map.objects" })
  ctx.record("apis", apis)
  for _, a in ipairs(apis) do
    if a.path ~= "map.objects" then
      ctx.check("API " .. a.path, a.present, a.kind)
    end
  end
  for _, a in ipairs(apis) do
    if not a.present and a.path ~= "map.objects" then
      ctx.finish("error")
      return
    end
  end

  local r = {
    ctx = ctx, p = p, series = {}, completed = {}, loaded = {},
    sendRate = metricsLib().newRate(), frameWorkMax = 0, maxSpeed = 0, maxYawRate = 0,
    loopHzSum = 0, loopHzN = 0, computeMsMax = 0,
    poseDiffLat = 0, poseDiffLong = 0, poseDiffN = 0, frontPosDiff = 0, frontPosDiffN = 0,
    targetHeadings = {}, contactBefore = false, contactNudge = false, collisionSource = "none",
    phase = "setup", phaseStart = 0,
  }
  run = r
  ctx.onFinish(function() evaluate(r) end)
  ctx.onFinish(function() cleanup(r) end)
  if p.pitNudge then
    ctx.warn("pitNudge is on: the police car will steer into the target for 1 s")
  end
  startSearch(r)
end

return M

-- pog_police_drivers: GE side of the police driver (vehicle side: pog_driver).
--
-- Each police car in the world runs pog_driver in its own vehicle VM. This subsystem
--   * attaches cars as the pool materializes them (event "pool.materialized") and
--     detaches them when they go back ("pool.dematerialized");
--   * forwards validated commands: idle, stop, follow, holdBeside, matchSpeed, aiTraffic,
--     aiGoto (vanilla AI to a road node), aiFollow (vanilla AI follows a vehicle); light bar;
--   * race mode: the car drives a corridor (centre line, room left and right, speed caps, obstacles)
--     on its own racing line; setCorridor sends one (the chase builds them, about twice a second),
--     and the target's pose is fed only when the command names a target (it sets the gap);
--   * feeds each car its target's pose at drivers.poseHz (30 Hz in M0), skipping
--     implausible readings (M0 bug 5) and estimating the target's yaw rate;
--   * collects 5 Hz telemetry (pog_driver calls onTelemetry) for status and the overlay;
--   * stops a car whose target has disappeared.
--
-- Console example (player as target):
--   local id = pog_police_pool.pogStatus().slots[1].vehId
--   pog_police_drivers.command(id, {mode = "follow", targetId = pog_adapter.playerVehicleId(), gap = 12})

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_adapter" }

M.VEHICLE_EXTENSION = "pog_driver"

M.SETTINGS = {
  ["drivers.poseHz"] = { type = "integer", default = 30, min = 5, max = 60,
    description = "How often each police car receives its target's pose (M0 measured 30 Hz)." },
  -- 25 m/s (56 mph): M0 validated the controller up to 18 m/s; this leaves headroom for
  -- matching traffic while M1 is tested in game. Raised once the run sheet confirms it.
  ["drivers.maxSpeed"] = { type = "number", default = 25, min = 5, max = 70,
    description = "Hard cap on the speed our driver asks for, m/s." },
  ["drivers.raceMaxSpeed"] = { type = "number", default = 80, min = 20, max = 90,
    description = "Hard cap on the speed of the race driver (racing line on a fed corridor), m/s." },
  ["drivers.followGap"] = { type = "number", default = 10, min = 3, max = 60,
    description = "Default follow distance, police front bumper to target rear bumper, m." },
  ["drivers.lateralGap"] = { type = "number", default = 0.5, min = 0.2, max = 3,
    description = "Side clearance when holding beside a car, m (offset = half widths + this)." },
}

-- true: the mode needs the target's pose fed at drivers.poseHz.
M.MODES = { idle = false, stop = false, aiTraffic = false, aiGoto = false, aiFollow = false, aiChase = false,
  follow = true, holdBeside = true, matchSpeed = true, pit = true, boxLead = true, race = false, kturn = false }

-- A three-point turn carries its road: a point on its middle, the way the car points, the usable half-width.
local KTURN_KEYS = { "ax", "ay", "ex", "ey", "halfWidth" }

-- Modes that take a target but work without one (its pose is fed when the command names one).
M.OPTIONAL_TARGET = { race = true }

M.MAX_OBSTACLES = 8                -- per corridor (the race driver plans around this many)
M.MAX_CORRIDOR_POINTS = 120        -- centre points per corridor

local POSE_BUDGET_MS = 1.0
local SAFETY_HZ = 2
local YAW_SMOOTHING = 0.5          -- low-pass factor for the target yaw-rate estimate
local DEFAULT_TARGET_DIMS = { length = 4.6, width = 1.9 }
local DEFAULT_OWN_DIMS = { length = 5.0, width = 2.0, front = 2.5 }

local state = { ctx = nil, units = {}, cfgSeq = 0, cmdSeq = 0, seq = 0 }

local function adapter() return rawget(_G, "pog_adapter") end
local function log() return rawget(_G, "pog_core_log") end
local function events() return rawget(_G, "pog_core_events") end

local function now()
  return state.ctx and state.ctx.scheduler.time() or 0
end

local function wrap(a)
  a = a % (2 * math.pi)
  if a > math.pi then a = a - 2 * math.pi end
  return a
end

local function call(vehId, fn, arg)
  return adapter().callVehicleExtension(vehId, M.VEHICLE_EXTENSION, fn, arg)
end

-- True when the unit's mode is fed the pose of its target.
local function wantsTarget(unit)
  local mode = unit.cmd and unit.cmd.mode
  return (M.MODES[mode] or M.OPTIONAL_TARGET[mode]) and unit.targetId ~= nil
end

local function configure(unit)
  local cfg = state.ctx.config
  state.cfgSeq = state.cfgSeq + 1
  call(unit.vehId, "configure", {
    unitId = unit.vehId, cfgSeq = state.cfgSeq, length = unit.dims.length, width = unit.dims.width,
    front = unit.dims.front, maxSpeed = cfg.get("drivers.maxSpeed"), followGap = cfg.get("drivers.followGap"),
    lateralGap = cfg.get("drivers.lateralGap"), raceMaxSpeed = cfg.get("drivers.raceMaxSpeed"),
  })
end

local function send(unit)
  state.cmdSeq = state.cmdSeq + 1
  local c = unit.cmd
  call(unit.vehId, "command", { mode = c.mode, gap = c.gap, side = c.side, along = c.along, speedCap = c.speedCap,
    node = c.node, targetId = c.targetId, aggression = c.aggression, hot = c.hot, offset = c.offset, box = c.box,
    squeeze = c.squeeze, pass = c.pass, closing = c.closing, cmdSeq = state.cmdSeq, catchUp = c.catchUp,
    ax = c.ax, ay = c.ay, ex = c.ex, ey = c.ey, halfWidth = c.halfWidth })
end

--- Target pose packed for pog_driver.setTarget, or nil if unreadable/implausible.
function M.packTarget(unit)
  local a = adapter()
  local pose = a.pose(unit.targetId)
  if not pose or not pose.valid then
    return nil
  end
  local fl = math.sqrt(pose.dir.x ^ 2 + pose.dir.y ^ 2)
  if fl < 1e-6 then
    return nil
  end
  local fx, fy = pose.dir.x / fl, pose.dir.y / fl
  local box = a.liveBox(unit.targetId)
  local center = box and box.center or pose.pos
  local length = box and box.length or DEFAULT_TARGET_DIMS.length
  local width = box and box.width or DEFAULT_TARGET_DIMS.width
  local t = now()
  local heading = math.atan2(fy, fx)
  local track = unit.track
  if track and t > track.t then
    local rate = wrap(heading - track.heading) / (t - track.t)
    unit.yawRate = (unit.yawRate or 0) * YAW_SMOOTHING + rate * (1 - YAW_SMOOTHING)
  end
  unit.track = { heading = heading, t = t }
  state.seq = state.seq + 1
  return {
    seq = state.seq, t = t, fx = fx, fy = fy, vx = pose.vel.x, vy = pose.vel.y, length = length, width = width,
    rearX = center.x - fx * length / 2, rearY = center.y - fy * length / 2,
    frontX = center.x + fx * length / 2, frontY = center.y + fy * length / 2, yawRate = unit.yawRate or 0,
  }
end

local function feed()
  for _, unit in pairs(state.units) do
    if wantsTarget(unit) then
      local packed = M.packTarget(unit)
      if packed then
        call(unit.vehId, "setTarget", packed)
      else
        unit.skippedPoses = (unit.skippedPoses or 0) + 1
      end
    end
  end
end

local function abort(unit, reason)
  unit.abortReason, unit.gePaused = reason, true
  log().warn("drivers", "car %d stopped: %s", unit.vehId, reason)
  events().emit("drivers.aborted", { vehId = unit.vehId, reason = reason })
end

local function safety()
  for _, unit in pairs(state.units) do
    if not adapter().exists(unit.vehId) then
      M.detach(unit.vehId)
    elseif wantsTarget(unit) and not adapter().exists(unit.targetId) then
      unit.cmd = { mode = "stop" }
      send(unit)
      abort(unit, "targetGone")
    end
  end
end

--- Take control of a car: load pog_driver in it and configure it with the car's size.
function M.attach(vehId)
  if not state.ctx then
    return false, "drivers not started"
  end
  if state.units[vehId] then
    return true
  end
  local a = adapter()
  if not a.exists(vehId) then
    return false, "no vehicle " .. tostring(vehId)
  end
  -- The spawn box only fits a car that has not moved since it spawned (the first in-game run
  -- sent garbage sizes for parked pool cars: "badDims"), so pool cars use the size the pool
  -- measured at spawn.
  local pool = rawget(_G, "pog_police_pool")
  local dims = pool and pool.dimsOf and pool.dimsOf(vehId)
  local why
  if not dims then
    dims, why = a.dimensions(vehId)
  end
  if not dims then
    log().warn("drivers", "car %d: size unreadable (%s); assuming 5.0 x 2.0 m", vehId, tostring(why))
  end
  local unit = { vehId = vehId, dims = dims or DEFAULT_OWN_DIMS, cmd = { mode = "idle" }, attachedAt = now() }
  state.units[vehId] = unit
  a.queueLua(vehId, string.format("extensions.load(%q)", M.VEHICLE_EXTENSION))
  configure(unit)
  return true
end

--- Light bar of an attached car: 0 off, 1 lights, 2 lights and siren. Returns true if sent.
function M.setLights(vehId, n)
  local unit = state.units[vehId]
  if not unit or (n ~= 0 and n ~= 1 and n ~= 2) then
    return false
  end
  unit.lights = n
  call(vehId, "setLights", n)
  return true
end

--- Headlights of an attached car: 0 off, 1 low beam, 2 high beam. Returns true if sent.
function M.setHeadlights(vehId, n)
  local unit = state.units[vehId]
  if not unit or (n ~= 0 and n ~= 1 and n ~= 2) then
    return false
  end
  unit.headlights = n
  call(vehId, "setHeadlights", n)
  return true
end

--- Hand a car back (brake, park, stop reporting) and forget it.
function M.detach(vehId)
  local unit = state.units[vehId]
  if not unit then
    return false
  end
  if adapter().exists(vehId) then
    call(vehId, "release")
  end
  state.units[vehId] = nil
  return true
end

--- Command a car. cmd = { mode, targetId?, gap?, side? ("left"|"right"), along?, speedCap?, aggression?, hot?,
-- offset? (follow: lateral m, + left), box? (contact expected), squeeze? (boxLead: slow the target down),
-- pass? (race: ignore the gap to the target), closing? (m/s: gentlest approach to a slot at the target) }.
-- Race takes its road from setCorridor.
-- Attaches the car first if needed. Returns true, or false and a reason.
function M.command(vehId, cmd)
  if type(cmd) ~= "table" or M.MODES[cmd.mode] == nil then
    return false, "unknown mode " .. tostring(type(cmd) == "table" and cmd.mode or cmd)
  end
  if M.MODES[cmd.mode] and not (cmd.targetId and adapter().exists(cmd.targetId)) then
    return false, cmd.mode .. " needs an existing targetId"
  end
  if M.OPTIONAL_TARGET[cmd.mode] and cmd.targetId ~= nil and not adapter().exists(cmd.targetId) then
    return false, cmd.mode .. " was given a targetId that does not exist"
  end
  if cmd.mode == "aiGoto" and (type(cmd.node) ~= "string" or cmd.node == "") then
    return false, "aiGoto needs a road node name"
  end
  if (cmd.mode == "aiFollow" or cmd.mode == "aiChase") and not (cmd.targetId and adapter().exists(cmd.targetId)) then
    return false, cmd.mode .. " needs an existing targetId"
  end
  if cmd.mode == "kturn" then
    for _, key in ipairs(KTURN_KEYS) do
      local v = cmd[key]
      if type(v) ~= "number" or v ~= v or math.abs(v) == math.huge then
        return false, "kturn needs a finite " .. key
      end
    end
  end
  if cmd.side ~= nil and cmd.side ~= "left" and cmd.side ~= "right" then
    return false, "side must be \"left\" or \"right\""
  end
  for _, key in ipairs({ "gap", "along", "speedCap", "aggression", "offset", "closing" }) do
    local v = cmd[key]
    if v ~= nil and (type(v) ~= "number" or v ~= v or math.abs(v) == math.huge) then
      return false, key .. " must be a finite number"
    end
  end
  if not state.units[vehId] then
    local ok, err = M.attach(vehId)
    if not ok then
      return false, err
    end
  end
  local unit = state.units[vehId]
  local changed = unit.cmd.mode ~= cmd.mode
  unit.cmd = { mode = cmd.mode, gap = cmd.gap, side = cmd.side, along = cmd.along, speedCap = cmd.speedCap,
    node = cmd.node, targetId = (cmd.mode == "aiFollow" or cmd.mode == "aiChase") and cmd.targetId or nil,
    aggression = cmd.aggression, hot = cmd.hot and true or nil, offset = cmd.offset, box = cmd.box and true or nil,
    squeeze = cmd.squeeze and true or nil, pass = cmd.pass and true or nil, closing = cmd.closing,
    catchUp = cmd.catchUp and true or nil }
  if cmd.mode == "kturn" then
    for _, key in ipairs(KTURN_KEYS) do unit.cmd[key] = cmd[key] end
  end
  if unit.targetId ~= cmd.targetId then
    unit.track, unit.yawRate = nil, 0
  end
  unit.targetId = cmd.targetId
  unit.abortReason, unit.gePaused = nil, nil
  send(unit)
  if wantsTarget(unit) then
    local packed = M.packTarget(unit)
    if packed then call(vehId, "setTarget", packed) end
  end
  if changed then
    events().emit("drivers.modeChanged", { vehId = vehId, mode = cmd.mode })
  end
  return true
end

local function finite(v)
  return type(v) == "number" and v == v and math.abs(v) ~= math.huge
end

-- A number as short text: 2 decimals at most (1 cm), no trailing zeros.
local function short(v)
  local text = string.format("%.2f", v)
  if text:find(".", 1, true) then
    text = text:gsub("0+$", ""):gsub("%.$", "")
  end
  return text == "-0" and "0" or text
end

--- Race mode: send a car the road ahead. flat = { x, y, z, roomLeft, roomRight, speedCap, ... } (6 numbers
-- per centre point, world metres, speedCap <= 0 = none); meta = { vEnd = speed allowed at the corridor's
-- end (m/s, default 0), obstacles = { { x, y, vx, vy, length, width }, ... } (other cars; at most
-- MAX_OBSTACLES, nearest first), boost = rubber-band help 0..1 (pog_lib/rubber_band; default 0) }. Returns
-- true, or false and a reason.
function M.setCorridor(vehId, flat, meta)
  local unit = state.units[vehId]
  if not unit then
    return false, "not attached"
  end
  if unit.cmd.mode ~= "race" then
    return false, "not racing"
  end
  if type(flat) ~= "table" or #flat < 12 or #flat % 6 ~= 0 or #flat > 6 * M.MAX_CORRIDOR_POINTS then
    return false, "corridor needs 2 to " .. M.MAX_CORRIDOR_POINTS .. " points of 6 numbers"
  end
  local numbers = {}
  for i = 1, #flat do
    if not finite(flat[i]) then
      return false, "corridor has a value that is not a finite number"
    end
    numbers[i] = short(flat[i])
  end
  meta = type(meta) == "table" and meta or {}
  local obstacles = {}
  for _, ob in ipairs(type(meta.obstacles) == "table" and meta.obstacles or {}) do
    if #obstacles >= M.MAX_OBSTACLES then break end
    if type(ob) == "table" and finite(ob.x) and finite(ob.y) then
      obstacles[#obstacles + 1] = string.format("{x=%s,y=%s,vx=%s,vy=%s,length=%s,width=%s}", short(ob.x),
        short(ob.y), short(finite(ob.vx) and ob.vx or 0), short(finite(ob.vy) and ob.vy or 0),
        short(finite(ob.length) and ob.length or DEFAULT_TARGET_DIMS.length),
        short(finite(ob.width) and ob.width or DEFAULT_TARGET_DIMS.width))
    end
  end
  unit.corridors = (unit.corridors or 0) + 1
  -- Written out by hand: the general literal spends 17 digits on every number, and this is the
  -- largest message we send (hundreds of numbers, twice a second per car).
  local boost = finite(meta.boost) and math.max(0, math.min(1, meta.boost)) or 0
  local chunk = string.format("if %s then %s.setCorridor({seq=%d,vEnd=%.1f,boost=%.2f,flat={%s},obstacles={%s}}) end",
    M.VEHICLE_EXTENSION, M.VEHICLE_EXTENSION, unit.corridors, finite(meta.vEnd) and math.max(0, meta.vEnd) or 0,
    boost, table.concat(numbers, ","), table.concat(obstacles, ","))
  adapter().queueLua(vehId, chunk)
  return true
end

--- Telemetry from a car (called by pog_driver through queueGameEngineLua).
function M.onTelemetry(vehId, t)
  local unit = state.units[vehId]
  if not unit or type(t) ~= "table" then
    return
  end
  local wasAborted = unit.telemetry and unit.telemetry.aborted
  unit.telemetry, unit.telemetryAt = t, now()
  -- Engine calls in the car run inside pcall; surface each new failure once (a misspelt light bar call
  -- failed silently through the first two M2 runs).
  if type(t.lastError) == "string" and t.lastError ~= unit.loggedError then
    unit.loggedError = t.lastError
    log().warn("drivers", "car %d reports engine error: %s", vehId, t.lastError)
  end
  if t.aborted and not wasAborted then
    local reason = tostring(t.abortReason or "vehicle")
    if type(t.abortErr) == "number" and reason == "stuck" then
      reason = string.format("stuck (at s %.1f y %.1f, %.1f m/s)", t.abortS or 0, t.abortY or 0, t.abortSpeed or 0)
    elseif type(t.abortErr) == "number" then
      reason = string.format("%s (error %.1f m at s %.1f y %.1f, heading %.0f deg, %.1f m/s, %s)", reason,
        t.abortErr, t.abortS or 0, t.abortY or 0, t.abortHeadingDeg or 0, t.abortSpeed or 0,
        t.abortTrail and "trail" or "target frame")
    end
    abort(unit, reason)
  end
end

--- Latest telemetry of a car and when it arrived (scheduler time), or nil.
function M.telemetry(vehId)
  local unit = state.units[vehId]
  if not unit or not unit.telemetry then
    return nil
  end
  return unit.telemetry, unit.telemetryAt
end

function M.isAttached(vehId)
  return state.units[vehId] ~= nil
end

-- Subsystem ------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then
    config.defineAll(M.SETTINGS)
  end
end

local function startFeed(ctx)
  ctx.scheduler.cancelOwner("drivers.feed")
  ctx.scheduler.every("drivers.pose", ctx.config.get("drivers.poseHz"), feed,
    { owner = "drivers.feed", budgetMs = POSE_BUDGET_MS })
end

function M.pogStart(ctx)
  state.ctx = ctx
  if not ctx.config.isDefined("drivers.poseHz") then
    ctx.config.defineAll(M.SETTINGS)
  end
  startFeed(ctx)
  ctx.scheduler.every("drivers.safety", SAFETY_HZ, safety, { owner = "drivers" })
  ctx.events.on("pool.materialized", function(p) M.attach(p.vehId) end, "drivers")
  ctx.events.on("pool.dematerialized", function(p) M.detach(p.vehId) end, "drivers")
  ctx.events.on("config.changed", function(change)
    if change.key == "drivers.poseHz" then
      startFeed(ctx)
    elseif M.SETTINGS[change.key] then
      for _, unit in pairs(state.units) do
        configure(unit)
        send(unit)
      end
    end
  end, "drivers")
end

function M.pogLevelEnd()
  for vehId in pairs(state.units) do
    M.detach(vehId)
  end
end

function M.pogStop(ctx)
  M.pogLevelEnd()
  ctx.scheduler.cancelOwner("drivers")
  ctx.scheduler.cancelOwner("drivers.feed")
  ctx.events.offOwner("drivers")
  state.ctx = nil
end

function M.pogStatus()
  local units = {}
  for vehId, u in pairs(state.units) do
    local t = u.telemetry or {}
    units[vehId] = {
      mode = u.cmd.mode, reportedMode = t.mode, targetId = u.targetId, gapError = t.gapError,
      lateralError = t.lateralError, speed = t.speed, loopHz = t.loopHz, steerSign = t.steerSign,
      telemetryAge = u.telemetryAt and (now() - u.telemetryAt) or nil,
      aborted = (t.aborted or u.abortReason ~= nil) and true or false, abortReason = u.abortReason or t.abortReason,
      skippedPoses = u.skippedPoses, lastError = t.lastError, pitPhase = t.pitPhase, pitResult = t.pitResult,
      raceState = t.raceState, gap = t.gap, grip = t.grip, gripScale = t.gripScale, remaining = t.remaining,
      corridors = u.corridors, stale = t.stale,
    }
  end
  return { units = units }
end

-- Test hook.
function M._state() return state end

return M

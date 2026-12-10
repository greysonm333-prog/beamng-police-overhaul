-- pog_chase_tactics: how a pursuing unit drives right now. Pure logic.
--
-- The brain says "pursue"; this module picks the way to do it, like a pursuit driver would:
--
--   intercept  far behind, on the road: drive hot (race aggression, no lane keeping) to the point
--              ahead where the unit can meet the suspect (pog_chase_predict), not to its tail
--   follow     close, on the road: vanilla AI follow at race aggression (it takes the racing line)
--   trail      the suspect or the unit is off the road: our controller follows the suspect's exact
--              tracks, which works where the road graph does not
--   pit        a PIT manoeuvre with our precise driver, only when it is realistic: a serious chase,
--              moderate speed, the unit right behind and lined up, a straight road ahead
--
--   local T = pog_chase_tactics
--   local tac = T.new()
--   local d = T.decide(tac, inp)   -- { mode, node?, side?, changed, reason }
--
-- inp = {
--   t,                      -- s, simulation clock
--   seen,                   -- the unit sees the suspect
--   dist,                   -- m, unit to suspect (2D)
--   suspectSpeed,           -- m/s
--   suspectRoadDist,        -- m outside the closest road's edge (pog_chase_roads.offRoadDistance; nil = on road)
--   unitRoadDist,           -- m the unit is outside the closest road's edge
--   intercept,              -- nil or { node, reachable } from pog_chase_predict.intercept
--   along, lateral,         -- m, unit position in the suspect's frame (along < 0 = behind; lateral > 0 = left)
--   relHeading,             -- rad, unit heading minus suspect heading
--   straightAhead,          -- the predicted road ahead of the suspect is straight enough for a PIT
--   heatLevel,              -- pog_chase_heat.level
--   pursuitAge,             -- s since the pursuit started
--   pitEnabled,             -- setting chase.pitEnabled and pog_chase_pit allows it (room, bystanders, backup)
--   pitSide, pitMaxSpeed,   -- from pog_chase_pit: the side to push from, the speed limit (nil = own defaults)
--   pitWhy,                 -- why pog_chase_pit does not allow it (the call-off reason of a running PIT)
--   pitPhase, pitResult,    -- from the unit's driver telemetry, only when newer than the PIT command
--   controllerFailed,       -- our controller (trail, pit) gave up this tick (not stuck): fall back to AI
-- }
--
-- Every choice is kept for at least HOLD_S (no flapping), except safety switches: going off-road
-- forces trail at once, and a PIT that stops being safe is called off at once.

local M = {}

M.MODES = { intercept = true, follow = true, trail = true, pit = true }

M.DEFAULTS = {
  holdS = 2.0,               -- s a choice is kept before another one is made
  interceptEnterM = 80.0,    -- m: farther than this, go for the intercept point
  interceptExitM = 45.0,     -- m: closer than this, follow
  offroadEnterM = 6.0,       -- m outside the road edge: off-road
  offroadExitM = 2.0,        -- m outside the edge: back on the road
  pitMinHeat = 3,            -- heat level that allows a PIT ...
  pitMinAgeS = 20.0,         -- ... or a pursuit at least this old
  pitMinSpeed = 8.0,         -- m/s (~18 mph): slower, the unit just boxes or follows
  pitMaxSpeed = 40.3,        -- m/s (90 mph) when the caller gives no limit (pog_chase_pit sets inp.pitMaxSpeed)
  pitAbortMargin = 3.0,      -- m/s: a running PIT is called off this far above the limit
  pitSlowMargin = 2.0,       -- m/s: ... and, before the push, this far below pitMinSpeed (it gets boxed in)
  pitMaxBehindM = 25.0,      -- m: the unit must be within this behind the suspect's rear
  pitMaxAheadM = 2.0,        -- m: ... and not already past it
  pitMaxLateralM = 4.0,      -- m: roughly in the same lane or the next
  pitMaxHeading = 0.35,      -- rad (~20 deg) heading difference
  pitCooldownS = 8.0,        -- s after an attempt before the next one
  pitMaxAttempts = 8,        -- attempts per pursuit (three made a unit give up for the rest of a long chase)
  pitTimeoutS = 16.0,        -- s: a PIT whose driver never reports an end is called off
  pitFollowS = 3.0,          -- s of steady following before a PIT starts
  controllerBackoffS = 8.0,  -- s without trail or PIT after our controller gave up (vanilla AI follows)
}

--- A new tactics state. overrides: DEFAULTS keys.
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return {
    cfg = cfg, mode = nil, since = -math.huge, suspectOff = false, unitOff = false, noControllerUntil = -math.huge,
    pit = { attempts = 0, lastEnd = -math.huge, startedAt = nil, side = nil, results = {} },
    lastReason = nil,
  }
end

--- Forget the pursuit (a new one starts from scratch). Keeps the configuration.
function M.reset(tac)
  local fresh = M.new()
  fresh.cfg = tac.cfg
  for k in pairs(tac) do tac[k] = nil end
  for k, v in pairs(fresh) do tac[k] = v end
end

local function offroad(isOff, dist, enter, exit)
  if dist == nil then
    return false
  end
  if isOff then
    return dist > exit
  end
  return dist > enter
end

-- Why a PIT may not start now (nil = it may).
local function pitBlocker(tac, inp)
  local c, p = tac.cfg, tac.pit
  if not inp.pitEnabled then return "disabled" end
  if not inp.seen then return "not seen" end
  if (inp.heatLevel or 0) < c.pitMinHeat and (inp.pursuitAge or 0) < c.pitMinAgeS then return "not serious yet" end
  if p.attempts >= c.pitMaxAttempts then return "attempts used" end
  if inp.t - p.lastEnd < c.pitCooldownS then return "cooldown" end
  local v = inp.suspectSpeed or 0
  if v < c.pitMinSpeed or v > (inp.pitMaxSpeed or c.pitMaxSpeed) then return "speed" end
  local along, lateral = inp.along, inp.lateral
  if not along or along < -c.pitMaxBehindM or along > c.pitMaxAheadM then return "position" end
  if not lateral or math.abs(lateral) > c.pitMaxLateralM then return "position" end
  if math.abs(inp.relHeading or math.pi) > c.pitMaxHeading then return "heading" end
  if not inp.straightAhead then return "bend ahead" end
  if tac.mode ~= "follow" or inp.t - tac.since < c.pitFollowS then return "settling" end
  return nil
end

-- Why a running PIT must stop now (nil = carry on).
local function pitStopper(tac, inp)
  local c, p = tac.cfg, tac.pit
  if inp.pitPhase == "clear" then return "done" end
  if not inp.pitEnabled then return inp.pitWhy or "disabled" end
  if not inp.seen then return "lost sight" end
  if (inp.suspectSpeed or 0) > (inp.pitMaxSpeed or c.pitMaxSpeed) + c.pitAbortMargin then return "too fast" end
  if inp.pitPhase ~= "contact" and (inp.suspectSpeed or 0) < c.pitMinSpeed - c.pitSlowMargin then
    return "too slow"
  end
  if inp.t - p.startedAt > c.pitTimeoutS then return "timeout" end
  return nil
end

local function switch(tac, mode, t, reason)
  local changed = tac.mode ~= mode
  if changed then
    tac.mode, tac.since = mode, t
  end
  tac.lastReason = reason
  return changed
end

local function endPit(tac, t, why, result)
  local p = tac.pit
  p.lastEnd, p.startedAt = t, nil
  p.results[#p.results + 1] = result or why
  if #p.results > 10 then table.remove(p.results, 1) end
  p.lastResult = result or why
end

--- Decide this tick's tactic. Returns { mode, node, side, changed, reason }.
function M.decide(tac, inp)
  local c, t = tac.cfg, inp.t
  tac.suspectOff = offroad(tac.suspectOff, inp.suspectRoadDist, c.offroadEnterM, c.offroadExitM)
  tac.unitOff = offroad(tac.unitOff, inp.unitRoadDist, c.offroadEnterM, c.offroadExitM)
  local off = tac.suspectOff or tac.unitOff
  if inp.controllerFailed then
    tac.noControllerUntil = t + c.controllerBackoffS
  end
  local controllerOk = t >= tac.noControllerUntil

  -- A PIT in progress: carry on unless it ended or turned unsafe (going off-road ends it too).
  if tac.mode == "pit" then
    local stop = (not controllerOk and "driver abort") or (off and "off-road") or pitStopper(tac, inp)
    if not stop then
      return { mode = "pit", side = tac.pit.side, changed = false, reason = "pit" }
    end
    endPit(tac, t, stop, stop == "done" and inp.pitResult or nil)
    local mode = (off and controllerOk) and "trail" or "follow"
    switch(tac, mode, t, "pit " .. (tac.pit.lastResult or stop))
    return { mode = mode, changed = true, reason = tac.lastReason, pitEnded = tac.pit.lastResult }
  end

  if off and controllerOk then
    local changed = switch(tac, "trail", t, tac.suspectOff and "suspect off-road" or "unit off-road")
    return { mode = "trail", changed = changed, reason = tac.lastReason }
  end

  local held = tac.mode ~= nil and t - tac.since < c.holdS and tac.mode ~= "trail" and not off
  if held then
    local ic = inp.intercept
    if tac.mode == "intercept" and ic and ic.reachable and ic.node then tac.node = ic.node end
    return { mode = tac.mode, node = tac.mode == "intercept" and tac.node or nil, changed = false,
      reason = tac.lastReason }
  end

  if off then -- our controller is backing off: vanilla AI follows, off-road or not
    local changed = switch(tac, "follow", t, "follow (driver backoff)")
    return { mode = "follow", changed = changed, reason = tac.lastReason }
  end

  if controllerOk and not pitBlocker(tac, inp) then
    local p = tac.pit
    p.attempts, p.startedAt = p.attempts + 1, t
    p.side = inp.pitSide or ((inp.lateral or 0) >= 0 and "left" or "right")
    switch(tac, "pit", t, "pit " .. p.side)
    return { mode = "pit", side = p.side, changed = true, reason = tac.lastReason }
  end

  local dist = inp.dist or math.huge
  local far = tac.mode == "intercept" and dist > c.interceptExitM or dist > c.interceptEnterM
  local ic = inp.intercept
  if far and ic and ic.reachable and ic.node then
    local changed = switch(tac, "intercept", t, "intercept")
    tac.node = ic.node
    return { mode = "intercept", node = ic.node, changed = changed, reason = tac.lastReason }
  end
  local changed = switch(tac, "follow", t, far and "follow (no intercept)" or "follow")
  return { mode = "follow", changed = changed, reason = tac.lastReason }
end

--- Unit position in the suspect's frame: along (m, + ahead of the suspect's centre) and lateral
-- (m, + to its left), from 2D positions and the suspect's heading vector.
function M.frame(suspectPos, suspectDir, unitPos)
  local fx, fy = suspectDir.x, suspectDir.y
  local l = math.sqrt(fx * fx + fy * fy)
  if l < 1e-9 then
    return nil, nil
  end
  fx, fy = fx / l, fy / l
  local dx, dy = unitPos.x - suspectPos.x, unitPos.y - suspectPos.y
  return dx * fx + dy * fy, -dx * fy + dy * fx
end

--- Heading difference (rad, -pi..pi) between two 2D direction vectors.
function M.headingDiff(a, b)
  local d = math.atan2(a.y, a.x) - math.atan2(b.y, b.x)
  while d > math.pi do d = d - 2 * math.pi end
  while d < -math.pi do d = d + 2 * math.pi end
  return d
end

--- Status for logs and the debug overlay.
function M.status(tac)
  local p = tac.pit
  return { mode = tac.mode, reason = tac.lastReason, suspectOffroad = tac.suspectOff, unitOffroad = tac.unitOff,
    pitAttempts = p.attempts, pitLastResult = p.lastResult, pitActive = p.startedAt ~= nil }
end

return M

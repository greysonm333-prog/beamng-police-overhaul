-- pog_chase_perception: can a police unit see the suspect, and what does its radar read?
-- Pure logic: the line-of-sight ray is passed in as a function, so tests need no engine.
--
--   local P = pog_chase_perception
--   local eye = P.newEye()
--   local seen, why = P.look(eye, dt, unitPose, targetPose, { ray = fn, night = false, targetLightsOff = false })
--   local reading = P.radar(unitPose, targetPose, { ray = fn })   -- nil or { speed, distance }
--
-- unitPose / targetPose = { pos = {x,y,z}, dir = {x,y} (unit heading), vel = {x,y} }.
-- ray(from, to) returns the distance to the first static hit, or nil if the line is clear.
--
-- Eyes (design doc "Perception"):
--   * range VIEW_RANGE_M by day; at night NIGHT_RANGE_M, or NIGHT_DARK_RANGE_M when the
--     suspect drives with lights off (a later milestone adds rain and traffic occlusion);
--   * a forward cone of VIEW_HALF_ANGLE_DEG plus a short all-round "awareness" radius
--     (mirrors, side windows);
--   * line of sight from the officer's eye height to the target's roof and centre: either
--     ray clear counts;
--   * hysteresis: ACQUIRE_S of continuous visibility to acquire, LOSE_S without it to lose,
--     so one blocked ray (a lamp post) does not drop a pursuit.

local M = {}

M.VIEW_RANGE_M = 220.0
M.NIGHT_RANGE_M = 140.0
M.NIGHT_DARK_RANGE_M = 70.0
M.VIEW_HALF_ANGLE_DEG = 70.0
M.AWARENESS_M = 25.0          -- m: seen in any direction this close
M.EYE_HEIGHT_M = 1.3          -- m above the unit's position
M.TARGET_HEIGHTS_M = { 1.4, 0.7 } -- m above the target's position (roof line, body centre)
M.ACQUIRE_S = 0.4
M.LOSE_S = 1.2

M.RADAR_RANGE_M = 250.0
M.RADAR_HALF_ANGLE_DEG = 25.0 -- moving radar antenna: front and rear
M.RADAR_MIN_SPEED = 2.0       -- m/s: below this nothing is reported

local function d2(a, b)
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- Angle (deg) between the unit's heading and the direction to `p`.
local function bearingDeg(unit, p)
  local dx, dy = p.x - unit.pos.x, p.y - unit.pos.y
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1e-6 then
    return 0
  end
  local c = (dx * unit.dir.x + dy * unit.dir.y) / len
  return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

--- Viewing range for the conditions.
function M.range(opts)
  if opts and opts.night then
    return opts.targetLightsOff and M.NIGHT_DARK_RANGE_M or M.NIGHT_RANGE_M
  end
  return M.VIEW_RANGE_M
end

--- One instant: is the target visible from the unit? Returns visible, reason, distance.
-- reason is "range", "cone" or "blocked" when not visible.
function M.visibleNow(unit, target, opts)
  opts = opts or {}
  local dist = d2(unit.pos, target.pos)
  if dist > M.range(opts) then
    return false, "range", dist
  end
  if dist > M.AWARENESS_M and bearingDeg(unit, target.pos) > M.VIEW_HALF_ANGLE_DEG then
    return false, "cone", dist
  end
  if opts.ray then
    local eye = { x = unit.pos.x, y = unit.pos.y, z = (unit.pos.z or 0) + M.EYE_HEIGHT_M }
    local clear = false
    for _, h in ipairs(M.TARGET_HEIGHTS_M) do
      local to = { x = target.pos.x, y = target.pos.y, z = (target.pos.z or 0) + h }
      if opts.ray(eye, to) == nil then
        clear = true
        break
      end
    end
    if not clear then
      return false, "blocked", dist
    end
  end
  return true, nil, dist
end

--- A unit's eyes: visibility with hysteresis.
function M.newEye()
  return { seen = false, visibleFor = 0, hiddenFor = 0, lastReason = nil, distance = nil }
end

--- Advance the eye by dt seconds. Returns seen (after hysteresis), reason (why not visible
-- right now, or nil), distance.
function M.look(eye, dt, unit, target, opts)
  local vis, reason, dist = M.visibleNow(unit, target, opts)
  eye.lastReason, eye.distance = reason, dist
  if vis then
    eye.visibleFor, eye.hiddenFor = eye.visibleFor + dt, 0
    if not eye.seen and eye.visibleFor >= M.ACQUIRE_S then
      eye.seen = true
    end
  else
    eye.hiddenFor, eye.visibleFor = eye.hiddenFor + dt, 0
    if eye.seen and eye.hiddenFor >= M.LOSE_S then
      eye.seen = false
    end
  end
  return eye.seen, reason, dist
end

--- Moving radar reading of the target, or nil. The beam covers RADAR_HALF_ANGLE_DEG around
-- the unit's heading, both ahead and behind, out to RADAR_RANGE_M, and needs line of sight.
-- Returns { speed (m/s, the target's ground speed), distance }.
function M.radar(unit, target, opts)
  local dist = d2(unit.pos, target.pos)
  if dist > M.RADAR_RANGE_M then
    return nil
  end
  local b = bearingDeg(unit, target.pos)
  if b > M.RADAR_HALF_ANGLE_DEG and b < 180 - M.RADAR_HALF_ANGLE_DEG then
    return nil
  end
  local speed = math.sqrt((target.vel.x or 0) ^ 2 + (target.vel.y or 0) ^ 2)
  if speed < M.RADAR_MIN_SPEED then
    return nil
  end
  if opts and opts.ray then
    local from = { x = unit.pos.x, y = unit.pos.y, z = (unit.pos.z or 0) + M.EYE_HEIGHT_M }
    local to = { x = target.pos.x, y = target.pos.y, z = (target.pos.z or 0) + M.TARGET_HEIGHTS_M[2] }
    if opts.ray(from, to) ~= nil then
      return nil
    end
  end
  return { speed = speed, distance = dist }
end

return M

-- pog_chase_marksman: how well an officer shoots right now. Pure logic, no engine calls.
--
-- Greyson's pick (2026-12-10): shots start loose and tighten the longer an officer holds a clear line on
-- you; speed, distance and night make them miss more. That keeps it fair and makes juking pay off.
--
-- One number comes out: the factor the weapon's own spread (pog_lib/ballistics_data spreadDeg, 1 sigma) is
-- multiplied by for this shot. It is the product of
--
--   aim       LOOSE for an officer who has just come onto the target, falling to TIGHT while he keeps a
--             clear line on it ("settle", 0..1). Losing the line (sight blocked, someone in the way) throws
--             the aim away within LOSE_S. Swerving does too: what counts is how hard the target accelerates
--             across the officer's line of sight (JUKE_*), so a steady car is tracked and a weaving one is
--             not. Settling takes longer at range.
--   crossing  a target moving across the line of sight (angular speed) is harder than one coming or going;
--   speed     a fast car is a bouncing car, even dead ahead;
--   own       the officer's own car moving and bumping (pog_lib/gun_steadiness, the player's rule);
--   distance  beyond the comfortable part of the weapon's range the error grows faster than the angle;
--   night     darkness, less so when the target shows lights or sits in the unit's headlights;
--   stance    how the officer holds the gun (pog_chase_firepos: braced over the hood, two hands out of the
--             passenger window, one hand out of the driver's, leaning out to fire ahead);
--   1 / accuracy   the setting chase.policeAccuracy.
--
--   local Mk = pog_chase_marksman
--   local aim = Mk.new()
--   Mk.track(aim, { dt, holding, ownVel, targetVel, los = {x, y} unit, dist })     -- every chase tick
--   local k = Mk.scale(aim, { dist, range, targetVel, ownVel, los, night, targetLit, stance, accuracy })
--   Mk.hitChance(spreadDeg * k, dist, halfWidth, halfHeight)                       -- tuning aid, 0..1

local S = require("pog_lib/gun_steadiness")

local M = {}

M.LOOSE = 5.0              -- aim factor of a snap shot
M.TIGHT = 2.0              -- aim factor of a settled officer (still under stress: no test bench)
M.SETTLE_S = 4.0           -- s of a clear line to settle at point-blank range ...
M.SETTLE_PER_M = 0.03      -- ... plus this many s per m of distance (5.5 s at 50 m, 8.5 s at 150 m)
M.LOSE_S = 0.6             -- s without a clear line that throws a settled aim away
M.JUKE_ACCEL_MIN = 3.0     -- m/s^2 across the line of sight: below this the target counts as steady
M.JUKE_ACCEL_REF = 8.0     -- m/s^2 above the minimum that costs the full rate ...
M.JUKE_LOSS_PER_S = 2.5    -- ... of this much settle per second (hard weaving beats settling)
M.MAX_ACCEL = 80.0         -- m/s^2: a larger change between two ticks is a teleport or reset
M.CROSS_REF = 0.35         -- rad/s (20 deg/s) of angular speed that gives the full crossing term
M.CROSS_MAX_ADD = 2.0      -- added to the factor at CROSS_REF (three times the spread)
M.SPEED_REF = 30.0         -- m/s (67 mph): a target this fast gives the full speed term
M.SPEED_MAX_ADD = 0.5
M.DIST_MAX_ADD = 1.0       -- added at the weapon's effective range (quadratic in distance / range)
M.NIGHT_DARK = 1.8         -- factor at night for a dark target
M.NIGHT_LIT = 1.3          -- factor at night for a target that shows lights or is lit by the unit
M.MAX_SCALE = 14.0         -- cap of the product
M.MIN_SCALE = 1.0

local function clamp01(x) return x < 0 and 0 or (x > 1 and 1 or x) end

--- A new aim state (one per officer).
function M.new()
  return { settle = 0, steady = S.new(), perp = nil, juke = 0 }
end

--- Forget the aim (the officer changed targets, the unit went back to the pool).
function M.reset(aim)
  aim.settle, aim.perp, aim.juke = 0, nil, 0
  S.reset(aim.steady)
end

-- Speed of the target relative to the officer across the line of sight (signed, m/s; + to the left).
local function across(inp)
  local los = inp.los
  if not los then return 0 end
  local tv, ov = inp.targetVel or { x = 0, y = 0 }, inp.ownVel or { x = 0, y = 0 }
  local rx, ry = tv.x - ov.x, tv.y - ov.y
  return -los.y * rx + los.x * ry
end

--- One tick of tracking. inp = { dt, holding (the officer sees the target and has a clear line on it),
--   ownVel, targetVel ({x, y, z} m/s), los (unit vector officer -> target, {x, y}), dist (m) }.
-- Returns the settle value 0..1.
function M.track(aim, inp)
  local dt = math.max(0, inp.dt or 0)
  S.update(aim.steady, inp.ownVel, dt)
  local perp = across(inp)
  local juke = 0
  if aim.perp ~= nil and dt > 0 then
    local accel = math.abs(perp - aim.perp) / dt
    if accel <= M.MAX_ACCEL then juke = accel end
  end
  aim.perp, aim.juke = inp.los and perp or nil, juke
  if not inp.holding then
    aim.settle = clamp01(aim.settle - dt / M.LOSE_S)
    return aim.settle
  end
  local settleS = M.SETTLE_S + M.SETTLE_PER_M * math.max(0, inp.dist or 0)
  local gain = dt / settleS
  local loss = M.JUKE_LOSS_PER_S * clamp01((juke - M.JUKE_ACCEL_MIN) / M.JUKE_ACCEL_REF) * dt
  aim.settle = clamp01(aim.settle + gain - loss)
  return aim.settle
end

--- Spread factor for a shot now. inp = { dist, range (the weapon's effective range, m), targetVel, ownVel,
--   los, night, targetLit, stance (factor from pog_chase_firepos, default 1), accuracy (setting, default 1) }.
-- Returns the factor and its parts (for status pages and tests).
function M.scale(aim, inp)
  local s = aim.settle
  local eased = s * s * (3 - 2 * s) -- the last part of settling is the slowest
  local parts = {}
  parts.aim = M.LOOSE + (M.TIGHT - M.LOOSE) * eased
  local dist = math.max(1, inp.dist or 1)
  parts.crossing = 1 + M.CROSS_MAX_ADD * clamp01(math.abs(across(inp)) / dist / M.CROSS_REF)
  local tv = inp.targetVel or { x = 0, y = 0 }
  parts.speed = 1 + M.SPEED_MAX_ADD * clamp01(math.sqrt(tv.x * tv.x + tv.y * tv.y) / M.SPEED_REF)
  parts.own = S.factor(aim.steady, 1)
  local far = dist / math.max(1, inp.range or dist)
  parts.distance = 1 + M.DIST_MAX_ADD * math.min(1.5, far) ^ 2
  parts.night = inp.night and (inp.targetLit and M.NIGHT_LIT or M.NIGHT_DARK) or 1
  parts.stance = inp.stance or 1
  local accuracy = math.max(0.1, inp.accuracy or 1)
  local k = parts.aim * parts.crossing * parts.speed * parts.own * parts.distance * parts.night * parts.stance
    / accuracy
  k = math.max(M.MIN_SCALE, math.min(M.MAX_SCALE, k))
  return k, parts
end

-- Error function (Abramowitz and Stegun 7.1.26, error below 1.5e-7).
local function erf(x)
  local sign = x < 0 and -1 or 1
  x = math.abs(x)
  local t = 1 / (1 + 0.3275911 * x)
  local y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592)
    * t * math.exp(-x * x)
  return sign * y
end

--- Chance (0..1) that a round with angular error sigmaDeg (1 sigma per axis) aimed at the middle of a
-- rectangle halfWidth x halfHeight (m) at dist (m) lands on it. For tuning and tests: a car from behind is
-- about 0.95 x 0.7, side-on 2.3 x 0.7.
function M.hitChance(sigmaDeg, dist, halfWidth, halfHeight)
  local sigma = dist * math.tan(math.rad(sigmaDeg))
  if sigma <= 1e-9 then return 1 end
  return erf(halfWidth / (sigma * math.sqrt(2))) * erf(halfHeight / (sigma * math.sqrt(2)))
end

--- For status pages.
function M.status(aim)
  return { settle = aim.settle, juke = aim.juke }
end

return M

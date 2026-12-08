-- pog_spike_driver_metrics: measurement maths for the driver spike (GE).
--
-- Pure logic, no BeamNG calls. The GE glue reads both cars' poses every frame
-- and hands plain numbers to these functions, so the same error definitions
-- apply to every mode ("ai" and "input") and are unit-tested outside the game.
--
-- Conventions match the vehicle-side controller (driverControl.lua):
--   * 2D horizontal geometry; a heading (fx, fy) is a unit vector, its left is (-fy, fx).
--   * The target frame has its origin at the centre of the target's rear bumper,
--     s forward along the target heading and y to its left.
--   * The police reference point is the centre of its front bumper.

local M = {}

M.MPS_TO_MPH = 2.236936

-- Settle tolerances: a phase is "settled" once both errors stay inside these
-- bands for the rest of the phase.
M.defaults = {
  settleLat = 0.3,   -- m
  settleLong = 0.75, -- m
  steadyFrom = 0.5,  -- fraction of the phase after which "steady" statistics start
}

-- Unit vector and length of (x, y); (0, 0, 0) for a zero vector.
function M.unit(x, y)
  local len = math.sqrt(x * x + y * y)
  if len < 1e-9 then
    return 0, 0, 0
  end
  return x / len, y / len, len
end

-- Wrap an angle in radians into (-pi, pi].
function M.wrapAngle(a)
  local twoPi = 2 * math.pi
  a = a % twoPi
  if a > math.pi then
    a = a - twoPi
  end
  return a
end

-- World point (px, py) in the frame at (ox, oy) with unit heading (fx, fy).
-- Returns s (along the heading) and y (to the left).
function M.toFrame(px, py, ox, oy, fx, fy)
  local dx, dy = px - ox, py - oy
  return dx * fx + dy * fy, -dx * fy + dy * fx
end

-- Extents of a car relative to its reference position and heading, from the
-- eight corners of its bounding box. corners = { {x, y, z}... } (world),
-- pos = {x, y}, (fx, fy) = heading. Returns { sMin, sMax, yMin, yMax } or nil.
function M.extentsFromCorners(corners, pos, fx, fy)
  if type(corners) ~= "table" or #corners == 0 then
    return nil
  end
  local ext = { sMin = math.huge, sMax = -math.huge, yMin = math.huge, yMax = -math.huge }
  for _, c in ipairs(corners) do
    local s, y = M.toFrame(c.x, c.y, pos.x, pos.y, fx, fy)
    ext.sMin, ext.sMax = math.min(ext.sMin, s), math.max(ext.sMax, s)
    ext.yMin, ext.yMax = math.min(ext.yMin, y), math.max(ext.yMax, y)
  end
  return ext
end

-- Fallback extents for a car of the given length and width whose reference
-- position is `refFromFront` metres behind its front bumper.
function M.assumedExtents(length, width, refFromFront)
  return { sMin = refFromFront - length, sMax = refFromFront, yMin = -width / 2, yMax = width / 2 }
end

-- Key points of a car from its reference position, heading and extents.
-- Returns { frontX, frontY, rearX, rearY, centreX, centreY, fx, fy, length, width }.
function M.carPoints(posX, posY, fx, fy, ext)
  local lx, ly = -fy, fx
  local yMid = (ext.yMin + ext.yMax) / 2
  local sMid = (ext.sMin + ext.sMax) / 2
  local function at(s, y)
    return posX + fx * s + lx * y, posY + fy * s + ly * y
  end
  local frontX, frontY = at(ext.sMax, yMid)
  local rearX, rearY = at(ext.sMin, yMid)
  local centreX, centreY = at(sMid, yMid)
  return {
    frontX = frontX, frontY = frontY, rearX = rearX, rearY = rearY,
    centreX = centreX, centreY = centreY, fx = fx, fy = fy,
    length = ext.sMax - ext.sMin, width = ext.yMax - ext.yMin,
  }
end

-- Desired police front-bumper position (s, y) in the target frame for a phase.
-- cfg = { followGap, pitLateral, side, rearAxleFraction }. Phases other than
-- "pitSetup"/"nudge" use the follow position. Must match driverControl.desiredPosition.
function M.desiredPosition(cfg, phase, targetLength)
  if phase == "pitSetup" or phase == "nudge" then
    return cfg.rearAxleFraction * targetLength, cfg.side * cfg.pitLateral
  end
  return -cfg.followGap, 0
end

-- Errors of the police car against a phase goal.
-- police, target: tables from carPoints. Returns eLat, eLong, s, y
-- (error = goal - actual, so + eLat means the police must move left).
function M.errors(cfg, phase, police, target)
  local s, y = M.toFrame(police.frontX, police.frontY, target.rearX, target.rearY, target.fx, target.fy)
  local sGoal, yGoal = M.desiredPosition(cfg, phase, target.length)
  return yGoal - y, sGoal - s, s, y
end

-- Same function as driverControl.luaLiteral (the two VMs cannot share a file).
-- Serialise a flat table of numbers, booleans and strings into a Lua table
-- literal, for messages between the vehicle and GE VMs. Keys that are not
-- plain identifiers, non-finite numbers and nested tables are dropped, so the
-- result is always safe to embed in a command string. Keys are sorted.
function M.luaLiteral(t)
  local keys = {}
  for k in pairs(t or {}) do
    if type(k) == "string" and string.find(k, "^[%a_][%w_]*$") then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    local v = t[k]
    local text
    if type(v) == "number" then
      if v == v and v ~= math.huge and v ~= -math.huge then
        text = string.format("%.9g", v)
      end
    elseif type(v) == "boolean" then
      text = tostring(v)
    elseif type(v) == "string" then
      text = string.format("%q", v)
    end
    if text then
      parts[#parts + 1] = k .. "=" .. text
    end
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

---------------------------------------------------------------------------
-- series statistics
---------------------------------------------------------------------------

-- Create an empty error series for one phase.
function M.newSeries()
  return { t = {}, lat = {}, long = {} }
end

-- Append one sample: t = seconds since the phase started.
function M.addSample(series, t, eLat, eLong)
  local n = #series.t + 1
  series.t[n], series.lat[n], series.long[n] = t, eLat, eLong
end

local function rmsMax(values, first)
  local sum, n, worst = 0, 0, 0
  for i = first, #values do
    local v = values[i]
    sum = sum + v * v
    n = n + 1
    if math.abs(v) > worst then
      worst = math.abs(v)
    end
  end
  if n == 0 then
    return nil, nil
  end
  return math.sqrt(sum / n), worst
end

-- Time (s since phase start) after which |lat| <= latTol and |long| <= longTol
-- hold for every remaining sample, or nil if the phase never settled.
function M.settleTime(series, latTol, longTol)
  local n = #series.t
  if n == 0 then
    return nil
  end
  local settledFrom = nil
  for i = n, 1, -1 do
    if math.abs(series.lat[i]) <= latTol and math.abs(series.long[i]) <= longTol then
      settledFrom = i
    else
      break
    end
  end
  if settledFrom == nil then
    return nil
  end
  return series.t[settledFrom]
end

local function round(x, digits)
  if x == nil then
    return nil
  end
  local m = 10 ^ (digits or 3)
  return math.floor(x * m + 0.5) / m
end

-- Summarise a phase series. Returns a JSON-friendly table:
-- { samples, duration, latRms, latMax, longRms, longMax,
--   latRmsSteady, latMaxSteady, longRmsSteady, settleTime }.
-- "Steady" statistics use the samples after opts.steadyFrom of the phase.
function M.summarize(series, opts)
  opts = opts or {}
  local settleLat = opts.settleLat or M.defaults.settleLat
  local settleLong = opts.settleLong or M.defaults.settleLong
  local steadyFrom = opts.steadyFrom or M.defaults.steadyFrom
  local n = #series.t
  local out = { samples = n }
  if n == 0 then
    return out
  end
  local duration = series.t[n]
  local firstSteady = n
  for i = 1, n do
    if series.t[i] >= duration * steadyFrom then
      firstSteady = i
      break
    end
  end
  local latRms, latMax = rmsMax(series.lat, 1)
  local longRms, longMax = rmsMax(series.long, 1)
  local latRmsS, latMaxS = rmsMax(series.lat, firstSteady)
  local longRmsS = rmsMax(series.long, firstSteady)
  out.duration = round(duration)
  out.latRms, out.latMax = round(latRms), round(latMax)
  out.longRms, out.longMax = round(longRms), round(longMax)
  out.latRmsSteady, out.latMaxSteady, out.longRmsSteady = round(latRmsS), round(latMaxS), round(longRmsS)
  out.settleTime = round(M.settleTime(series, settleLat, settleLong))
  return out
end

---------------------------------------------------------------------------
-- rates, yaw and contact
---------------------------------------------------------------------------

-- Event-rate meter: call M.tick(rate, now) on each event; M.rateHz gives the
-- mean rate and the worst gap. `now` is in seconds.
function M.newRate()
  return { count = 0, first = nil, last = nil, maxGap = 0 }
end

-- Record one event at time `now`.
function M.tick(rate, now)
  if rate.last ~= nil and now - rate.last > rate.maxGap then
    rate.maxGap = now - rate.last
  end
  rate.first = rate.first or now
  rate.last = now
  rate.count = rate.count + 1
end

-- Mean events per second between the first and last event, or nil.
function M.rateHz(rate)
  if rate.count < 2 or rate.last <= rate.first then
    return nil
  end
  return (rate.count - 1) / (rate.last - rate.first)
end

-- Largest absolute heading change (degrees) of a list of headings (rad)
-- relative to a reference heading.
function M.maxYawChangeDeg(refHeading, headings)
  local worst = 0
  for _, h in ipairs(headings) do
    local d = math.abs(M.wrapAngle(h - refHeading))
    if d > worst then
      worst = d
    end
  end
  return math.deg(worst)
end

-- Separating-axis test for two oriented rectangles in 2D. Each car is
-- { centreX, centreY, fx, fy, length, width } (carPoints output). Returns
-- true if they overlap or come within `margin` metres, and the smallest
-- separation found along the four axes (negative = overlap depth).
function M.rectsTouch(a, b, margin)
  margin = margin or 0
  local axes = { { a.fx, a.fy }, { -a.fy, a.fx }, { b.fx, b.fy }, { -b.fy, b.fx } }
  local dx, dy = b.centreX - a.centreX, b.centreY - a.centreY
  local best = -math.huge
  for _, ax in ipairs(axes) do
    local ux, uy = ax[1], ax[2]
    local function radius(car)
      local lx, ly = -car.fy, car.fx
      return math.abs(car.fx * ux + car.fy * uy) * car.length / 2 + math.abs(lx * ux + ly * uy) * car.width / 2
    end
    local gap = math.abs(dx * ux + dy * uy) - radius(a) - radius(b)
    if gap > best then
      best = gap
    end
  end
  return best <= margin, best
end

return M

-- pog_dragy_meter: Dragy-style run detector and timer. Pure logic, no engine calls.
--
--   local meter = pog_dragy_meter.new({ rollout = false, slopeLimitPct = 1.0 })
--   local out = meter:update({ t = 12.016, speed = 7.4, dist = 153.2, z = 41.0 })
--   for _, slip in ipairs(out.finished or {}) do ... end   -- a run just ended
--   meter:live()                                           -- state for the HUD
--
-- Samples: t = seconds on any steady clock (pog_dragy_main uses simulation time),
-- speed = horizontal ground speed in m/s, dist = cumulative horizontal distance in
-- metres (never decreasing), z = elevation in metres.
--
-- How timing works (docs/dragy.md has the full description):
--   * Standstill: speed <= STANDSTILL_SPEED for STANDSTILL_HOLD_S makes the meter
--     "ready". Leaving it starts a launch candidate, confirmed once speed reaches
--     LAUNCH_SPEED within LAUNCH_CONFIRM_S (the gap between the two thresholds is
--     hysteresis against physics jitter at rest). The start time is extrapolated
--     back to zero speed from the first two moving samples, so it falls between
--     frames, not on one.
--   * Every threshold crossing is interpolated inside the sample interval with a
--     constant-acceleration model: speed is linear in time, distance follows the
--     matching quadratic scaled to the measured distance. Constant acceleration is
--     therefore timed exactly at any frame rate.
--   * Rolling ranges (60-100 mph, ...) start at the first upward crossing of their
--     lower bound, inside a standing run or from a roll.
--   * Braking (60-0 mph) is tracked separately: it starts at a downward crossing and
--     ends at the extrapolated stop. Gentle stops are not reported as brake tests.
--   * Optional 1-foot rollout (drag-strip convention) for standing results.
--   * A range in which speed drops by more than DECEL_TOLERANCE_MPS below its peak is
--     reported invalid; elevation change and grade are recorded for every result.
--   * Garbage samples are rejected; a position jump (teleport, reset) resets the meter.

local M = {}

-- Units ------------------------------------------------------------------------------------------

M.MPH = 0.44704           -- m/s per mph (exact)
M.KMH = 1 / 3.6           -- m/s per km/h
M.FOOT = 0.3048           -- metres per foot (exact)
M.MILE = 1609.344         -- metres per mile (exact)

-- Run detection ----------------------------------------------------------------------------------

-- At or below this speed the car counts as standing. BeamNG cars at rest jitter by a
-- few cm/s; 0.2 m/s (0.45 mph) is well above that and well below any launch.
M.STANDSTILL_SPEED = 0.2
-- The car must stand this long before a launch counts as a standing start.
M.STANDSTILL_HOLD_S = 0.5
-- A launch is confirmed when speed reaches this (hysteresis band 0.2 .. 0.6 m/s).
M.LAUNCH_SPEED = 0.6
-- ... within this long after leaving standstill; a slower creep is not a standing start.
M.LAUNCH_CONFIRM_S = 1.0
-- So a launch averages at least this much acceleration (m/s^2); used to bound how far
-- back before the last standing sample the extrapolated start may lie.
M.MIN_LAUNCH_ACCEL_MPS2 = M.LAUNCH_SPEED / M.LAUNCH_CONFIRM_S
-- Drag-strip rollout: the timer starts after the car has moved this far (1 foot).
M.ROLLOUT_M = M.FOOT
-- A run ends when speed falls this far below the run's peak (the driver lifted or braked).
M.LIFT_DROP_MPS = 3.0
-- A range is invalid if speed drops this far below its peak inside it (a shift dip of
-- a few tenths is normal; 1 m/s = 2.2 mph is a lift).
M.DECEL_TOLERANCE_MPS = 1.0
-- A run is cut off after this long, whatever happens.
M.RUN_TIMEOUT_S = 60
-- Braking: invalid if speed rises this far above its lowest value inside the range ...
M.BRAKE_RISE_TOLERANCE_MPS = 1.0
-- ... and abandoned (not reported) if it rises this far: the driver accelerated again.
M.BRAKE_ABANDON_RISE_MPS = 3.0
-- Braking is abandoned if the car has not stopped after this long.
M.BRAKE_TIMEOUT_S = 15
-- Stops with a lower average deceleration (m/s^2) are ordinary stops, not brake tests
-- (0.4 g; a normal stop at a junction is 0.2-0.3 g, a hard stop 0.8-1.0 g).
M.BRAKE_MIN_AVG_DECEL_MPS2 = 4.0

-- Sample sanity ----------------------------------------------------------------------------------

-- Readings above this are garbage (same limit as pog_adapter.MAX_PLAUSIBLE_SPEED;
-- M0 saw 98,633 m/s on the first read after a teleport).
M.MAX_SPEED_MPS = 150
-- A speed change faster than this between two samples is garbage (5 g; tyres give 1-2 g).
M.MAX_ACCEL_MPS2 = 50
-- Plus this much, so tiny intervals at high frame rates do not reject honest samples.
M.SPEED_JUMP_MARGIN_MPS = 0.5
-- After this many rejected samples in a row the meter resets and trusts the new reading
-- (a crash is a real, violent speed change; the meter must not stay stuck).
M.REJECT_RESYNC_COUNT = 3
-- A gap longer than this between samples cannot be interpolated: the meter resets.
M.MAX_GAP_S = 1.0
-- A horizontal step longer than (speed * dt * factor + margin) is a teleport or reset.
M.JUMP_SPEED_FACTOR = 1.5
M.JUMP_MARGIN_M = 2.0
-- A vertical step longer than (this * dt + JUMP_MARGIN_M) is a teleport.
M.MAX_VERTICAL_SPEED_MPS = 50

-- Slope ------------------------------------------------------------------------------------------

-- Results whose average grade exceeds this (percent, either sign) are flagged. 1 % of g
-- is 0.098 m/s^2, about 1.5 % of a quick car's average 0-60 acceleration: roughly
-- 0.07 s on a 4.5 s run, which is the size of a real improvement from a tuning change.
-- Above that, a hill rather than the car decides the comparison. Real Dragy shows the
-- slope of every result for the same reason.
M.DEFAULT_SLOPE_LIMIT_PCT = 1.0
-- Grade is not computed over shorter horizontal distances (reported as 0).
M.MIN_GRADE_DIST_M = 1.0

-- Measurements -----------------------------------------------------------------------------------
-- Add a row to add a measurement. Kinds:
--   accel     time from speed `from` to speed `to` (m/s). from == 0 means a standing
--             start (`standing = true` required); from > 0 is a rolling range.
--   distance  standing start to `distM` metres; reports elapsed time and trap speed.
--   brake     time and distance from a downward crossing of `from` to a stop.
-- rankBy: the result field a personal best minimises ("timeS" or "distM").
-- decimals: digits shown for the time.
local MPH, KMH = M.MPH, M.KMH
M.MEASUREMENTS = {
  { id = "0-60mph", label = "0-60 mph", kind = "accel", from = 0, to = 60 * MPH, standing = true,
    rankBy = "timeS", decimals = 2 },
  { id = "0-100kmh", label = "0-100 km/h", kind = "accel", from = 0, to = 100 * KMH, standing = true,
    rankBy = "timeS", decimals = 2 },
  { id = "60-100mph", label = "60-100 mph", kind = "accel", from = 60 * MPH, to = 100 * MPH,
    rankBy = "timeS", decimals = 2 },
  { id = "60-130mph", label = "60-130 mph", kind = "accel", from = 60 * MPH, to = 130 * MPH,
    rankBy = "timeS", decimals = 2 },
  { id = "100-200kmh", label = "100-200 km/h", kind = "accel", from = 100 * KMH, to = 200 * KMH,
    rankBy = "timeS", decimals = 2 },
  { id = "eighth", label = "1/8 mile", kind = "distance", distM = M.MILE / 8, standing = true,
    rankBy = "timeS", decimals = 3 },
  { id = "quarter", label = "1/4 mile", kind = "distance", distM = M.MILE / 4, standing = true,
    rankBy = "timeS", decimals = 3 },
  { id = "60-0mph", label = "60-0 mph", kind = "brake", from = 60 * MPH, rankBy = "distM", decimals = 2 },
}

local function finite(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end
M.isFinite = finite

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

-- Check a measurement table. Returns true, or false and the first problem found.
function M.validateMeasurements(defs)
  if type(defs) ~= "table" or #defs == 0 then
    return false, "measurements must be a non-empty array"
  end
  local seen = {}
  for i, d in ipairs(defs) do
    local where = "measurement " .. i
    if type(d) ~= "table" or type(d.id) ~= "string" or d.id == "" then
      return false, where .. ": id must be a non-empty string"
    end
    where = where .. " (" .. d.id .. ")"
    if seen[d.id] then
      return false, where .. ": duplicate id"
    end
    seen[d.id] = true
    if type(d.label) ~= "string" then
      return false, where .. ": label must be a string"
    end
    if d.rankBy ~= nil and d.rankBy ~= "timeS" and d.rankBy ~= "distM" then
      return false, where .. ": rankBy must be timeS or distM"
    end
    if d.kind == "accel" then
      if not finite(d.from) or not finite(d.to) or d.from < 0 or d.to <= d.from then
        return false, where .. ": accel needs 0 <= from < to"
      end
      if (d.from == 0) ~= (d.standing == true) then
        return false, where .. ": accel from 0 must be standing, and only from 0"
      end
      if d.to <= M.LAUNCH_SPEED then
        return false, where .. ": accel target must be above LAUNCH_SPEED"
      end
    elseif d.kind == "distance" then
      if not finite(d.distM) or d.distM <= M.ROLLOUT_M or d.standing ~= true then
        return false, where .. ": distance needs standing = true and distM above the rollout"
      end
    elseif d.kind == "brake" then
      if not finite(d.from) or d.from <= M.STANDSTILL_SPEED then
        return false, where .. ": brake needs from above STANDSTILL_SPEED"
      end
    else
      return false, where .. ": unknown kind " .. tostring(d.kind)
    end
  end
  return true
end

assert(M.validateMeasurements(M.MEASUREMENTS))

-- Segment model ----------------------------------------------------------------------------------
-- A segment runs from sample a to sample b. Inside it the car has constant acceleration:
-- speed is linear in time; distance follows the matching quadratic, scaled so it ends
-- exactly at the measured b.dist; elevation follows distance.

-- Point at time offset tau (0..dt) inside the segment.
local function pointAt(a, b, tau)
  local dt = b.t - a.t
  if dt <= 0 then
    return { t = b.t, speed = b.speed, dist = b.dist, z = b.z }
  end
  tau = clamp(tau, 0, dt)
  local acc = (b.speed - a.speed) / dt
  local full = dt * (a.speed + b.speed) * 0.5
  local frac
  if full > 1e-12 then
    frac = (a.speed * tau + 0.5 * acc * tau * tau) / full
  else
    frac = tau / dt
  end
  frac = clamp(frac, 0, 1)
  return {
    t = a.t + tau, speed = a.speed + acc * tau, dist = a.dist + (b.dist - a.dist) * frac,
    z = a.z + (b.z - a.z) * frac,
  }
end
M._pointAt = pointAt

-- Time offset at which speed reaches v (assumed to lie between a.speed and b.speed).
local function speedCrossing(a, b, v)
  local dv = b.speed - a.speed
  if dv == 0 then
    return 0
  end
  return clamp((v - a.speed) / dv, 0, 1) * (b.t - a.t)
end
M._speedCrossing = speedCrossing

-- Time offset at which distance reaches target (assumed to lie between a.dist and b.dist).
local function distCrossing(a, b, target)
  local dt = b.t - a.t
  local span = b.dist - a.dist
  if dt <= 0 or span <= 0 then
    return math.max(dt, 0)
  end
  local q = clamp((target - a.dist) / span, 0, 1)
  local full = dt * (a.speed + b.speed) * 0.5
  if full <= 1e-12 then
    return q * dt
  end
  -- Solve a.speed * tau + acc/2 * tau^2 = s in the numerically stable form.
  local s = q * full
  local acc = (b.speed - a.speed) / dt
  local disc = math.max(a.speed * a.speed + 2 * acc * s, 0)
  local denom = a.speed + math.sqrt(disc)
  if denom <= 1e-12 then
    return q * dt
  end
  return clamp(2 * s / denom, 0, dt)
end
M._distCrossing = distCrossing

local function copySample(s)
  return { t = s.t, speed = s.speed, dist = s.dist, z = s.z }
end

-- Meter ------------------------------------------------------------------------------------------

local Meter = {}
Meter.__index = Meter

-- Create a meter. opts: rollout (bool, default false), slopeLimitPct (number),
-- measurements (array, default M.MEASUREMENTS; validated).
function M.new(opts)
  local self = setmetatable({}, Meter)
  self.opts = { rollout = false, slopeLimitPct = M.DEFAULT_SLOPE_LIMIT_PCT, measurements = M.MEASUREMENTS }
  self:setOptions(opts)
  self.lastSplit = nil
  self.lastTimeslip = nil
  self.counters = { accepted = 0, rejected = 0, resets = 0, runs = 0, discarded = 0 }
  self:reset("new")
  return self
end

-- Change options. rollout applies from the next run; slopeLimitPct from the next
-- finished run. Returns true, or false and a reason (nothing changed).
function Meter:setOptions(opts)
  if opts == nil then
    return true
  end
  if type(opts) ~= "table" then
    return false, "options must be a table"
  end
  if opts.measurements ~= nil then
    local ok, err = M.validateMeasurements(opts.measurements)
    if not ok then
      return false, err
    end
  end
  if opts.slopeLimitPct ~= nil and (not finite(opts.slopeLimitPct) or opts.slopeLimitPct < 0) then
    return false, "slopeLimitPct must be a number >= 0"
  end
  if opts.rollout ~= nil then
    self.opts.rollout = opts.rollout == true
  end
  if opts.slopeLimitPct ~= nil then
    self.opts.slopeLimitPct = opts.slopeLimitPct
  end
  if opts.measurements ~= nil then
    self.opts.measurements = opts.measurements
  end
  return true
end

-- Forget the current run, braking test and standstill state (keeps the last timeslip).
function Meter:reset(reason)
  self.prev = nil        -- last accepted sample
  self.mov1 = nil        -- last sample above STANDSTILL_SPEED (cleared at standstill)
  self.mov2 = nil        -- the one before it
  self.stillSince = nil  -- time the current standstill began
  self.ready = false     -- standstill held long enough for a standing start
  self.candidate = nil   -- launch candidate { still, samples, since }
  self.run = nil         -- acceleration run in progress
  self.brakes = {}       -- def.id -> braking tracker in progress
  self.rejects = 0
  self.lastReset = reason
end

local function defsOf(self, kind)
  local out = {}
  for _, d in ipairs(self.opts.measurements) do
    if d.kind == kind then
      out[#out + 1] = d
    end
  end
  return out
end

local function newTracker(def)
  return { def = def, status = "waiting", peak = 0, tainted = false, maxDrop = 0 }
end

local function arm(tr, point)
  tr.status = "armed"
  tr.start = point
  tr.peak = point.speed
end

local function buildResult(self, tr)
  local def, s, e = tr.def, tr.start, tr.finish
  local distM = math.max(e.dist - s.dist, 0)
  local elevM = e.z - s.z
  local gradePct = distM >= M.MIN_GRADE_DIST_M and elevM / distM * 100 or 0
  local limit = self.opts.slopeLimitPct
  return {
    id = def.id, label = def.label, kind = def.kind, standing = def.standing == true,
    timeS = e.t - s.t, distM = distM, trapMps = def.kind == "distance" and e.speed or nil,
    startMps = s.speed, endMps = e.speed, elevM = elevM, gradePct = gradePct,
    slopeFlag = math.abs(gradePct) > limit, valid = not tr.tainted,
    invalidReason = tr.tainted and (def.kind == "brake" and "speed rose inside the range"
      or "speed dropped inside the range") or nil,
    invalidMps = tr.tainted and tr.maxDrop or nil,
    rankBy = def.rankBy or "timeS", decimals = def.decimals or 2,
  }
end

local function complete(self, tr, point)
  tr.status = "done"
  tr.finish = point
  local r = buildResult(self, tr)
  self.lastSplit = { id = r.id, label = r.label, timeS = r.timeS, valid = r.valid, decimals = r.decimals }
  return r
end

-- Acceleration runs ------------------------------------------------------------------------------

local function startRun(self, kind, startPoint, speedNow)
  local run = {
    kind = kind, startT = startPoint.t, origin = startPoint, peak = startPoint.speed, trackers = {},
    rolloutPending = false, rollout = false,
  }
  local standing = kind == "standing"
  if standing and self.opts.rollout then
    run.rolloutPending = true
    run.rollout = true
    run.rolloutTarget = startPoint.dist + M.ROLLOUT_M
  end
  for _, def in ipairs(self.opts.measurements) do
    if def.kind == "accel" or def.kind == "distance" then
      local tr = newTracker(def)
      if def.standing then
        if standing then
          if not run.rolloutPending then
            arm(tr, startPoint)
          end
          run.trackers[#run.trackers + 1] = tr
        end
      else
        if def.from <= speedNow then
          tr.status = "skipped" -- already above its lower bound: cannot be reached in this run
        end
        run.trackers[#run.trackers + 1] = tr
      end
    end
  end
  self.run = run
  self.ready = false
  self.candidate = nil
  self.counters.runs = self.counters.runs + 1
  return run
end

local function finishRun(self, reason, endT, out)
  local run = self.run
  self.run = nil
  local results = {}
  for _, tr in ipairs(run.trackers) do
    if tr.status == "done" then
      results[#results + 1] = tr.result
    end
  end
  if #results == 0 then
    self.counters.discarded = self.counters.discarded + 1
    out.discarded = out.discarded or {}
    out.discarded[#out.discarded + 1] = { kind = run.kind, reason = reason }
    return
  end
  local slip = {
    kind = run.kind, startT = run.startT, endT = endT, durationS = endT - run.startT, endReason = reason,
    peakMps = run.peak, rollout = run.rollout, rolloutM = run.rollout and M.ROLLOUT_M or nil,
    slopeLimitPct = self.opts.slopeLimitPct, results = results,
  }
  self.lastTimeslip = slip
  out.finished = out.finished or {}
  out.finished[#out.finished + 1] = slip
end

local function stepRun(self, a, b, out)
  local run = self.run
  if run.rolloutPending and b.dist >= run.rolloutTarget then
    local p = pointAt(a, b, distCrossing(a, b, run.rolloutTarget))
    run.rolloutPending = false
    run.startT = p.t
    run.rolloutPoint = p
    for _, tr in ipairs(run.trackers) do
      if tr.def.standing then
        arm(tr, p)
      end
    end
  end
  for _, tr in ipairs(run.trackers) do
    local def = tr.def
    if tr.status == "waiting" and def.kind == "accel" and not def.standing
        and a.speed < def.from and b.speed >= def.from then
      local p = pointAt(a, b, speedCrossing(a, b, def.from))
      p.speed = def.from
      arm(tr, p)
    end
    if tr.status == "armed" then
      if b.speed > tr.peak then
        tr.peak = b.speed
      end
      local drop = tr.peak - b.speed
      if drop > M.DECEL_TOLERANCE_MPS then
        tr.tainted = true
      end
      if drop > tr.maxDrop then
        tr.maxDrop = drop
      end
      if def.kind == "accel" and b.speed >= def.to then
        local p = pointAt(a, b, speedCrossing(a, b, def.to))
        p.speed = def.to
        tr.result = complete(self, tr, p)
      elseif def.kind == "distance" then
        local target = tr.start.dist + def.distM
        if b.dist >= target then
          tr.result = complete(self, tr, pointAt(a, b, distCrossing(a, b, target)))
        end
      end
    end
  end
  if b.speed > run.peak then
    run.peak = b.speed
  end
  local open = false
  for _, tr in ipairs(run.trackers) do
    if tr.status == "waiting" or tr.status == "armed" then
      open = true
      break
    end
  end
  if not open then
    finishRun(self, "complete", b.t, out)
  elseif b.speed <= M.STANDSTILL_SPEED then
    finishRun(self, "stopped", b.t, out)
  elseif b.speed < run.peak - M.LIFT_DROP_MPS then
    finishRun(self, "lift", b.t, out)
  elseif b.t - run.startT > M.RUN_TIMEOUT_S then
    finishRun(self, "timeout", b.t, out)
  end
end

-- Confirm a standing launch: compute the start point and replay the buffered samples.
-- A is the last sample at or below STANDSTILL_SPEED, B and C the first two above it.
local function launch(self, c, out)
  local A, B, C = c.still, c.samples[1], c.samples[2]
  -- The car was at rest at A only if A.speed is 0; otherwise it began moving up to
  -- A.speed / MIN_LAUNCH_ACCEL_MPS2 earlier.
  local lo = A.t - A.speed / M.MIN_LAUNCH_ACCEL_MPS2
  local t0 = A.t
  if C.speed > B.speed and C.t > B.t then
    -- Extrapolate the first moving interval back to zero speed (exact for constant
    -- acceleration; the samples around A cannot tell when inside A..B motion began).
    t0 = B.t - B.speed * (C.t - B.t) / (C.speed - B.speed)
  end
  t0 = clamp(t0, lo, B.t)
  local d0 = clamp(B.dist - 0.5 * B.speed * (B.t - t0), B.dist - B.speed * (B.t - t0), B.dist)
  local span = B.t - A.t
  local z0 = (span > 0 and t0 > A.t) and A.z + (B.z - A.z) * (t0 - A.t) / span or A.z
  local origin = { t = t0, speed = 0, dist = d0, z = z0 }
  startRun(self, "standing", origin, 0)
  local prev = origin
  for _, s in ipairs(c.samples) do
    if not self.run then
      break
    end
    stepRun(self, prev, s, out)
    prev = s
  end
end

local function maybeStartRolling(self, a, b, out)
  local first
  for _, def in ipairs(self.opts.measurements) do
    if def.kind == "accel" and not def.standing and a.speed < def.from and b.speed >= def.from then
      local tau = speedCrossing(a, b, def.from)
      if not first or tau < first then
        first = tau
      end
    end
  end
  if not first then
    return
  end
  local p = pointAt(a, b, first)
  startRun(self, "rolling", p, a.speed)
  stepRun(self, a, b, out)
end

-- Braking ----------------------------------------------------------------------------------------

local function stepBrakes(self, a, b, out)
  for _, def in ipairs(defsOf(self, "brake")) do
    local tr = self.brakes[def.id]
    if not tr and a.speed >= def.from and b.speed < def.from then
      tr = newTracker(def)
      local p = pointAt(a, b, speedCrossing(a, b, def.from))
      p.speed = def.from
      arm(tr, p)
      tr.low = def.from
      self.brakes[def.id] = tr
    elseif tr then
      if b.speed < tr.low then
        tr.low = b.speed
      end
      local rise = b.speed - tr.low
      if rise > tr.maxDrop then
        tr.maxDrop = rise
      end
      if rise > M.BRAKE_ABANDON_RISE_MPS then
        self.brakes[def.id] = nil
        out.discarded = out.discarded or {}
        out.discarded[#out.discarded + 1] = { kind = "brake", reason = "accelerated" }
        self.counters.discarded = self.counters.discarded + 1
      elseif b.t - tr.start.t > M.BRAKE_TIMEOUT_S then
        self.brakes[def.id] = nil
        out.discarded = out.discarded or {}
        out.discarded[#out.discarded + 1] = { kind = "brake", reason = "timeout" }
        self.counters.discarded = self.counters.discarded + 1
      else
        if rise > M.BRAKE_RISE_TOLERANCE_MPS then
          tr.tainted = true
        end
        if b.speed <= M.STANDSTILL_SPEED then
          -- Extrapolate down to zero speed: from the last interval if b is still
          -- rolling slowly, else from the last two moving samples (b may be clamped at 0).
          local tStop, dStop, zStop
          if b.speed > 0 and a.speed > b.speed then
            tStop = b.t + b.speed * (b.t - a.t) / (a.speed - b.speed)
            tStop = math.min(tStop, b.t + b.speed / M.BRAKE_MIN_AVG_DECEL_MPS2)
            dStop = b.dist + 0.5 * b.speed * (tStop - b.t)
            zStop = b.z
          else
            local P, Q = self.mov2, self.mov1 or a
            tStop = Q.t
            if P and P.speed > Q.speed and Q.t > P.t then
              tStop = Q.t + Q.speed * (Q.t - P.t) / (P.speed - Q.speed)
            end
            tStop = clamp(tStop, Q.t, math.max(b.t, Q.t))
            dStop = clamp(Q.dist + 0.5 * Q.speed * (tStop - Q.t), Q.dist, math.max(b.dist, Q.dist))
            local dspan = b.dist - Q.dist
            zStop = dspan > 0 and Q.z + (b.z - Q.z) * (dStop - Q.dist) / dspan or Q.z
          end
          self.brakes[def.id] = nil
          local stopT = math.max(tStop - tr.start.t, 1e-6)
          if tr.start.speed / stopT < M.BRAKE_MIN_AVG_DECEL_MPS2 then
            out.discarded = out.discarded or {}
            out.discarded[#out.discarded + 1] = { kind = "brake", reason = "gentle" }
            self.counters.discarded = self.counters.discarded + 1
          else
            local result = complete(self, tr, { t = tStop, speed = 0, dist = dStop, z = zStop })
            local slip = {
              kind = "brake", startT = tr.start.t, endT = tStop, durationS = tStop - tr.start.t,
              endReason = "stopped", peakMps = tr.start.speed, rollout = false,
              slopeLimitPct = self.opts.slopeLimitPct, results = { result },
            }
            self.lastTimeslip = slip
            out.finished = out.finished or {}
            out.finished[#out.finished + 1] = slip
          end
        end
      end
    end
  end
end

-- Sample handling --------------------------------------------------------------------------------

local function shapeOk(s)
  return type(s) == "table" and finite(s.t) and finite(s.speed) and finite(s.dist) and finite(s.z)
    and s.speed >= 0 and s.speed <= M.MAX_SPEED_MPS
end

local function step(self, a, b, out)
  -- Standstill bookkeeping.
  if b.speed <= M.STANDSTILL_SPEED then
    if not self.stillSince then
      self.stillSince = a.speed <= M.STANDSTILL_SPEED and a.t or b.t
    end
    if b.t - self.stillSince >= M.STANDSTILL_HOLD_S then
      self.ready = true
    end
  else
    self.stillSince = nil
  end

  stepBrakes(self, a, b, out)

  if self.run then
    stepRun(self, a, b, out)
  elseif self.candidate then
    local c = self.candidate
    if b.speed <= M.STANDSTILL_SPEED then
      self.candidate = nil -- jitter: back at rest, still ready
    elseif b.t - c.since > M.LAUNCH_CONFIRM_S then
      self.candidate = nil -- a creep, not a launch
      self.ready = false
      maybeStartRolling(self, a, b, out)
    else
      c.samples[#c.samples + 1] = b
      if b.speed >= M.LAUNCH_SPEED and #c.samples >= 2 then
        launch(self, c, out)
      end
    end
  elseif self.ready and b.speed > M.STANDSTILL_SPEED then
    self.candidate = { still = a, samples = { b }, since = b.t }
  elseif not self.ready then
    maybeStartRolling(self, a, b, out)
  end

  if b.speed > M.STANDSTILL_SPEED then
    self.mov2, self.mov1 = self.mov1, b
  else
    self.mov2, self.mov1 = nil, nil
  end
end

local function resync(self, s, reason, out)
  self:reset(reason)
  self.prev = s
  self.counters.resets = self.counters.resets + 1
  out.reset = reason
  out.accepted = true
  return out
end

local function reject(self, out, reason, counts)
  self.counters.rejected = self.counters.rejected + 1
  out.reason = reason
  if counts then
    self.rejects = self.rejects + 1
  end
  return out
end

-- Feed one sample { t, speed, dist, z }. Returns
--   { accepted = bool, reason = why it was rejected, reset = why the meter reset,
--     finished = { timeslip, ... }, discarded = { {kind, reason}, ... } }.
-- The sample table is copied, never kept.
function Meter:update(sample)
  local out = { accepted = false }
  if not shapeOk(sample) then
    return reject(self, out, "invalid sample", false)
  end
  local s = copySample(sample)
  local prev = self.prev
  if not prev then
    self.prev = s
    out.accepted = true
    self.counters.accepted = self.counters.accepted + 1
    return out
  end
  local dt = s.t - prev.t
  if dt == 0 then
    out.reason = "duplicate"
    return out
  end
  if dt < 0 then
    reject(self, out, "time went backwards", true)
  elseif s.dist < prev.dist then
    reject(self, out, "distance decreased", true)
  elseif dt > M.MAX_GAP_S then
    return resync(self, s, "gap", out)
  elseif s.dist - prev.dist > math.max(prev.speed, s.speed) * dt * M.JUMP_SPEED_FACTOR + M.JUMP_MARGIN_M
      or math.abs(s.z - prev.z) > M.MAX_VERTICAL_SPEED_MPS * dt + M.JUMP_MARGIN_M then
    return resync(self, s, "teleport", out)
  elseif math.abs(s.speed - prev.speed) > M.MAX_ACCEL_MPS2 * dt + M.SPEED_JUMP_MARGIN_MPS then
    reject(self, out, "speed jump", true)
  else
    self.rejects = 0
    step(self, prev, s, out)
    self.prev = s
    out.accepted = true
    self.counters.accepted = self.counters.accepted + 1
    return out
  end
  if self.rejects >= M.REJECT_RESYNC_COUNT then
    return resync(self, s, "resync", out)
  end
  return out
end

-- Live state for the HUD: { state, kind, elapsedS, speedMps, peakMps, armed = {ids},
-- done = {ids}, rolloutPending, lastSplit = { id, label, timeS, valid, decimals } }.
-- state is "idle", "ready", "launching", "running" or "braking".
function Meter:live()
  local now = self.prev and self.prev.t or 0
  local live = {
    state = "idle", speedMps = self.prev and self.prev.speed or 0, elapsedS = 0, armed = {}, done = {},
    lastSplit = self.lastSplit, rolloutPending = false,
  }
  local brake
  for _, def in ipairs(defsOf(self, "brake")) do
    brake = brake or self.brakes[def.id]
  end
  if self.run then
    local run = self.run
    live.state, live.kind, live.peakMps = "running", run.kind, run.peak
    live.rolloutPending = run.rolloutPending
    live.elapsedS = run.rolloutPending and 0 or math.max(now - run.startT, 0)
    for _, tr in ipairs(run.trackers) do
      if tr.status == "armed" then
        live.armed[#live.armed + 1] = tr.def.id
      elseif tr.status == "done" then
        live.done[#live.done + 1] = tr.def.id
      end
    end
  elseif brake then
    live.state, live.kind = "braking", "brake"
    live.elapsedS = math.max(now - brake.start.t, 0)
    live.armed[1] = brake.def.id
  elseif self.candidate then
    live.state = "launching"
  elseif self.ready then
    live.state = "ready"
  end
  return live
end

-- Copy of the counters: accepted, rejected, resets, runs, discarded.
function Meter:stats()
  local c = self.counters
  return { accepted = c.accepted, rejected = c.rejected, resets = c.resets, runs = c.runs, discarded = c.discarded }
end

-- Display helpers --------------------------------------------------------------------------------
-- Pure formatting used by pog_dragy_main to build UI payloads, so the Vue app only
-- shows strings. Units: "mph" (speeds in mph, distances in feet) or "kmh" (km/h, metres).

M.UNITS = {
  mph = { speed = M.MPH, speedLabel = "mph", dist = M.FOOT, distLabel = "ft", distDecimals = 0 },
  kmh = { speed = M.KMH, speedLabel = "km/h", dist = 1, distLabel = "m", distDecimals = 1 },
}

-- "mph" or "kmh" (anything else counts as "mph").
function M.normalUnit(unit)
  return unit == "kmh" and "kmh" or "mph"
end

-- The other unit.
function M.otherUnit(unit)
  return M.normalUnit(unit) == "mph" and "kmh" or "mph"
end

-- Speed in the unit's numbers (no label), or nil.
function M.convertSpeed(mps, unit)
  if not finite(mps) then
    return nil
  end
  return mps / M.UNITS[M.normalUnit(unit)].speed
end

-- "4.47 s" (decimals default 2); "--" for a missing value.
function M.formatTime(s, decimals)
  if not finite(s) then
    return "--"
  end
  return string.format("%." .. (decimals or 2) .. "f s", s)
end

-- "112.3 mph" / "180.7 km/h" (decimals default 1); "--" for a missing value.
function M.formatSpeed(mps, unit, decimals)
  local v = M.convertSpeed(mps, unit)
  if not v then
    return "--"
  end
  return string.format("%." .. (decimals or 1) .. "f %s", v, M.UNITS[M.normalUnit(unit)].speedLabel)
end

-- "118 ft" (mph unit) or "36.0 m" (kmh unit); "--" for a missing value.
function M.formatDistance(m, unit)
  if not finite(m) then
    return "--"
  end
  local u = M.UNITS[M.normalUnit(unit)]
  return string.format("%." .. u.distDecimals .. "f %s", m / u.dist, u.distLabel)
end

-- "+1.2%" / "-0.4%"; "--" for a missing value.
function M.formatGrade(pct)
  if not finite(pct) then
    return "--"
  end
  if math.abs(pct) < 0.05 then
    pct = 0
  end
  return string.format("%+.1f%%", pct)
end

local STATE_LABELS = {
  idle = "IDLE", ready = "READY", launching = "GO", running = "RUN", braking = "BRAKE",
}

-- Short HUD label for a live state name.
function M.stateLabel(state)
  return STATE_LABELS[state] or "IDLE"
end

-- The headline value of a result as text, for "best" lines: the ranked field.
function M.formatHeadline(result, unit)
  if type(result) ~= "table" then
    return "--"
  end
  if result.rankBy == "distM" then
    return M.formatDistance(result.distM, unit)
  end
  return M.formatTime(result.timeS, result.decimals)
end

-- Strings for one timeslip row. `best` is the stored best for this result (or nil),
-- `isPb` whether this result set it. Every field is a string or boolean.
function M.displayRow(result, unit, best, isPb)
  unit = M.normalUnit(unit)
  local other = M.otherUnit(unit)
  local r = type(result) == "table" and result or {}
  local row = {
    id = tostring(r.id or "?"), label = tostring(r.label or r.id or "?"),
    time = M.formatTime(r.timeS, r.decimals), dist = M.formatDistance(r.distM, unit),
    distAlt = M.formatDistance(r.distM, other), grade = M.formatGrade(r.gradePct),
    slopeFlag = r.slopeFlag == true, valid = r.valid ~= false, pb = isPb == true,
    headline = r.rankBy == "distM" and "dist" or "time",
  }
  if finite(r.trapMps) then
    row.trap = M.formatSpeed(r.trapMps, unit)
    row.trapAlt = M.formatSpeed(r.trapMps, other)
  end
  if r.valid == false then
    local why = r.invalidReason or "invalid"
    if finite(r.invalidMps) then
      why = why .. " (" .. M.formatSpeed(r.invalidMps, unit) .. ")"
    end
    row.invalid = why
  end
  if type(best) == "table" then
    row.best = M.formatHeadline(best, unit)
  end
  return row
end

-- Strings for the compact meter: speed (primary unit, whole number), speedUnit,
-- speedAlt ("101 km/h"), elapsed ("3.42"), stateLabel, split ("0-60 mph 4.47 s").
function M.displayLive(live, unit)
  unit = M.normalUnit(unit)
  local other = M.otherUnit(unit)
  local l = type(live) == "table" and live or {}
  local v = M.convertSpeed(l.speedMps, unit)
  local alt = M.convertSpeed(l.speedMps, other)
  local out = {
    speed = v and string.format("%.0f", v) or "--", speedUnit = M.UNITS[unit].speedLabel,
    speedAlt = alt and string.format("%.0f %s", alt, M.UNITS[other].speedLabel) or "--",
    elapsed = finite(l.elapsedS) and string.format("%.2f", l.elapsedS) or "0.00",
    stateLabel = M.stateLabel(l.state),
  }
  local split = l.lastSplit
  if type(split) == "table" and finite(split.timeS) then
    out.split = tostring(split.label or split.id) .. "  " .. M.formatTime(split.timeS, split.decimals)
    out.splitValid = split.valid ~= false
  end
  return out
end

return M

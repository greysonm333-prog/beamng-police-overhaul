-- pog_spike_driverControl: pure control math for the driver spike (vehicle VM).
--
-- Loaded in the vehicle Lua VM as an extension (so the glue file can reach it
-- as the global pog_spike_driverControl) and in unit tests through modfile.
-- It has no BeamNG dependencies: every input arrives as plain numbers.
--
-- Conventions (BeamNG world: x, y horizontal, z up, right-handed):
--   * All geometry here is 2D in the horizontal plane.
--   * A heading vector (fx, fy) is a unit vector. Its "left" is (-fy, fx).
--   * Yaw angles grow counter-clockwise, so a positive yaw rate is a left turn.
--   * The "target frame" has its origin at the centre of the target car's rear
--     bumper, s along the target heading (+ forward) and y to its left (+ left).
--   * `leftCmd` is a normalised steering demand, +1 = full left. Converting it
--     into BeamNG's `input.event("steering", v)` sign is the glue's job, using
--     the sign found by the steering probe (BeamNG is believed to use
--     negative = left, but that is verified in game, not assumed).

local M = {}

-- Tuning defaults. Conservative on purpose: smooth and stable at 20-35 mph
-- beats fast and twitchy for a first in-game measurement.
M.defaults = {
  -- geometry
  wheelbase = 2.9,              -- m, police car wheelbase estimate (full-size sedan)
  maxWheelAngle = 0.55,         -- rad, road-wheel angle at full steering input (estimate)
  rearAxleFraction = 0.22,      -- target rear axle position, as a fraction of its length from the rear bumper

  -- commanded positions
  followGap = 10.0,             -- m, police front bumper to target rear bumper in "follow"
  pitLateral = 2.2,             -- m, centre-line offset in "pitSetup" (sign comes from `side`)
  side = 1,                     -- +1 = police on the target's left, -1 = on its right

  -- setpoint slew limits (so a phase change never asks for a step)
  lateralSlewRate = 1.0,        -- m/s
  longitudinalSlewRate = 3.0,   -- m/s

  -- steering: cascaded lateral control. Lateral error -> desired lateral
  -- speed -> desired heading relative to the target -> wheel angle, plus a
  -- small integral trim on lateral error.
  lateralKp = 1.0,              -- (m/s of lateral speed) per m of error
  maxLateralSpeed = 1.2,        -- m/s
  headingKpLat = 2.5,           -- (rad/s of yaw rate) per rad of heading error
  maxRelHeading = 0.25,         -- rad, cap on the commanded heading relative to the target
  minSteerSpeed = 3.0,          -- m/s, floor used when dividing by speed
  lateralKi = 0.01,             -- rad per (m*s)
  lateralILimit = 0.05,         -- rad
  lateralIBand = 0.2,           -- m, the integral only runs when |lateral error| is below this
  steerLimit = 0.5,             -- max |leftCmd| while holding position
  headingKp = 1.2,              -- rad of wheel per rad of heading error (release phase)

  -- longitudinal: gap -> relative speed -> throttle/brake PID
  gapKp = 0.8,                  -- (m/s) per m
  maxClosingSpeed = 4.0,        -- m/s, |relative speed| the gap loop may ask for
  speedKp = 0.40,               -- pedal per (m/s)
  speedKi = 0.30,               -- pedal per (m/s * s)
  speedKd = 0.0,
  speedILimit = 0.3,            -- pedal (enough for drag and gentle grades)
  throttleMax = 0.7,
  brakeMax = 0.6,
  brakeDeadband = 0.03,         -- pedal demand below which neither pedal is pressed
  softSpeedCap = 18.0,          -- m/s, the speed loop never asks for more than this (~40 mph)

  -- PIT nudge and release. 0.08 of full lock is ~2.5 deg of road wheel with the
  -- estimate above: at 30 mph that is ~0.2 rad/s of yaw and ~1.3 m of inward
  -- travel in 1 s, enough to close the ~0.2 m gap at a 2.2 m offset.
  nudgeSteer = 0.08,            -- |leftCmd| towards the target during the nudge (open loop)
  nudgeThrottleBias = 0.1,      -- extra pedal during the nudge to keep pressing
  releaseBrake = 0.4,
  stopBrake = 0.6,
  standstillSpeed = 1.0,        -- m/s, below this a brake demand becomes the parking brake

  -- steering-sign probe (runs once in warmup)
  probeMinSpeed = 5.0,          -- m/s before the probe starts
  probeSteer = 0.06,            -- raw steering input used for each half of the probe
  probeHalfDuration = 0.6,      -- s
  probeMinYawDiff = 0.02,       -- rad/s needed to call the probe conclusive

  -- safety (the GE side has its own, independent checks)
  speedAbort = 20.1,            -- m/s (45 mph)
  lateralAbort = 6.0,           -- m of lateral error while holding position
}

-- Phase names. The GE side sends these; telemetry echoes the numeric id.
M.phases = { "idle", "warmup", "follow", "pitSetup", "nudge", "release", "aiChase" }
M.phaseIds = {}
for i, name in ipairs(M.phases) do
  M.phaseIds[name] = i
end

---------------------------------------------------------------------------
-- small math helpers
---------------------------------------------------------------------------

-- Clamp x into [lo, hi].
function M.clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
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

-- Normalise a 2D vector. Returns ux, uy, length; (0, 0, 0) for a zero vector.
function M.unit(x, y)
  local len = math.sqrt(x * x + y * y)
  if len < 1e-9 then
    return 0, 0, 0
  end
  return x / len, y / len, len
end

-- Heading angle (rad, counter-clockwise from +x) of a direction vector.
function M.heading(fx, fy)
  return math.atan2(fy, fx)
end

-- Move `current` towards `target` by at most rate*dt. Returns the new value.
function M.slew(current, target, rate, dt)
  local step = rate * dt
  if target > current + step then
    return current + step
  elseif target < current - step then
    return current - step
  end
  return target
end

-- Express world point (px, py) in a frame with origin (ox, oy) and unit
-- heading (fx, fy). Returns s (along heading) and y (to the left).
function M.toFrame(px, py, ox, oy, fx, fy)
  local dx, dy = px - ox, py - oy
  return dx * fx + dy * fy, -dx * fy + dy * fx
end

-- Inverse of toFrame: frame coordinates (s, y) back to world x, y.
function M.fromFrame(s, y, ox, oy, fx, fy)
  return ox + s * fx - y * fy, oy + s * fy + y * fx
end

-- Rear-bumper centre of a car from its front-bumper centre, unit heading and length.
function M.rearFromFront(frontX, frontY, fx, fy, length)
  return frontX - fx * length, frontY - fy * length
end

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
-- PID
---------------------------------------------------------------------------

-- Create a PID state. opts: kp, ki, kd, iLimit (absolute clamp on the
-- integral contribution), outMin, outMax.
function M.newPid(opts)
  return {
    kp = opts.kp or 0, ki = opts.ki or 0, kd = opts.kd or 0,
    iLimit = opts.iLimit or math.huge,
    outMin = opts.outMin or -math.huge, outMax = opts.outMax or math.huge,
    integral = 0, prevErr = nil,
  }
end

-- Advance a PID by one step. Returns the clamped output.
-- Anti-windup, two layers: the integral contribution (ki * integral) is
-- clamped to +/- iLimit, and the integral does not grow while the output is
-- saturated in the direction the error pushes (conditional integration), so a
-- long saturated stretch (e.g. braking hard to open a gap) does not leave a
-- large integral to unwind afterwards.
function M.pidStep(pid, err, dt)
  if dt <= 0 then
    return M.clamp(pid.kp * err + pid.ki * pid.integral, pid.outMin, pid.outMax)
  end
  local derivative = 0
  if pid.prevErr ~= nil then
    derivative = (err - pid.prevErr) / dt
  end
  pid.prevErr = err
  local integral = pid.integral + err * dt
  if pid.ki ~= 0 then
    local maxIntegral = pid.iLimit / math.abs(pid.ki)
    integral = M.clamp(integral, -maxIntegral, maxIntegral)
  end
  local raw = pid.kp * err + pid.ki * integral + pid.kd * derivative
  local pushingHigh = raw > pid.outMax and err * pid.ki > 0
  local pushingLow = raw < pid.outMin and err * pid.ki < 0
  if not (pushingHigh or pushingLow) then
    pid.integral = integral
  end
  return M.clamp(pid.kp * err + pid.ki * pid.integral + pid.kd * derivative, pid.outMin, pid.outMax)
end

-- Reset a PID's memory.
function M.pidReset(pid)
  pid.integral = 0
  pid.prevErr = nil
end

---------------------------------------------------------------------------
-- steering laws
---------------------------------------------------------------------------

-- Cascaded lateral law for a kinematic bicycle.
--   eY        : lateral error (m, + = need to move left)
--   relHeading: police heading minus target heading (rad, + = police points more left)
--   speed     : police speed (m/s)
--   targetYawRate: target yaw rate (rad/s), feed-forward for curves
-- Returns the road-wheel angle (rad, + = left).
function M.lateralWheelAngle(cfg, eY, relHeading, speed, targetYawRate)
  local v = math.max(speed, cfg.minSteerSpeed)
  local vLat = M.clamp(cfg.lateralKp * eY, -cfg.maxLateralSpeed, cfg.maxLateralSpeed)
  local headingDes = M.clamp(math.asin(M.clamp(vLat / v, -1, 1)), -cfg.maxRelHeading, cfg.maxRelHeading)
  local yawRateDes = cfg.headingKpLat * M.wrapAngle(headingDes - relHeading) + (targetYawRate or 0)
  return math.atan(cfg.wheelbase * yawRateDes / v)
end

-- Decide which raw steering input sign turns the car left, from the steering
-- probe. yawPlus / yawMinus are mean yaw rates (rad/s, + = left) measured
-- while the raw input was +probe and -probe. Returns inputForLeft (+1 or -1)
-- and whether the probe was conclusive. Inconclusive keeps `fallback`.
function M.decideSteerSign(yawPlus, yawMinus, minDiff, fallback)
  if type(yawPlus) ~= "number" or type(yawMinus) ~= "number" then
    return fallback, false
  end
  local diff = yawPlus - yawMinus
  if math.abs(diff) < minDiff then
    return fallback, false
  end
  return diff > 0 and 1 or -1, true
end

-- Yaw rate (rad/s) from two consecutive headings (rad) over dt.
function M.yawRate(prevHeading, heading, dt)
  if dt <= 0 then
    return 0
  end
  return M.wrapAngle(heading - prevHeading) / dt
end

-- Turn a pedal demand into BeamNG pedal inputs that are safe at standstill.
-- With arcade-style automatic gearboxes, holding the brake while stopped can
-- select reverse, so below `standstillSpeed` a brake demand is converted into
-- the parking brake instead. Returns throttle, brake, parkingbrake.
function M.standstillPedals(cfg, speed, throttle, brake)
  if speed < cfg.standstillSpeed and brake > 0 and throttle <= 0 then
    return 0, 0, 1
  end
  return throttle, brake, 0
end

---------------------------------------------------------------------------
-- the controller
---------------------------------------------------------------------------

-- Desired (s, y) of the police front bumper in the target frame for a phase.
-- `targetLength` is used for the PIT position: the police front bumper level
-- with the target's rear axle.
function M.desiredPosition(cfg, phase, targetLength)
  if phase == "pitSetup" or phase == "nudge" then
    return cfg.rearAxleFraction * targetLength, cfg.side * cfg.pitLateral
  end
  return -cfg.followGap, 0
end

-- Create a controller. `overrides` replaces any key of M.defaults.
-- `observeOnly` = true computes errors but never commands the car (used to
-- measure vanilla AI with exactly the same error definitions).
function M.newController(overrides, observeOnly)
  local cfg = {}
  for k, v in pairs(M.defaults) do
    cfg[k] = v
  end
  for k, v in pairs(overrides or {}) do
    cfg[k] = v
  end
  return {
    cfg = cfg,
    observeOnly = observeOnly and true or false,
    phase = "idle",
    phaseTime = 0,
    sDes = nil, yDes = nil,     -- slewed setpoints (nil until first update)
    latI = 0,                   -- lateral integral (m*s)
    speedPid = M.newPid({
      kp = cfg.speedKp, ki = cfg.speedKi, kd = cfg.speedKd,
      iLimit = cfg.speedILimit, outMin = -cfg.brakeMax, outMax = cfg.throttleMax,
    }),
    inputForLeft = -1,          -- raw steering sign that turns left; replaced by the probe
    probe = { state = "pending", t = 0, sumPlus = 0, nPlus = 0, sumMinus = 0, nMinus = 0 },
    releaseHeading = nil,
    abortReason = nil,
  }
end

-- Switch phase. Resets the phase clock; entering "release" latches the
-- current target heading so the release can hold a straight line.
function M.setPhase(ctl, phase)
  if ctl.phase ~= phase then
    ctl.phase = phase
    ctl.phaseTime = 0
    if phase ~= "release" then
      ctl.releaseHeading = nil
    end
  end
end

local function probeUpdate(ctl, speed, yawRateNow, dt)
  local p, cfg = ctl.probe, ctl.cfg
  if p.state == "pending" then
    if speed >= cfg.probeMinSpeed then
      p.state, p.t = "plus", 0
    end
    return nil
  end
  if p.state ~= "plus" and p.state ~= "minus" then
    return nil
  end
  p.t = p.t + dt
  -- Skip the first third of each half: the steering actuator is rate limited
  -- and the yaw rate needs a moment to build.
  local settle = cfg.probeHalfDuration / 3
  if p.state == "plus" then
    if p.t > settle then
      p.sumPlus, p.nPlus = p.sumPlus + yawRateNow, p.nPlus + 1
    end
    if p.t >= cfg.probeHalfDuration then
      p.state, p.t = "minus", 0
    end
    return cfg.probeSteer
  end
  if p.t > settle then
    p.sumMinus, p.nMinus = p.sumMinus + yawRateNow, p.nMinus + 1
  end
  if p.t >= cfg.probeHalfDuration then
    local plus = p.nPlus > 0 and p.sumPlus / p.nPlus or nil
    local minus = p.nMinus > 0 and p.sumMinus / p.nMinus or nil
    local sign, conclusive = M.decideSteerSign(plus, minus, cfg.probeMinYawDiff, ctl.inputForLeft)
    ctl.inputForLeft = sign
    p.state = conclusive and "done" or "inconclusive"
    p.yawPlus, p.yawMinus = plus, minus
    return 0
  end
  return -cfg.probeSteer
end

-- One control step.
-- inp = {
--   police = { frontX, frontY, fx, fy, vx, vy },     -- own front bumper, unit heading, velocity
--   target = { frontX, frontY, fx, fy, vx, vy, length },
--   yawRate = police yaw rate (rad/s, + = left), used by the steering probe,
--   targetYawRate = target yaw rate (rad/s), optional feed-forward,
-- }
-- Returns out = { steer (raw input), throttle, brake, eLong, eLat, sDes, yDes,
--   s, y, leftCmd, aborted, abortReason, probeState }.
-- `steer` is already in BeamNG's raw input sign (via inputForLeft).
function M.update(ctl, inp, dt)
  local cfg = ctl.cfg
  local p, t = inp.police, inp.target
  ctl.phaseTime = ctl.phaseTime + dt

  local tfx, tfy = M.unit(t.fx, t.fy)
  local pfx, pfy = M.unit(p.fx, p.fy)
  local rearX, rearY = M.rearFromFront(t.frontX, t.frontY, tfx, tfy, t.length)

  -- Police front bumper in the target frame.
  local s, y = M.toFrame(p.frontX, p.frontY, rearX, rearY, tfx, tfy)

  -- Setpoints, slewed.
  local sGoal, yGoal = M.desiredPosition(cfg, ctl.phase, t.length)
  if ctl.sDes == nil then
    ctl.sDes, ctl.yDes = s, y
  end
  ctl.sDes = M.slew(ctl.sDes, sGoal, cfg.longitudinalSlewRate, dt)
  ctl.yDes = M.slew(ctl.yDes, yGoal, cfg.lateralSlewRate, dt)

  local out = {
    s = s, y = y, sDes = sGoal, yDes = yGoal,
    -- Errors are reported against the final goal, not the slewed setpoint,
    -- so "time to settle" includes the transition.
    eLong = sGoal - s, eLat = yGoal - y,
    steer = 0, throttle = 0, brake = 0, leftCmd = 0,
    aborted = false, probeState = ctl.probe.state,
  }

  local policeSpeed = math.sqrt(p.vx * p.vx + p.vy * p.vy)
  local targetAlong = t.vx * tfx + t.vy * tfy
  local policeAlong = p.vx * tfx + p.vy * tfy

  if ctl.observeOnly or ctl.phase == "idle" or ctl.phase == "aiChase" then
    return out
  end

  -- Safety: too fast, or lost the lateral position while holding it.
  local holding = ctl.phase == "follow" or ctl.phase == "pitSetup"
  if not ctl.abortReason then
    if policeSpeed > cfg.speedAbort then
      ctl.abortReason = "speed"
    elseif holding and math.abs(out.eLat) > cfg.lateralAbort and ctl.phaseTime > 3 then
      ctl.abortReason = "lateral"
    end
  end
  if ctl.abortReason then
    out.aborted, out.abortReason = true, ctl.abortReason
    out.brake = cfg.stopBrake
    return out
  end

  if ctl.phase == "release" then
    if ctl.releaseHeading == nil then
      ctl.releaseHeading = M.heading(tfx, tfy)
    end
    local headingErr = M.wrapAngle(ctl.releaseHeading - M.heading(pfx, pfy))
    local leftCmd = M.clamp(cfg.headingKp * headingErr / cfg.maxWheelAngle, -cfg.steerLimit, cfg.steerLimit)
    out.leftCmd = leftCmd
    out.steer = leftCmd * ctl.inputForLeft
    out.brake = policeSpeed > 1 and cfg.releaseBrake or cfg.stopBrake
    M.pidReset(ctl.speedPid)
    return out
  end

  -- Longitudinal: gap error -> commanded speed -> pedals.
  local eS = ctl.sDes - s
  local relCmd = M.clamp(cfg.gapKp * eS, -cfg.maxClosingSpeed, cfg.maxClosingSpeed)
  local vCmd = math.min(math.max(targetAlong + relCmd, 0), cfg.softSpeedCap)
  local pedal = M.pidStep(ctl.speedPid, vCmd - policeAlong, dt)
  if ctl.phase == "nudge" then
    pedal = pedal + cfg.nudgeThrottleBias
  end
  if pedal > cfg.brakeDeadband then
    out.throttle = math.min(pedal, cfg.throttleMax)
  elseif pedal < -cfg.brakeDeadband then
    out.brake = math.min(-pedal, cfg.brakeMax)
  end

  -- Steering-sign probe. Until it has run, the steering sign is unverified,
  -- so the wheel is held straight (the cars are spawned aligned).
  if ctl.phase == "warmup" then
    local probeRaw = probeUpdate(ctl, policeSpeed, inp.yawRate or 0, dt)
    out.probeState = ctl.probe.state
    if probeRaw ~= nil then
      out.steer = probeRaw
      return out
    end
    if ctl.probe.state == "pending" then
      return out
    end
  end

  -- Lateral: cascaded law towards the (slewed) commanded offset line.
  local relHeading = M.wrapAngle(M.heading(pfx, pfy) - M.heading(tfx, tfy))
  local eY = ctl.yDes - y
  if holding and math.abs(eY) < cfg.lateralIBand then
    ctl.latI = ctl.latI + eY * dt
    if cfg.lateralKi > 0 then
      local maxI = cfg.lateralILimit / cfg.lateralKi
      ctl.latI = M.clamp(ctl.latI, -maxI, maxI)
    end
  end
  local leftCmd
  if ctl.phase == "nudge" then
    -- Open-loop nudge: the lateral loop would fight the inward motion, so it
    -- is suspended. Keep the target's yaw rate as feed-forward and add a fixed
    -- input towards the target (police on the left, side +1, steers right).
    local ff = math.atan(cfg.wheelbase * (inp.targetYawRate or 0) / math.max(policeSpeed, cfg.minSteerSpeed))
    leftCmd = M.clamp(ff / cfg.maxWheelAngle - cfg.side * cfg.nudgeSteer, -1, 1)
  else
    local angle = M.lateralWheelAngle(cfg, eY, relHeading, policeSpeed, inp.targetYawRate)
      + cfg.lateralKi * ctl.latI
    leftCmd = M.clamp(angle / cfg.maxWheelAngle, -cfg.steerLimit, cfg.steerLimit)
  end
  out.leftCmd = leftCmd
  out.steer = leftCmd * ctl.inputForLeft
  return out
end

return M

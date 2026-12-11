-- pog_driver_control: the police driver's control law (vehicle VM, pure Lua).
--
-- Loaded in each police car's vehicle Lua VM by pog_driver (the glue), and in unit
-- tests through tests/support/modfile.lua. No BeamNG calls: every input arrives as
-- plain numbers, every output is plain numbers. Ported from the Milestone 0 driver
-- spike (pog_spike_driverControl), which held 2.7 cm lateral / 1.1 cm gap RMS in game.
--
-- Frames and sign conventions (BeamNG world: x, y horizontal, z up, right-handed):
--   * Everything here is 2D in the horizontal plane.
--   * A heading is a unit vector (fx, fy). Its left is (-fy, fx). Heading angles
--     (atan2(fy, fx)) grow counter-clockwise, so a positive yaw rate is a left turn.
--   * TARGET FRAME: origin at the centre of the target car's REAR bumper, `s` along the
--     target's heading (+ forward), `y` to its left (+ left). All position goals and
--     errors are expressed in it.
--   * The police reference point is the centre of its own FRONT bumper.
--       follow      goal (s, y) = (-gap, 0): front bumper `gap` metres behind the rear bumper,
--                   measured in the TRAIL FRAME instead (see below)
--   * TRAIL FRAME (follow only): the target's recent rear-bumper path (a breadcrumb trail).
--     `s` is the arc length along that trail relative to the target's rear bumper (- = behind),
--     `y` the offset to the left of the trail. A car following the trail takes every curve
--     and lane change where the target did. (The target frame swings sideways by gap * turn
--     angle in a curve: the first in-game run aborted follow on "lateral" after 4 s.)
--       holdBeside  goal (s, y) = (along, side * offset), offset = tw/2 + ow/2 + lateralGap
--   * gapError = sGoal - s (+ = police must move forward); lateralError = yGoal - y
--     (+ = police must move left).
--   * leftCmd is a normalised steering demand, +1 = full left. The raw input BeamNG takes
--     (input.event("steering", raw)) is leftCmd * inputForLeft. Vanilla input.lua sends
--     steering = right - left (kbdSteer, atlas 0.40.5), i.e. inputForLeft = -1; the M0
--     probe measured the sign in game but its value was not recorded in RESULTS.md, so
--     a one-time steering probe still confirms it per car (see "steering probe").
--   * Pedals: one signed "pedal" value, + = throttle, - = brake, both 0..1.
--
-- Modes (M.MODES; boxing will be added as a new entry):
--   idle        released: no inputs from us, vanilla AI off
--   stop        brake in a straight line to a standstill, then parking brake
--   follow      hold `gap` behind the target, centred on it
--   holdBeside  hold a slot beside the target (`side`, `along`; `gap` = side clearance, default lateralGap)
--   matchSpeed  match the target's speed; steer by holding the heading relative to the
--               target (vanilla lane keeping is not available while our inputs drive)
--   aiTraffic   hand the car to vanilla AI traffic mode (the glue calls ai.setMode)
--   aiGoto      vanilla AI drives to a road-graph node (`node`), at `speedCap` or the limit
--   aiFollow    vanilla AI follows the vehicle `targetId` (pursuit at a distance)
--   aiChase     vanilla AI chase mode on the vehicle `targetId` (presses it; vanilla police pursuit driver)
--   pit         PIT manoeuvre on the target from `side`: align at its rear quarter, push, break off
--   boxLead     rolling box, lead car: get in front of the target (`gap` between bumpers) and, with
--               `squeeze`, drive slower than it to bring it to a stop
--   race        drive the corridor from the GE side (setCorridor) on the racing line, on the tyre limit
--               (pog_lib/race_driver): `gap` behind the target when one is fed, `pass` to ignore it,
--               `speedCap`, `aggression`. No steering probe, own speed cap (raceMaxSpeed), inputs
--               marked for the game's AI input filter (out.filter = "ai").
-- Command flags: `box` (contact with the target is expected, no contact abort), `offset` (follow:
-- lateral offset from the target's centre line, m, + = left; officers park offset to the left).
--
-- Smooth transitions: position setpoints are slewed and routed around the target
-- (never through it), the relative speed demand is slewed, and both outputs (steering
-- and pedal) are rate limited, so no mode change produces a step.

local RD = require("pog_lib/race_driver")
local KT = require("pog_lib/kturn")

local M = {}

---------------------------------------------------------------------------
-- tuning (every value can be overridden through pog_driver.configure{tuning = {...}})
---------------------------------------------------------------------------

M.DEFAULTS = {
  -- geometry
  wheelbase = 2.9,              -- m, police wheelbase estimate (full-size sedan), used by the bicycle model
  maxWheelAngle = 0.55,         -- rad, road-wheel angle at full steering input (estimate, M0 value)
  rearAxleFraction = 0.22,      -- target rear axle, as a fraction of its length from the rear bumper (M0)

  -- commanded positions
  followGap = 10.0,             -- m, front bumper to target rear bumper (GE setting drivers.followGap)
  lateralGap = 0.5,             -- m, side-to-side clearance in holdBeside (GE setting drivers.lateralGap)
  longClearance = 2.0,          -- m, bumper clearance kept while a setpoint passes the target's lane
  pathTolerance = 0.15,         -- m, how far the car may lag its setpoint before a path step proceeds

  -- follow trail (breadcrumbs of the target's rear bumper)
  trailSpacing = 1.0,           -- m between stored trail points
  trailLength = 250.0,          -- m of trail kept behind the target
  trailCurvatureSpan = 3,       -- segments on each side used to estimate the trail's curvature
  trailWindowBack = 10.0,       -- m of trail behind the last projection searched for the new one
  trailWindowAhead = 40.0,      -- m ahead (the projection only moves along the trail, never jumps
                                -- to another part of it, e.g. where the target looped back)
  trailLookahead = 25.0,        -- m of trail ahead of the car checked for curves
  curveLatAccel = 5.0,          -- m/s^2, speed cap on the trail: v <= sqrt(curveLatAccel / curvature)

  -- setpoint and output rate limits (no steps on mode changes)
  lateralSlewRate = 1.0,        -- m/s, lateral setpoint speed (M0)
  longitudinalSlewRate = 3.0,   -- m/s, longitudinal setpoint speed (M0)
  setpointDecel = 1.0,          -- m/s^2, the longitudinal setpoint slows down at this rate before it stops at a
                                -- waypoint (the passing edge or the goal), so the car, which lags it, can stop
                                -- there too instead of overshooting into the target's length (about 1/4 of the
                                -- braking the position modes may use, so the car keeps up)
  relSpeedSlewRate = 3.0,       -- m/s^2, change rate of the relative speed demand
  steerSlewRate = 3.0,          -- leftCmd units per s (full lock in 0.33 s)
  pedalSlewRate = 3.0,          -- pedal units per s (throttle 0.2 to brake 0.6 in 0.27 s)

  -- steering: cascaded lateral law (lateral error -> lateral speed -> heading -> yaw rate -> wheel)
  lateralKp = 1.0,              -- (m/s of lateral speed) per m of lateral error (M0)
  maxLateralSpeed = 1.2,        -- m/s (M0)
  headingKpLat = 2.5,           -- (rad/s of yaw rate) per rad of heading error (M0)
  maxRelHeading = 0.25,         -- rad, cap on the commanded heading relative to the target (M0)
  minSteerSpeed = 3.0,          -- m/s, floor used when dividing by speed (M0)
  lateralKi = 0.01,             -- rad of wheel per (m * s) of lateral error (M0)
  lateralILimit = 0.05,         -- rad, cap on the integral wheel trim (M0)
  lateralIBand = 0.2,           -- m, the integral only runs inside this lateral error (M0)
  steerLimit = 0.5,             -- max |leftCmd| at and above steerLimitFullSpeed (M0)
  steerLimitLow = 0.9,          -- max |leftCmd| at and below steerLimitLowSpeed (city corners; at 0.5 the
                                -- tightest circle is about 10 m radius, too wide for a 90 degree corner)
  steerLimitLowSpeed = 6.0,     -- m/s
  steerLimitFullSpeed = 14.0,   -- m/s, linear blend in between

  -- longitudinal: gap -> relative speed -> pedal PID on speed
  gapKp = 0.8,                  -- (m/s) per m of gap error (M0)
  maxClosingSpeed = 4.0,        -- m/s, |relative speed| the gap loop may ask for (M0)
  speedKp = 0.40,               -- pedal per (m/s) (M0)
  speedKi = 0.30,               -- pedal per (m/s * s) (M0)
  speedKd = 0.0,                -- pedal per (m/s^2) (M0: unused)
  speedILimit = 0.3,            -- pedal, cap on the integral share (drag and gentle grades) (M0)
  throttleMax = 0.7,            -- pedal (M0)
  brakeMax = 0.6,               -- pedal, position modes (M0)
  brakeDeadband = 0.03,         -- pedal demand below which neither pedal is pressed (M0)
  maxSpeed = 25.0,              -- m/s, hard cap on the speed demand (GE setting drivers.maxSpeed)
  raceMaxSpeed = 80.0,          -- m/s, the same for race mode (GE setting drivers.raceMaxSpeed)

  -- stopping
  stopBrake = 0.6,              -- pedal while braking to a stop (stop mode, stale target, aborts) (M0)
  standstillSpeed = 1.0,        -- m/s, below this a brake demand becomes the parking brake (M0)

  -- steering probe (once per car, only if the sign is not already known)
  steerProbe = true,            -- false: trust inputForLeft = -1 without probing (GE setting drivers.steeringProbe)
  probeMinSpeed = 5.0,          -- m/s before the probe starts (M0)
  probeSteer = 0.06,            -- raw input for each half of the probe (M0)
  probeHalfDuration = 0.6,      -- s per half (M0)
  probeMinYawDiff = 0.02,       -- rad/s between the halves needed to call the probe conclusive (M0)
  probeMaxAttempts = 3,         -- inconclusive probes before giving up (keeps inputForLeft = -1)

  -- safety (the GE side has its own, independent checks)
  targetTimeout = 0.5,          -- s without a target pose before braking
  targetLostAbort = 2.0,        -- s of stale target before the command is aborted
  overspeedMargin = 6.0,        -- m/s above maxSpeed that counts as overspeed
  overspeedHold = 2.0,          -- s of continuous overspeed before aborting
  lateralAbort = 4.0,           -- m of error against the slewed lateral setpoint
  lateralAbortHold = 1.0,       -- s of continuous lateral error before aborting
  contactOverlap = 0.3,         -- m both bodies must overlap (in the target frame) to count as contact
  stuckSpeedCmd = 3.0,          -- m/s: asking for at least this much...
  stuckSpeed = 1.0,             -- m/s: ...while moving slower than this...
  stuckThrottle = 0.3,          -- ...with at least this much throttle...
  stuckHold = 3.0,              -- s: ...for this long means the car is stuck (wall, barrier, kerb)

  -- PIT (precision immobilisation technique). Phases: align -> contact -> clear (see pitStep).
  -- In-game run 2026-12-11 (Greyson: "overshoots a lot ... just accelerates and sideswipes me, more on my side,
  -- and not enough force"): the push ran at its entry speed + 2.5 m/s and slid 20-27 m past the slot along his
  -- doors. Now it holds the slot behind his rear axle and turns its nose into the quarter (two-car contact
  -- simulation, tests/support/sim_contact.lua: spins a car whose driver counter-steers from 40 to 90 mph).
  pitAlong = 0.6,               -- m: police front bumper this far ahead of the target's rear bumper (its
                                -- front corner on the target's rear quarter, behind the rear axle)
  pitLateralGap = 0.4,          -- m side clearance while aligning
  pitClosingSpeed = 8.0,        -- m/s: how much faster than the target it may come up to the slot
  pitAlignTol = 1.0,            -- m along-error accepted to start the push
  pitAlignLatTol = 0.5,         -- m lateral error accepted to start the push
  pitAlignHeading = 0.2,        -- rad heading difference accepted to start the push
  pitAlignHold = 0.25,          -- s the alignment must hold
  pitAlignTimeout = 10.0,       -- s to get aligned before giving up
  -- The push is committed (in-game run 2026-12-09: "it brakes in the middle and doesn't commit"): no hard
  -- brake, nose held in, and long enough to turn the car, not to tap it.
  pitPush = 1.6,                -- m: the lateral goal in the push lies this far inside the touching line
  pitPushRate = 3.0,            -- m/s: lateral setpoint speed in the push (a firm, steady steer-in)
  pitPushHeading = 0.5,         -- rad (29 deg) the nose turns into the target's rear quarter in the push
  pitPushTurnS = 0.3,           -- s to turn the nose in (a firm quarter turn of the wheel, as officers are taught)
  pitPushHeadingKp = 4.0,       -- (rad/s of yaw rate) per rad of heading error in the push
  pitPushLatSpeed = 10.0,       -- m/s the nose closes in sideways at most (sets the angle at speed)
  pitPushAccel = 11.0,          -- m/s^2 of the unit's own turn into the target (stays inside its grip)
  pitHoldRel = 2.0,             -- m/s: the push holds the slot beside the rear quarter within this relative speed
  pitPushCreep = 1.5,           -- m/s faster than the slot asks: keeps the nose pressed into the quarter
  pitMaxBrake = 0.3,            -- the deepest brake the push may use (it holds the slot, it does not stop)
  pitContactTime = 2.5,         -- s of push before breaking off
  pitSpinYawRate = 0.7,         -- rad/s target yaw rate that means it is rotating (success)
  pitSpinHeading = 0.6,         -- rad heading difference to the target that also means it rotated
  pitClearBack = 10.0,          -- m behind the target's rear bumper after breaking off
  -- Rolling box (lead car).
  boxLeadGap = 3.0,             -- m between the target's front bumper and the lead car's rear bumper
  boxSqueezeSpeed = 1.5,        -- m/s slower than the target while squeezing (it closes up and must brake)
  -- Blocking a slow or standing target. A car only moves sideways while it rolls forward, so beside a
  -- target that hardly moves it needs road of its own to pull out and to cut in.
  blockSlowSpeed = 3.0,         -- m/s: a target slower than this counts as (nearly) standing for the routing
  pullOutLength = 9.0,          -- m of forward travel to pull out one car width from behind a standing target
  cutClearance = 0.6,           -- m: rear bumper this far past a slow target's nose before cutting in front of it
  blockCutLength = 3.0,         -- m further ahead the lead stops in front of a standing target: it arrives while
                                -- still cutting in, so it stands at an angle across the target's nose
  blockLateralBoost = 1.0,      -- the sideways setpoint moves this much faster (share on top) beside a standing target
  blockLateralSpeed = 1.8,      -- m/s of sideways speed the steering may ask for there (maxLateralSpeed otherwise)
  blockRelHeading = 0.6,        -- rad it may point across a standing target's heading (maxRelHeading otherwise)
  blockExtraSide = 0.5,         -- m wider berth while passing a standing target (the car must really get clear
                                -- of its lane before the road behind it runs out)
}

-- Not tunable: conventions and fallbacks.
local DEFAULT_INPUT_FOR_LEFT = -1      -- vanilla kbdSteer sends right - left (atlas 0.40.5 input.lua)
local DEFAULT_SIDE = 1                 -- +1 = left of the target (also the side used to pass it)
local DEFAULT_OWN = { length = 5.0, width = 2.0, front = 2.5 } -- m, used until configure sends dims
local MAX_STEP_DT = 0.25               -- s, a longer frame (hitch, pause) is integrated as this long
local TRAIL_SEED_SIDE_M = 6.0          -- m: a car further to the side than this starts its trail at itself

-- Probe states reported in telemetry.
M.PROBE = { pending = "pending", plus = "plus", minus = "minus", done = "done",
  inconclusive = "inconclusive", skipped = "skipped", known = "known" }

---------------------------------------------------------------------------
-- small math helpers
---------------------------------------------------------------------------

--- Clamp x into [lo, hi].
function M.clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

--- Wrap an angle (rad) into (-pi, pi].
function M.wrapAngle(a)
  local twoPi = 2 * math.pi
  a = a % twoPi
  if a > math.pi then
    a = a - twoPi
  end
  return a
end

--- Normalise a 2D vector. Returns ux, uy, length; (0, 0, 0) for a zero vector.
function M.unit(x, y)
  local len = math.sqrt(x * x + y * y)
  if len < 1e-9 then
    return 0, 0, 0
  end
  return x / len, y / len, len
end

--- Heading angle (rad, counter-clockwise from +x) of a direction vector.
function M.heading(fx, fy)
  return math.atan2(fy, fx)
end

--- Move `current` towards `target` by at most rate * dt. Returns the new value.
function M.slew(current, target, rate, dt)
  local step = rate * dt
  if target > current + step then
    return current + step
  elseif target < current - step then
    return current - step
  end
  return target
end

--- Like slew, but the speed also falls to zero as `current` nears `target`, as if it
-- decelerated at `decel` (units/s^2): rate = min(rate, sqrt(2 * decel * distance)).
-- A setpoint moved this way stops smoothly instead of abruptly. Returns the new value.
function M.slewProfiled(current, target, rate, decel, dt)
  local limit = math.min(rate, math.sqrt(2 * decel * math.abs(target - current)))
  return M.slew(current, target, limit, dt)
end

--- Express world point (px, py) in a frame with origin (ox, oy) and unit heading
-- (fx, fy). Returns s (along the heading) and y (to its left).
function M.toFrame(px, py, ox, oy, fx, fy)
  local dx, dy = px - ox, py - oy
  return dx * fx + dy * fy, -dx * fy + dy * fx
end

--- Inverse of toFrame: frame coordinates (s, y) back to world x, y.
function M.fromFrame(s, y, ox, oy, fx, fy)
  return ox + s * fx - y * fy, oy + s * fy + y * fx
end

--- Yaw rate (rad/s, + = left) from two consecutive headings (rad) over dt (s).
function M.yawRate(prevHeading, heading, dt)
  if not dt or dt <= 0 then
    return 0
  end
  return M.wrapAngle(heading - prevHeading) / dt
end

--- True if v is a finite number.
function M.isFinite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

--- Serialise a flat table into a Lua table literal for the vehicle -> GE message.
-- Only identifier keys survive; values must be finite numbers, booleans, or strings
-- that are themselves plain identifiers (mode names, reasons). Everything else is
-- dropped, so the result is always safe to embed in a command string.
function M.encode(t)
  local keys = {}
  for k in pairs(t or {}) do
    if type(k) == "string" and string.find(k, "^[%a_][%w_]*$") then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    local v, text = t[k], nil
    if type(v) == "number" then
      if M.isFinite(v) then
        text = string.format("%.6g", v)
      end
    elseif type(v) == "boolean" then
      text = tostring(v)
    elseif type(v) == "string" and string.find(v, "^[%a_][%w_]*$") then
      text = '"' .. v .. '"'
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

--- Create a PID state. opts: kp, ki, kd, iLimit (clamp on the integral share ki * I),
-- outMin, outMax.
function M.newPid(opts)
  return {
    kp = opts.kp or 0, ki = opts.ki or 0, kd = opts.kd or 0,
    iLimit = opts.iLimit or math.huge,
    outMin = opts.outMin or -math.huge, outMax = opts.outMax or math.huge,
    integral = 0, prevErr = nil,
  }
end

--- Advance a PID by one step and return the clamped output. Anti-windup: the integral
-- share is clamped to +/- iLimit, and the integral does not grow while the output is
-- saturated in the direction the error pushes (conditional integration).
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

--- Reset a PID's memory.
function M.pidReset(pid)
  pid.integral = 0
  pid.prevErr = nil
end

--- Bumpless start: set the integral so that the next step with error `err` outputs
-- `output` (as far as the integral limit allows).
function M.pidPreload(pid, output, err)
  pid.prevErr = nil
  if pid.ki == 0 then
    pid.integral = 0
    return
  end
  local maxIntegral = pid.iLimit / math.abs(pid.ki)
  pid.integral = M.clamp((output - pid.kp * err) / pid.ki, -maxIntegral, maxIntegral)
end

---------------------------------------------------------------------------
-- steering laws and geometry
---------------------------------------------------------------------------

--- Cascaded lateral law for a kinematic bicycle.
--   eY: lateral error (m, + = move left); relHeading: police heading minus target heading
--   (rad, + = police points more left); speed: police speed (m/s); targetYawRate: rad/s,
--   feed-forward for curves; headingFF: rad, relative heading the car needs to stay put in
--   the (turning) target frame (see curveHeading; default 0). Returns the road-wheel angle
--   (rad, + = left). With eY = 0 and no headingFF it reduces to holding the target's
--   heading (used by matchSpeed).
function M.lateralWheelAngle(cfg, eY, relHeading, speed, targetYawRate, headingFF, slowShare)
  local v = math.max(speed, cfg.minSteerSpeed)
  -- slowShare (0..1, optional): how nearly the target stands still. Beside a standing car the police car
  -- may turn across its heading much further (pull out, cut in front of it); at speed that would spin it.
  local k = M.clamp(slowShare or 0, 0, 1)
  local maxLat = cfg.maxLateralSpeed + (cfg.blockLateralSpeed - cfg.maxLateralSpeed) * k
  local maxHeading = cfg.maxRelHeading + (cfg.blockRelHeading - cfg.maxRelHeading) * k
  local vLat = M.clamp(cfg.lateralKp * eY, -maxLat, maxLat)
  local headingDes = M.clamp(math.asin(M.clamp(vLat / v, -1, 1)), -maxHeading, maxHeading)
    + M.clamp(headingFF or 0, -cfg.maxRelHeading, cfg.maxRelHeading)
  local yawRateDes = cfg.headingKpLat * M.wrapAngle(headingDes - relHeading) + (targetYawRate or 0)
  return math.atan(cfg.wheelbase * yawRateDes / v)
end

--- Wheel angle (rad, + = left) in the PIT push: turn the nose into the target (side +1 = the unit is on its
-- left, so it turns right) to pitPushHeading over pitPushTurnS and hold it there.
function M.pitPushWheel(cfg, side, t, relHeading, speed, targetYawRate)
  local v = math.max(speed, cfg.minSteerSpeed)
  local share = M.clamp(t / cfg.pitPushTurnS, 0, 1)
  -- The angle sets how fast the nose closes in sideways (v sin angle): at speed a smaller angle does it, and
  -- a wide one would make the unit spin itself.
  local angle = math.min(cfg.pitPushHeading, math.asin(M.clamp(cfg.pitPushLatSpeed / v, 0, 1)))
  local headingDes = -side * angle * share
  local yawRateDes = cfg.pitPushHeadingKp * M.wrapAngle(headingDes - relHeading)
  local yawMax = cfg.pitPushAccel / v
  yawRateDes = M.clamp(yawRateDes, -yawMax, yawMax) + (targetYawRate or 0)
  return math.atan(cfg.wheelbase * yawRateDes / v)
end

--- Relative heading (rad, + = left of the target's heading) at which a car keeps a fixed
-- place in the target frame while the target turns at `targetYawRate` (rad/s).
-- The target frame rotates about the target's rear axle (sAxle, m from its rear bumper);
-- a point `ds` metres along the target's heading from that axle moves sideways at
-- yawRate * ds. Our car's velocity points along its heading at its own rear axle, `lf`
-- metres behind its front bumper at `s`, so it must point asin(yawRate * (s - lf - sAxle) / v)
-- off the target's heading. Following 15 m behind on a 170 m radius that is about 5 degrees;
-- without it the lateral loop settled more than a metre to the inside of the curve.
function M.curveHeading(targetYawRate, s, lf, sAxle, speed, minSpeed)
  local v = math.max(speed, minSpeed)
  return math.asin(M.clamp((targetYawRate or 0) * (s - lf - sAxle) / v, -1, 1))
end

--- Wheel angle (rad, + = left) that turns the car back to a fixed world heading.
function M.headingHoldWheelAngle(cfg, headingErr, speed)
  local v = math.max(speed, cfg.minSteerSpeed)
  return math.atan(cfg.wheelbase * cfg.headingKpLat * M.wrapAngle(headingErr) / v)
end

--- Lateral distance between the two centre lines when holding beside the target:
-- half of each car's width plus the clearance between them (fixes M0 bug 3, where a
-- fixed 2.2 m offset was narrower than two 2.2 m wide cars).
function M.besideOffset(targetWidth, ownWidth, lateralGap)
  return targetWidth / 2 + ownWidth / 2 + lateralGap
end

--- Decide which raw steering sign turns the car left from the probe's mean yaw rates
-- (rad/s, + = left) under +probe and -probe input. Returns inputForLeft (+1/-1) and
-- whether the probe was conclusive; inconclusive keeps `fallback`.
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

--- Pedals that are safe at standstill: with arcade gearboxes holding the brake while
-- stopped can select reverse, so below standstillSpeed a brake demand becomes the
-- parking brake. Returns throttle, brake, parkingbrake.
function M.standstillPedals(cfg, speed, throttle, brake)
  if speed < cfg.standstillSpeed and brake > 0 and throttle <= 0 then
    return 0, 0, 1
  end
  return throttle, brake, 0
end

--- Route the slewed setpoint (sDes, yDes) towards the goal without passing through the
-- target. `fr` is the target frame view (s, y, length, width), `own` the police dims.
-- Zones, in the target frame:
--   * lengthways range R = (sLo, sHi): front-bumper positions where the police body
--     overlaps the target's length, plus longClearance at both ends;
--   * lateral zones: left (y >= clear), in line (|y| < clear), right (y <= -clear), where
--     clear = half of both widths + lateralGap / 2 (cars side by side with room).
-- In line AND inside R is a collision, so the setpoint never goes there:
--   * on a side the setpoint runs along the pass line, pathTolerance outside `clear`, and
--     the car counts as out of line only once it is actually beyond `clear`; the
--     tolerance must not eat into the side clearance (a car still converging on the
--     line used to be let into R with 0.1 m between the bodies);
--   * changing lateral zone (in line <-> side, or left <-> right) only happens outside R;
--   * moving through R only happens while on a side (passing on DEFAULT_SIDE when in line).
-- A lengthways edge counts as reached only when the actual position has followed the
-- setpoint (within pathTolerance). passSide (1 left, -1 right; optional): the side to pass on when in line.
-- Returns the new sDes, yDes.
function M.pathSetpoints(cfg, sDes, yDes, sGoal, yGoal, fr, own, dt, passSide)
  local clear = (fr.width + own.width) / 2 + cfg.lateralGap / 2
  local sLo = -cfg.longClearance
  local sHi = fr.length + own.length + cfg.longClearance
  local tol = cfg.pathTolerance
  local pass = clear + tol
  -- A slow target: wait further back before pulling out (the sideways move needs forward travel that the
  -- target's own motion no longer provides), and cut in as soon as the rear bumper is past its nose.
  local vT = fr.targetAlong
  local holdBack = 0
  if vT and vT < cfg.blockSlowSpeed then
    local share = 1 - math.max(0, vT) / cfg.blockSlowSpeed
    holdBack = cfg.pullOutLength * share
    sHi = fr.length + own.length + cfg.longClearance + (cfg.cutClearance - cfg.longClearance) * share
    pass = pass + cfg.blockExtraSide * share
  end
  local function zone(y)
    if y >= clear then return 1 elseif y <= -clear then return -1 end
    return 0
  end
  -- Current lateral zone: the setpoint's, unless the car itself is still in line.
  local cur = zone(yDes)
  if cur ~= 0 and math.abs(fr.y) < clear then
    cur = 0
  end
  local goalZone = zone(yGoal)
  local sInR = (sDes > sLo and sDes < sHi) or (fr.s > sLo + tol and fr.s < sHi - tol)
  local crosses = math.max(sDes, sGoal) > sLo and math.min(sDes, sGoal) < sHi
  -- Edge of R to wait at: the one on our side, or (inside R) behind unless the goal is ahead.
  local edge
  if sDes <= sLo then
    edge = sLo
  elseif sDes >= sHi then
    edge = sHi
  else
    edge = sGoal >= sHi and sHi or sLo
  end

  local sT, yT = sGoal, yGoal
  if cur == goalZone then
    if cur == 0 and crosses then
      sT, yT = edge, (passSide or DEFAULT_SIDE) * pass -- in line and the target is in the way: pass on a side
      if edge == sLo and holdBack > 0 then
        -- Pull out while still rolling up to it: the setpoint runs on only as far as the car is out.
        local out = math.min(1, math.abs(fr.y) / clear)
        sT = sLo - holdBack * (1 - out)
      end
    end
  elseif sInR then
    if cur == 0 then
      sT = sDes -- already overlapping (should not happen): only move out sideways
    else
      sT, yT = edge, cur * pass -- alongside: leave R lengthways before changing zone
    end
  elseif crosses then
    if goalZone == 0 then
      yT = cur * pass -- goal in line beyond the target: pass it on our side first
    else
      sT = edge -- goal alongside: change lateral zone before entering R
    end
  end
  return M.slewProfiled(sDes, sT, cfg.longitudinalSlewRate, cfg.setpointDecel, dt),
    M.slew(yDes, yT, cfg.lateralSlewRate * (1 + cfg.blockLateralBoost * (holdBack / cfg.pullOutLength)), dt)
end

---------------------------------------------------------------------------
-- follow trail
---------------------------------------------------------------------------

--- An empty trail. Points are { x, y } with cumulative arc length `arc[i]` (m).
function M.newTrail()
  return { x = {}, y = {}, arc = {}, n = 0 }
end

--- Append the target's rear bumper position if it moved at least `spacing` metres from the
-- last stored point, and drop points more than `maxLength` metres of arc behind the newest.
-- The newest point is always the latest sample (moved in place until spacing is reached),
-- so the trail ends exactly at the target. Returns the trail.
function M.trailPush(trail, x, y, spacing, maxLength)
  local n = trail.n
  if n == 0 then
    trail.x[1], trail.y[1], trail.arc[1], trail.n = x, y, 0, 1
    trail.fixed = 1
    return trail
  end
  -- trail.fixed: index of the last point that is at least `spacing` from its predecessor.
  local fx, fy = trail.x[trail.fixed], trail.y[trail.fixed]
  local d = math.sqrt((x - fx) ^ 2 + (y - fy) ^ 2)
  local i = trail.fixed + 1
  trail.x[i], trail.y[i], trail.arc[i] = x, y, trail.arc[trail.fixed] + d
  for k = i + 1, n do
    trail.x[k], trail.y[k], trail.arc[k] = nil, nil, nil
  end
  trail.n = i
  if d >= spacing then
    trail.fixed = i
  end
  -- Drop old points in chunks (keeps at least two points).
  local newest = trail.arc[trail.n]
  local drop = 0
  while drop + 2 < trail.n and newest - trail.arc[drop + 2] > maxLength do
    drop = drop + 1
  end
  if drop >= 16 then
    local nx, ny, na = {}, {}, {}
    for k = drop + 1, trail.n do
      nx[k - drop], ny[k - drop], na[k - drop] = trail.x[k], trail.y[k], trail.arc[k]
    end
    trail.x, trail.y, trail.arc = nx, ny, na
    trail.n, trail.fixed = trail.n - drop, trail.fixed - drop
  end
  return trail
end

--- Start a trail with a smooth leg from the police car (position, heading) to the target's
-- rear bumper (position, heading): a cubic Hermite curve sampled every `spacing` metres, so
-- the first leg has no kink and its curves are visible to the speed cap. The tangents are as
-- long as the straight distance, which keeps the leg free of loops for headings within about
-- 90 degrees of each other. Returns the trail.
function M.trailSeed(trail, px, py, pfx, pfy, tx, ty, tfx, tfy, spacing)
  local dist = math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2)
  local ax, ay = M.unit(pfx, pfy)
  local bx, by = M.unit(tfx, tfy)
  local steps = math.max(1, math.floor(dist / spacing + 0.5))
  for k = 0, steps - 1 do
    local u = k / steps
    local h00, h10 = 2 * u ^ 3 - 3 * u ^ 2 + 1, u ^ 3 - 2 * u ^ 2 + u
    local h01, h11 = -2 * u ^ 3 + 3 * u ^ 2, u ^ 3 - u ^ 2
    local x = h00 * px + h10 * dist * ax + h01 * tx + h11 * dist * bx
    local y = h00 * py + h10 * dist * ay + h01 * ty + h11 * dist * by
    M.trailPush(trail, x, y, spacing * 0.5, math.huge)
  end
  return trail
end

-- Unit heading of segment i (points i -> i+1), or nil if it has no length.
local function segmentDir(trail, i)
  local dx, dy = trail.x[i + 1] - trail.x[i], trail.y[i + 1] - trail.y[i]
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1e-6 then
    return nil
  end
  return dx / len, dy / len, len
end

--- Where a point is relative to the trail. Returns nil if the trail has no usable segment,
-- else a table { s, y, fx, fy, curvature }:
--   s          arc position relative to the trail's END (the target's rear bumper; - = behind).
--              Before the first point the first segment is extended backwards, after the
--              last point the last segment is extended forwards.
--   y          signed offset, + = left of the trail
--   fx, fy     trail heading at the projection
--   curvature  1/m, + = turning left, averaged over `span` segments on each side
function M.trailProject(trail, px, py, span, fromArc, toArc)
  local n = trail.n
  if n < 2 then
    return nil
  end
  local best, bestD2, bestT
  for i = 1, n - 1 do
    local fx, fy, len = segmentDir(trail, i)
    local inWindow = (fromArc == nil or trail.arc[i + 1] >= fromArc) and (toArc == nil or trail.arc[i] <= toArc)
    if fx and inWindow then
      local t = (px - trail.x[i]) * fx + (py - trail.y[i]) * fy
      local tc = M.clamp(t, 0, len)
      if (i == 1 and t < 0) or (i == n - 1 and t > len) then
        tc = t -- extend the first segment backwards and the last one forwards
      end
      local cx, cy = trail.x[i] + fx * tc, trail.y[i] + fy * tc
      local d2 = (px - cx) ^ 2 + (py - cy) ^ 2
      if not bestD2 or d2 < bestD2 then
        best, bestD2, bestT = i, d2, tc
      end
    end
  end
  if not best then
    return nil
  end
  local fx, fy = segmentDir(trail, best)
  local y = fx * (py - trail.y[best]) - fy * (px - trail.x[best])
  local arcAbs = trail.arc[best] + bestT
  local s = arcAbs - trail.arc[n]
  -- Curvature: heading change across the neighbouring segments over their arc length.
  local lo, hi = math.max(1, best - span), math.min(n - 1, best + span)
  local curvature = 0
  if hi > lo then
    local lx, ly = segmentDir(trail, lo)
    local hx, hy = segmentDir(trail, hi)
    local arcSpan = (trail.arc[hi] + trail.arc[hi + 1]) / 2 - (trail.arc[lo] + trail.arc[lo + 1]) / 2
    if lx and hx and arcSpan > 1e-3 then
      curvature = M.wrapAngle(M.heading(hx, hy) - M.heading(lx, ly)) / arcSpan
    end
  end
  return { s = s, y = y, fx = fx, fy = fy, curvature = curvature, arc = arcAbs, segment = best }
end

--- Largest |curvature| (1/m) of the trail from absolute arc `fromArc` to `fromArc + distance`.
function M.trailMaxCurvature(trail, fromArc, distance, span)
  local worst = 0
  for i = 2, trail.n - 2 do
    if trail.arc[i] > fromArc + distance then
      break
    end
    if trail.arc[i + 1] >= fromArc then
      local lo, hi = math.max(1, i - span), math.min(trail.n - 1, i + span)
      local lx, ly = segmentDir(trail, lo)
      local hx, hy = segmentDir(trail, hi)
      local arcSpan = (trail.arc[hi] + trail.arc[hi + 1]) / 2 - (trail.arc[lo] + trail.arc[lo + 1]) / 2
      if lx and hx and arcSpan > 1e-3 then
        worst = math.max(worst, math.abs(M.wrapAngle(M.heading(hx, hy) - M.heading(lx, ly)) / arcSpan))
      end
    end
  end
  return worst
end

---------------------------------------------------------------------------
-- modes
---------------------------------------------------------------------------

-- Mode table. Fields:
--   drives  our controller sends inputs in this mode
--   ai      vanilla AI mode the glue sets on entry ("disabled" whenever we drive)
--   target  needs a fresh target pose
--   goal    function(ctl, fr) -> sGoal, yGoal for position modes (nil: no position hold)
-- New tactics (PIT, boxing, rolling block) are new entries here: a goal function, and
-- if needed a steering/pedal override, without touching the shared loops.
M.MODES = {
  idle = { drives = false, ai = "disabled", target = false },
  aiTraffic = { drives = false, ai = "traffic", target = false },
  -- Vanilla AI navigation (M2): drive to a road-graph node, or follow a vehicle by id.
  aiGoto = { drives = false, ai = "manual", target = false },
  aiFollow = { drives = false, ai = "follow", target = false },
  aiChase = { drives = false, ai = "chase", target = false },
  stop = { drives = true, ai = "disabled", target = false },
  follow = {
    drives = true, ai = "disabled", target = true,
    goal = function(ctl, _)
      -- A gap shorter than longClearance would put the goal inside the passing range.
      return -math.max(ctl.cmd.gap or ctl.cfg.followGap, ctl.cfg.longClearance), ctl.cmd.offset or 0
    end,
  },
  holdBeside = {
    drives = true, ai = "disabled", target = true,
    goal = function(ctl, fr)
      local along = ctl.cmd.along or ctl.cfg.rearAxleFraction * fr.length
      local side = ctl.cmd.side or DEFAULT_SIDE
      -- `gap` on the command: a wider side clearance than the default (a unit that pulls alongside to
      -- fire wants a clear shot, not paint contact)
      return along, side * M.besideOffset(fr.width, ctl.own.width, ctl.cmd.gap or ctl.cfg.lateralGap)
    end,
  },
  matchSpeed = { drives = true, ai = "disabled", target = true },
  -- Racing line through the corridor from the GE side; the target (optional) only sets the gap.
  race = { drives = true, ai = "disabled", target = false, race = true },
  -- Three-point turn on a road too narrow to turn round in one sweep (pog_lib/kturn); the road comes with the
  -- command. The glue turns the wanted direction into pedals and gears (it reads the gearbox).
  kturn = { drives = true, ai = "disabled", target = false },
  -- PIT: align beside the target's rear quarter, steer firmly into it, break off and drop back.
  -- `fast`: capped by raceMaxSpeed like race mode, not by maxSpeed (a PIT is taken over from the race driver
  -- at chase speed; under the slow cap the car braked as the PIT began and could not line up above 56 mph).
  pit = {
    drives = true, ai = "disabled", target = true, pit = true, contactOk = true, fast = true,
    goal = function(ctl, fr)
      local side = ctl.cmd.side or DEFAULT_SIDE
      local cfg = ctl.cfg
      local touching = (fr.width + ctl.own.width) / 2
      local phase = ctl.pit and ctl.pit.phase or "align"
      if phase == "contact" then
        return cfg.pitAlong, side * (touching - cfg.pitPush)
      elseif phase == "clear" then
        return -cfg.pitClearBack, side * (touching + cfg.pitLateralGap)
      end
      return cfg.pitAlong, side * (touching + cfg.pitLateralGap)
    end,
  },
  -- Rolling box, lead car: in front of the target, centred; `squeeze` slows it down (see the speed loop).
  boxLead = {
    drives = true, ai = "disabled", target = true, contactOk = true, squeeze = true,
    goal = function(ctl, fr)
      local cfg = ctl.cfg
      local ahead = 0
      if fr.targetAlong and fr.targetAlong < cfg.blockSlowSpeed then
        ahead = cfg.blockCutLength * (1 - math.max(0, fr.targetAlong) / cfg.blockSlowSpeed)
      end
      return fr.length + ctl.own.length + (ctl.cmd.gap or cfg.boxLeadGap) + ahead, 0
    end,
  },
}

--- Normalise a command table {mode, gap, side, along, speedCap}. side accepts "left",
-- "right", 1 or -1. Returns the normalised command, or nil and a reason.
function M.normalizeCommand(cmd)
  if type(cmd) ~= "table" then
    return nil, "command must be a table"
  end
  local spec = M.MODES[cmd.mode]
  if type(cmd.mode) ~= "string" or not spec then
    return nil, "unknown mode " .. tostring(cmd.mode)
  end
  local out = { mode = cmd.mode }
  for _, key in ipairs({ "gap", "along", "speedCap", "offset", "closing" }) do
    local v = cmd[key]
    if v ~= nil then
      if not M.isFinite(v) then
        return nil, key .. " must be a finite number"
      end
      out[key] = v
    end
  end
  if out.gap and out.gap <= 0 then
    return nil, "gap must be > 0"
  end
  if out.speedCap and out.speedCap <= 0 then
    return nil, "speedCap must be > 0"
  end
  if out.closing and out.closing <= 0 then
    return nil, "closing must be > 0"
  end
  if cmd.aggression ~= nil then
    if not M.isFinite(cmd.aggression) then
      return nil, "aggression must be a finite number"
    end
    out.aggression = M.clamp(cmd.aggression, 0.1, 1.0)
  end
  if cmd.hot ~= nil then
    out.hot = cmd.hot == true
  end
  if cmd.box ~= nil then
    out.box = cmd.box == true
  end
  if cmd.squeeze ~= nil then
    out.squeeze = cmd.squeeze == true
  end
  if cmd.pass ~= nil then
    out.pass = cmd.pass == true
  end
  if cmd.catchUp ~= nil then
    out.catchUp = cmd.catchUp == true
  end
  if out.offset and math.abs(out.offset) > 5 then
    return nil, "offset must be within 5 m"
  end
  if cmd.mode == "aiGoto" then
    if type(cmd.node) ~= "string" or #cmd.node == 0 or #cmd.node > 128 then
      return nil, "aiGoto needs a road node name"
    end
    out.node = cmd.node
  end
  if cmd.mode == "kturn" then
    for _, key in ipairs({ "ax", "ay", "ex", "ey", "halfWidth" }) do
      if not M.isFinite(cmd[key]) then
        return nil, "kturn needs a finite " .. key
      end
      out[key] = cmd[key]
    end
    if out.halfWidth <= 0 or out.ex * out.ex + out.ey * out.ey < 0.25 then
      return nil, "kturn needs a road width and direction"
    end
  end
  if cmd.mode == "aiFollow" or cmd.mode == "aiChase" then
    if type(cmd.targetId) ~= "number" then
      return nil, cmd.mode .. " needs a targetId"
    end
    out.targetId = cmd.targetId
  end
  local side = cmd.side
  if side == "left" or side == 1 then
    out.side = 1
  elseif side == "right" or side == -1 then
    out.side = -1
  elseif side ~= nil then
    return nil, "side must be left or right"
  end
  return out
end

---------------------------------------------------------------------------
-- controller
---------------------------------------------------------------------------

-- Race driver geometry from the car's length (m): typical saloon proportions, used until something
-- better is known. The race driver trims its steering per corner, so a few percent do not matter.
local RACE_WHEELBASE_SHARE = 0.58
local RACE_FRONT_OVERHANG_SHARE = 0.19
local RACE_WHEELBASE_MIN_M, RACE_WHEELBASE_MAX_M = 2.2, 4.2

local function sizeRace(ctl)
  local rc = ctl.race.cfg
  rc.wheelbase = M.clamp(RACE_WHEELBASE_SHARE * ctl.own.length, RACE_WHEELBASE_MIN_M, RACE_WHEELBASE_MAX_M)
  rc.frontOverhang = RACE_FRONT_OVERHANG_SHARE * ctl.own.length
  rc.halfWidth = ctl.own.width / 2
end

-- The orders the race driver works to, from the current command.
local function raceOrders(ctl)
  local cap = ctl.cfg.raceMaxSpeed
  RD.command(ctl.race, { gap = ctl.cmd.gap, pass = ctl.cmd.pass, aggression = ctl.cmd.aggression,
    catchUp = ctl.cmd.catchUp,
    speedCap = math.min(ctl.cmd.speedCap or cap, cap) })
end

--- Create a controller. `overrides` replaces any key of M.DEFAULTS (unknown keys and
-- values of the wrong type are ignored and listed in ctl.ignoredOverrides). `raceOverrides`
-- does the same for pog_lib/race_driver's DEFAULTS.
function M.new(overrides, raceOverrides)
  local cfg, ignored = {}, {}
  for k, v in pairs(M.DEFAULTS) do
    cfg[k] = v
  end
  for k, v in pairs(overrides or {}) do
    local default = M.DEFAULTS[k]
    if default ~= nil and type(v) == type(default) and (type(v) ~= "number" or M.isFinite(v)) then
      cfg[k] = v
    else
      ignored[#ignored + 1] = tostring(k)
    end
  end
  table.sort(ignored)
  local ctl = {
    cfg = cfg,
    ignoredOverrides = ignored,
    own = { length = DEFAULT_OWN.length, width = DEFAULT_OWN.width, front = DEFAULT_OWN.front },
    mode = "idle",
    cmd = { mode = "idle" },
    modeTime = 0,
    sDes = nil, yDes = nil,       -- slewed setpoints in the target (or trail) frame (nil = latch on next step)
    trail = M.newTrail(),         -- follow: the target's rear-bumper breadcrumbs
    relCmd = 0,                   -- slewed relative speed demand (m/s)
    leftCmd = 0,                  -- rate-limited steering demand (+1 = full left)
    pedal = 0,                    -- rate-limited pedal (+ throttle, - brake)
    latI = 0,                     -- lateral integral (m*s)
    preload = true,               -- next PID step starts bumpless from `pedal`
    speedPid = M.newPid({
      kp = cfg.speedKp, ki = cfg.speedKi, kd = cfg.speedKd,
      iLimit = cfg.speedILimit, outMin = -cfg.brakeMax, outMax = cfg.throttleMax,
    }),
    inputForLeft = DEFAULT_INPUT_FOR_LEFT,
    probe = { state = cfg.steerProbe and M.PROBE.pending or M.PROBE.skipped, t = 0, attempts = 0,
      sumPlus = 0, nPlus = 0, sumMinus = 0, nMinus = 0 },
    stopHeading = nil,            -- world heading held while braking (latched on entry)
    staleTime = 0, overspeedTime = 0, lateralTime = 0, stuckTime = 0,
    aborted = false, abortReason = nil,
    releasing = false,            -- release(): stop, then go idle with the parking brake on
    parked = false,               -- stopped and holding the parking brake
    race = RD.new(raceOverrides), -- race mode's driver (line, grip learning); see raceStep
  }
  sizeRace(ctl)
  return ctl
end

--- Set the police car's own size: { length, width, front } in metres, where `front` is
-- the distance from the vehicle reference point (obj:getPosition()) to the front bumper.
-- Implausible values keep the previous ones. Returns true if all three were accepted.
function M.setOwnDims(ctl, dims)
  local ok = true
  dims = type(dims) == "table" and dims or {}
  if M.isFinite(dims.length) and dims.length > 1 and dims.length < 30 then
    ctl.own.length = dims.length
  else
    ok = false
  end
  if M.isFinite(dims.width) and dims.width > 0.5 and dims.width < 5 then
    ctl.own.width = dims.width
  else
    ok = false
  end
  if M.isFinite(dims.front) and dims.front > -1 and dims.front < ctl.own.length + 1 then
    ctl.own.front = dims.front
  else
    ctl.own.front = ctl.own.length / 2
    ok = false
  end
  sizeRace(ctl)
  return ok
end

--- Race mode: a new corridor from the GE side (see pog_lib/race_driver.setCorridor for the format).
-- Only taken while racing, so a corridor from before a mode change can never be driven later.
-- Returns true, or false and a reason.
function M.setCorridor(ctl, flat, meta)
  if ctl.mode ~= "race" then
    return false, "not racing"
  end
  if not RD.setCorridor(ctl.race, flat, meta) then
    return false, "bad corridor"
  end
  return true
end

--- Race mode's driver at a glance: { hasLine, points, plans, gripScale, grip, fault, corridorAge,
-- wheelbase, halfWidth, frontOverhang }.
function M.raceStatus(ctl)
  local st = RD.status(ctl.race)
  local rc = ctl.race.cfg
  st.wheelbase, st.halfWidth, st.frontOverhang = rc.wheelbase, rc.halfWidth, rc.frontOverhang
  return st
end

--- Use a known steering sign (+1/-1 = the raw input that turns left) and skip the probe.
function M.setSteerSign(ctl, inputForLeft)
  if inputForLeft == 1 or inputForLeft == -1 then
    ctl.inputForLeft = inputForLeft
    ctl.probe.state = M.PROBE.known
    return true
  end
  return false
end

--- True when the steering sign is settled (probe done, known, skipped or given up).
function M.steerSignSettled(ctl)
  local s = ctl.probe.state
  return s == M.PROBE.done or s == M.PROBE.known or s == M.PROBE.skipped
    or (s == M.PROBE.inconclusive and ctl.probe.attempts >= ctl.cfg.probeMaxAttempts)
end

local function resetLoops(ctl)
  M.pidReset(ctl.speedPid)
  ctl.preload = true
  ctl.latI = 0
end

--- Switch mode. `cmd` is a command table (see normalizeCommand). Clears an abort.
-- Transitions keep the slewed setpoints and outputs, so nothing steps; entering from a
-- mode where we did not drive restarts the loops from rest. Returns true, or false and
-- a reason (the current mode is kept).
function M.setMode(ctl, cmd)
  local norm, err = M.normalizeCommand(cmd)
  if not norm then
    return false, err
  end
  local prevSpec = M.MODES[ctl.mode]
  local spec = M.MODES[norm.mode]
  local wasFollow = ctl.mode == "follow"
  local wasRace = ctl.mode == "race"
  ctl.cmd = norm
  ctl.mode = norm.mode
  ctl.modeTime = 0
  if wasRace ~= (norm.mode == "race") then
    RD.reset(ctl.race) -- a line belongs to one stint in race mode
  end
  if norm.mode == "race" then
    raceOrders(ctl)
  end
  if (norm.mode == "follow") ~= wasFollow and ctl.sDes ~= nil then
    -- The trail frame differs from the target frame: re-latch the setpoints in the new frame,
    -- keeping the same offset from the car (so the demand does not step).
    ctl.relatch = ctl.lastOffsetS and { s = ctl.lastOffsetS, y = ctl.lastOffsetY }
    ctl.sDes, ctl.yDes = nil, nil
  end
  if norm.mode == "follow" and not wasFollow then
    ctl.trail, ctl.trailArc = M.newTrail(), nil
  end
  ctl.pit = norm.mode == "pit" and { phase = "align", t = 0, hold = 0, result = nil } or nil
  ctl.kturn = norm.mode == "kturn" and KT.new({ ax = norm.ax, ay = norm.ay, ex = norm.ex, ey = norm.ey,
    halfWidth = norm.halfWidth }, ctl.own) or nil
  ctl.aborted, ctl.abortReason, ctl.abortDetail = false, nil, nil
  ctl.staleTime, ctl.overspeedTime, ctl.lateralTime, ctl.stuckTime = 0, 0, 0, 0
  ctl.releasing, ctl.parked = false, false
  ctl.stopHeading = nil
  if not spec.drives then
    ctl.sDes, ctl.yDes = nil, nil
    ctl.relCmd, ctl.leftCmd, ctl.pedal = 0, 0, 0
    resetLoops(ctl)
  else
    if not prevSpec.drives then
      ctl.relCmd, ctl.leftCmd, ctl.pedal = 0, 0, 0
      resetLoops(ctl)
    end
    if not spec.goal then
      ctl.sDes, ctl.yDes = nil, nil -- re-latched at the actual position when a goal mode starts
    end
    ctl.preload = true
  end
  return true
end

--- Pedals for the three-point turn from the gear the car is in (pog_lib/kturn.pedals; the glue reads the gear).
function M.kturnPedals(want, gear, speed)
  return KT.pedals(want, gear, speed)
end

--- Hand-off: brake to a standstill in "stop" (also out of aiTraffic, which may be
-- moving), then go idle with the parking brake on; update() reports `released` when that
-- happens. Already idle: nothing to undo. Returns the mode the controller is now in.
function M.release(ctl)
  if ctl.mode == "idle" then
    return ctl.mode
  end
  M.setMode(ctl, { mode = "stop" })
  ctl.releasing = true
  return ctl.mode
end

--- The car jumped (teleport, vehicle reset): forget everything tied to its old position.
function M.onTeleport(ctl)
  ctl.sDes, ctl.yDes = nil, nil
  ctl.trail, ctl.trailArc = M.newTrail(), nil -- restarts at the new position on the next step
  ctl.stopHeading = nil
  ctl.relCmd = 0
  ctl.lateralTime, ctl.overspeedTime, ctl.stuckTime = 0, 0, 0
  RD.reset(ctl.race)
  resetLoops(ctl)
end

local function abort(ctl, reason, detail)
  ctl.aborted, ctl.abortReason, ctl.abortDetail = true, reason, detail
  ctl.mode = "stop"
  ctl.cmd = { mode = "stop" }
  ctl.sDes, ctl.yDes = nil, nil
  ctl.stopHeading = nil
  ctl.preload = true
end

-- Target as seen from the police: target frame coordinates of the police front bumper,
-- relative heading, speeds along the target heading.
local function targetView(t, p)
  local tfx, tfy = M.unit(t.fx, t.fy)
  local s, y = M.toFrame(p.x, p.y, t.rearX, t.rearY, tfx, tfy)
  return {
    s = s, y = y, length = t.length, width = t.width, yawRate = t.yawRate or 0,
    relHeading = M.wrapAngle(M.heading(p.fx, p.fy) - M.heading(tfx, tfy)),
    heading = M.heading(tfx, tfy),
    targetAlong = t.vx * tfx + t.vy * tfy,
    policeAlong = p.vx * tfx + p.vy * tfy,
  }
end

-- Follow: the police as seen from the target's trail (see TRAIL FRAME). Same fields as
-- targetView; yawRate is the turn rate the trail asks for at our speed, and `curvature` is
-- kept for the steering feed-forward. nil until the trail has a usable segment (the first
-- step of a follow uses the target frame, which agrees with the trail on a straight start).
local function trailView(ctl, t, p, speed)
  local cfg, hint = ctl.cfg, ctl.trailArc
  local proj = M.trailProject(ctl.trail, p.x, p.y, cfg.trailCurvatureSpan,
    hint and hint - cfg.trailWindowBack, hint and hint + cfg.trailWindowAhead)
  if not proj and hint then
    proj = M.trailProject(ctl.trail, p.x, p.y, cfg.trailCurvatureSpan) -- window emptied by trimming
  end
  if not proj then
    return nil
  end
  ctl.trailArc = proj.arc
  -- From one car length back: the rear of the car is still in a curve the front has left.
  local back = ctl.own.length
  local maxK = M.trailMaxCurvature(ctl.trail, proj.arc - back, cfg.trailLookahead + back, cfg.trailCurvatureSpan)
  local tfx, tfy = M.unit(t.fx, t.fy)
  return {
    s = proj.s, y = proj.y, length = t.length, width = t.width,
    yawRate = proj.curvature * speed, curvature = proj.curvature, trail = true,
    curveSpeed = maxK > 1e-4 and math.sqrt(cfg.curveLatAccel / maxK) or nil,
    relHeading = M.wrapAngle(M.heading(p.fx, p.fy) - M.heading(proj.fx, proj.fy)),
    targetAlong = t.vx * tfx + t.vy * tfy,
    policeAlong = p.vx * proj.fx + p.vy * proj.fy,
  }
end

-- Bodies overlap in the target frame (police assumed aligned with the target).
local function bodiesOverlap(cfg, fr, own)
  local longOverlap = math.min(fr.s, fr.length) - math.max(fr.s - own.length, 0)
  local latOverlap = (fr.width + own.width) / 2 - math.abs(fr.y)
  return longOverlap > cfg.contactOverlap and latOverlap > cfg.contactOverlap
end

local function probeUpdate(ctl, speed, yawRateNow, dt)
  local p, cfg = ctl.probe, ctl.cfg
  if p.state == M.PROBE.pending or p.state == M.PROBE.inconclusive then
    if speed < cfg.probeMinSpeed then
      return nil
    end
    p.state, p.t = M.PROBE.plus, 0
    p.sumPlus, p.nPlus, p.sumMinus, p.nMinus = 0, 0, 0, 0
    p.attempts = p.attempts + 1
  end
  p.t = p.t + dt
  -- Skip the first third of each half: steering is rate limited and yaw takes a moment.
  local settle = cfg.probeHalfDuration / 3
  if p.state == M.PROBE.plus then
    if p.t > settle then
      p.sumPlus, p.nPlus = p.sumPlus + yawRateNow, p.nPlus + 1
    end
    if p.t >= cfg.probeHalfDuration then
      p.state, p.t = M.PROBE.minus, 0
    end
    return cfg.probeSteer
  end
  if p.t > settle then
    p.sumMinus, p.nMinus = p.sumMinus + yawRateNow, p.nMinus + 1
  end
  if p.t < cfg.probeHalfDuration then
    return -cfg.probeSteer
  end
  local plus = p.nPlus > 0 and p.sumPlus / p.nPlus or nil
  local minus = p.nMinus > 0 and p.sumMinus / p.nMinus or nil
  local sign, conclusive = M.decideSteerSign(plus, minus, cfg.probeMinYawDiff, ctl.inputForLeft)
  if sign ~= ctl.inputForLeft then
    ctl.leftCmd = -ctl.leftCmd -- keep the physical wheel where it is across the flip
  end
  ctl.inputForLeft = sign
  p.state = conclusive and M.PROBE.done or M.PROBE.inconclusive
  p.yawPlus, p.yawMinus = plus, minus
  return 0
end

-- Turn the rate-limited pedal into BeamNG pedals.
local function pedalsOut(ctl, out, speed)
  local cfg = ctl.cfg
  local throttle, brake = 0, 0
  if ctl.pedal > cfg.brakeDeadband then
    throttle = math.min(ctl.pedal, cfg.throttleMax)
  elseif ctl.pedal < -cfg.brakeDeadband then
    brake = math.min(-ctl.pedal, 1)
  end
  out.throttle, out.brake, out.parkingbrake = M.standstillPedals(cfg, speed, throttle, brake)
end

--- Steering limit (|leftCmd|) at a speed: wide at walking pace, the M0 value at road speed.
function M.steerLimitAt(cfg, speed)
  local lo, hi = cfg.steerLimitLowSpeed, cfg.steerLimitFullSpeed
  local u = hi > lo and M.clamp(((speed or 0) - lo) / (hi - lo), 0, 1) or 1
  return cfg.steerLimitLow + (cfg.steerLimit - cfg.steerLimitLow) * u
end

local function steerOut(ctl, out, leftGoal, dt, speed)
  local cfg = ctl.cfg
  local limit = M.steerLimitAt(cfg, speed)
  leftGoal = M.clamp(leftGoal, -limit, limit)
  ctl.leftCmd = M.slew(ctl.leftCmd, leftGoal, cfg.steerSlewRate, dt)
  out.leftCmd = ctl.leftCmd
  out.steer = ctl.leftCmd * ctl.inputForLeft
end

-- Brake in a straight line (stop mode, stale target, aborts, release).
local function brakeStep(ctl, out, speed, heading, dt)
  local cfg = ctl.cfg
  if ctl.stopHeading == nil then
    ctl.stopHeading = heading
  end
  local wheel = M.headingHoldWheelAngle(cfg, ctl.stopHeading - heading, speed)
  steerOut(ctl, out, speed < cfg.standstillSpeed and 0 or wheel / cfg.maxWheelAngle, dt, speed)
  ctl.pedal = M.slew(ctl.pedal, -cfg.stopBrake, cfg.pedalSlewRate, dt)
  pedalsOut(ctl, out, speed)
  if speed < cfg.standstillSpeed and ctl.mode == "stop" then
    ctl.parked = true
    if ctl.releasing then
      ctl.mode, ctl.cmd, ctl.releasing = "idle", { mode = "idle" }, false
      out.released = true
    end
  end
  return out
end

local function newOut(ctl)
  return {
    drive = false, mode = ctl.mode, steer = 0, leftCmd = ctl.leftCmd, throttle = 0, brake = 0, parkingbrake = 0,
    aborted = ctl.aborted, abortReason = ctl.abortReason, stale = false, probe = ctl.probe.state,
    steerSign = ctl.inputForLeft, parked = ctl.parked,
  }
end

local function finish(ctl, out)
  out.mode = ctl.mode
  out.aborted, out.abortReason = ctl.aborted, ctl.abortReason
  out.probe, out.steerSign, out.parked = ctl.probe.state, ctl.inputForLeft, ctl.parked
  return out
end

-- PIT phases. align: hold the slot beside the rear quarter until it is lined up (pitAlign*), or
-- give up after pitAlignTimeout ("alignTimeout"). contact: push in for pitContactTime; a target that
-- starts rotating ends it early ("spun", the success case), else "pushed". clear: drop back behind.
-- The GE side reads the result from telemetry (pitPhase, pitResult) and decides what comes next.
local function pitStep(ctl, fr, dt, gapErr, latErr)
  local cfg, pit = ctl.cfg, ctl.pit
  pit.t = pit.t + dt
  if pit.phase == "align" then
    local lined = math.abs(gapErr) < cfg.pitAlignTol and math.abs(latErr) < cfg.pitAlignLatTol
      and math.abs(fr.relHeading) < cfg.pitAlignHeading
    pit.hold = lined and pit.hold + dt or 0
    if pit.hold >= cfg.pitAlignHold then
      pit.phase, pit.t, pit.h0 = "contact", 0, fr.heading
    elseif ctl.modeTime > cfg.pitAlignTimeout then
      pit.phase, pit.t, pit.result = "clear", 0, "alignTimeout"
    end
  elseif pit.phase == "contact" then
    -- The pushed car's own turn: the unit's angle to it is large by design in the push, so it does not count.
    local turned = fr.heading and pit.h0 and math.abs(M.wrapAngle(fr.heading - pit.h0)) or 0
    if math.abs(fr.yawRate) > cfg.pitSpinYawRate or turned > cfg.pitSpinHeading then
      pit.phase, pit.t, pit.result = "clear", 0, "spun"
    elseif pit.t >= cfg.pitContactTime then
      pit.phase, pit.t, pit.result = "clear", 0, "pushed"
    end
  end
end

-- Race mode: pog_lib/race_driver drives; this maps its inputs and outputs and turns its faults into
-- aborts. A corridor feed that dried up is reported (out.stale) but is no abort: the driver brakes
-- to a stop at the end of the road it knows, and the GE side decides what comes next.
local function raceStep(ctl, out, inp, speed, heading, dt)
  local p, t = inp.police, inp.target
  local r = RD.update(ctl.race, {
    x = p.x, y = p.y, fx = p.fx, fy = p.fy, vx = p.vx, vy = p.vy, speed = speed, yawRate = p.yawRate or 0,
    grip = inp.grip, wheelSlip = inp.wheelSlip, driveSlip = inp.driveSlip, airborne = inp.airborne,
    target = t and { x = t.rearX, y = t.rearY, vx = t.vx, vy = t.vy, width = t.width } or nil,
    targetAge = inp.targetAge,
  }, dt)
  if r.fault then
    abort(ctl, r.fault, { err = r.lateralError or 0, s = r.s or 0, y = r.lateralError or 0, headingDeg = 0,
      speed = speed, trail = false })
    RD.reset(ctl.race)
    return brakeStep(ctl, out, speed, heading, dt)
  end
  ctl.leftCmd = r.steer
  ctl.pedal = r.throttle > 0 and r.throttle or -r.brake
  out.leftCmd, out.steer = r.steer, r.steer * ctl.inputForLeft
  out.throttle, out.brake, out.parkingbrake = M.standstillPedals(ctl.cfg, speed, r.throttle, r.brake)
  out.filter = "ai"
  out.stale = r.stale == true
  out.raceState = r.state
  out.lateralError, out.speedCmd, out.gap = r.lateralError, r.speedCmd, r.gap
  out.swerve = r.swerve -- 1 = going round the suspect on its left, -1 = on its right, nil = not swerving
  out.grip, out.gripScale, out.remaining = r.grip, r.gripScale, r.remaining
  return out
end

--- One control step.
-- inp = {
--   police = { x, y (front bumper), fx, fy (unit heading), vx, vy, speed, yawRate },
--   target = { rearX, rearY (rear bumper), fx, fy, vx, vy, length, width, yawRate } or nil,
--   targetAge = s since the target pose was measured (stale above cfg.targetTimeout),
--   grip, wheelSlip, driveSlip, airborne = race mode only, all optional (see pog_lib/race_driver),
-- }
-- Returns out = { drive, mode, steer (raw input sign), leftCmd, throttle, brake,
--   parkingbrake, gapError, lateralError, s, y, sDes, yDes, stale, aborted, abortReason,
--   probe, steerSign, parked, released }. When drive is false the glue sends no inputs.
function M.update(ctl, inp, dt)
  local cfg = ctl.cfg
  local out = newOut(ctl)
  if type(dt) ~= "number" or dt ~= dt or dt <= 0 then
    return out
  end
  dt = math.min(dt, MAX_STEP_DT)
  ctl.modeTime = ctl.modeTime + dt
  local spec = M.MODES[ctl.mode]
  if not spec.drives then
    return out
  end
  out.drive = true
  local p = inp.police
  local speed = p.speed or math.sqrt(p.vx * p.vx + p.vy * p.vy)
  local heading = M.heading(p.fx, p.fy)

  -- Safety: sustained overspeed (any driving mode).
  if speed > ((spec.race or spec.fast) and cfg.raceMaxSpeed or cfg.maxSpeed) + cfg.overspeedMargin then
    ctl.overspeedTime = ctl.overspeedTime + dt
    if ctl.overspeedTime > cfg.overspeedHold and not ctl.aborted then
      abort(ctl, "overspeed")
    end
  else
    ctl.overspeedTime = 0
  end

  if ctl.mode == "race" then
    return finish(ctl, raceStep(ctl, out, inp, speed, heading, dt))
  end
  if ctl.mode == "kturn" then
    local v = (p.vx or 0) * p.fx + (p.vy or 0) * p.fy
    local o = KT.step(ctl.kturn, { x = p.x, y = p.y, fx = p.fx, fy = p.fy, v = v }, dt)
    ctl.leftCmd = M.slew(ctl.leftCmd, o.steer, cfg.steerSlewRate, dt)
    out.leftCmd, out.steer = ctl.leftCmd, ctl.leftCmd * ctl.inputForLeft
    out.kturnWant = { dir = o.dir, go = o.go, brake = o.brake } -- pedals: the glue (gears)
    out.throttle, out.brake, out.parkingbrake = 0, o.brake, 0
    out.kturnPhase, out.kturnLegs = o.phase, o.legs
    out.kturnResult = (o.done and "done") or (o.failed and "failed") or nil
    out.kturnWhy = o.why -- identifier: "no_drive", "no_reverse", "legs", "time"
    return finish(ctl, out)
  end

  -- Target freshness.
  local fr
  if M.MODES[ctl.mode].target then
    local age = inp.targetAge
    if inp.target == nil or type(age) ~= "number" or age > cfg.targetTimeout then
      ctl.staleTime = ctl.staleTime + dt
      out.stale = true
      if ctl.staleTime > cfg.targetLostAbort then
        abort(ctl, "targetLost")
      end
    else
      if ctl.staleTime > 0 then
        -- Fresh again: resume from where the car is now, without steps.
        ctl.staleTime = 0
        ctl.sDes, ctl.yDes, ctl.stopHeading = nil, nil, nil
        ctl.preload = true
      end
      fr = targetView(inp.target, p)
      if bodiesOverlap(cfg, fr, ctl.own) and not (M.MODES[ctl.mode].contactOk or ctl.cmd.box) then
        abort(ctl, "contact")
      end
      if ctl.mode == "follow" then
        local t = inp.target
        if ctl.trail.n == 0 then
          ctl.trailArc = nil
          if fr.s < 0 or math.abs(fr.y) > TRAIL_SEED_SIDE_M then
            -- Behind the target (or well off to its side): start the trail at the police car, so the first leg drives
            -- straight to where the target is and the car starts on its own path (in game a
            -- car placed behind a target that had since turned started 20 m off the trail).
            M.trailSeed(ctl.trail, p.x, p.y, p.fx, p.fy, t.rearX, t.rearY, t.fx, t.fy, cfg.trailSpacing)
          else
            -- Alongside or ahead: start with a short leg along the target's heading; the
            -- setpoints route the car back around the target onto the trail.
            local hx, hy = M.unit(t.fx, t.fy)
            M.trailPush(ctl.trail, t.rearX - hx * cfg.trailSpacing, t.rearY - hy * cfg.trailSpacing,
              cfg.trailSpacing, cfg.trailLength)
          end
        end
        M.trailPush(ctl.trail, t.rearX, t.rearY, cfg.trailSpacing, cfg.trailLength)
        fr = trailView(ctl, t, p, speed) or fr
      end
    end
  end

  if ctl.mode == "stop" or out.stale or fr == nil then
    return finish(ctl, brakeStep(ctl, out, speed, heading, dt))
  end
  ctl.stopHeading = nil
  spec = M.MODES[ctl.mode]

  -- Position goal and slewed, routed setpoints.
  local sGoal, yGoal
  local sDesRate = 0
  if spec.goal then
    if ctl.pit then
      local s0, y0 = spec.goal(ctl, fr)
      pitStep(ctl, fr, dt, s0 - fr.s, y0 - fr.y)
      out.pitPhase, out.pitResult = ctl.pit.phase, ctl.pit.result
    end
    sGoal, yGoal = spec.goal(ctl, fr)
    if ctl.sDes == nil then
      local off = ctl.relatch or { s = 0, y = 0 }
      ctl.sDes, ctl.yDes = fr.s + off.s, fr.y + off.y
      ctl.relatch = nil
    end
    local sPrev = ctl.sDes
    if ctl.pit and ctl.pit.phase == "contact" then
      -- The push goes into the target on purpose: no routing around it, a steady lateral ramp.
      ctl.sDes = M.slew(ctl.sDes, sGoal, cfg.longitudinalSlewRate, dt)
      ctl.yDes = M.slew(ctl.yDes, yGoal, cfg.pitPushRate, dt)
    else
      ctl.sDes, ctl.yDes = M.pathSetpoints(cfg, ctl.sDes, ctl.yDes, sGoal, yGoal, fr, ctl.own, dt,
        spec.squeeze and ctl.cmd.side or nil)
    end
    sDesRate = (ctl.sDes - sPrev) / dt
    ctl.lastOffsetS, ctl.lastOffsetY = ctl.sDes - fr.s, ctl.yDes - fr.y
    out.gapError, out.lateralError = sGoal - fr.s, yGoal - fr.y
    out.sDes, out.yDes = ctl.sDes, ctl.yDes
  end
  out.s, out.y = fr.s, fr.y

  -- Longitudinal: gap -> relative speed (slewed) -> speed demand -> pedal.
  local relGoal = 0
  if spec.goal then
    -- `closing` (command): a gentler approach than the default, for pulling up to a car that stands still.
    local fastest = ctl.pit and cfg.pitClosingSpeed or cfg.maxClosingSpeed
    local closing = math.min(ctl.cmd.closing or fastest, fastest)
    relGoal = M.clamp(cfg.gapKp * (ctl.sDes - fr.s) + sDesRate, -cfg.maxClosingSpeed, closing)
    if ctl.pit and ctl.pit.phase == "contact" then
      -- Hold the slot at the rear quarter: speed with the pushed car (it slows as it turns), never past it.
      relGoal = M.clamp(cfg.gapKp * (sGoal - fr.s), -cfg.pitHoldRel, cfg.pitHoldRel) + cfg.pitPushCreep
    end
  end
  ctl.relCmd = M.slew(ctl.relCmd, relGoal, cfg.relSpeedSlewRate, dt)
  local top = spec.fast and cfg.raceMaxSpeed or cfg.maxSpeed
  local cap = math.min(ctl.cmd.speedCap or top, top)
  if fr.curveSpeed then
    cap = math.min(cap, fr.curveSpeed) -- slow down for the trail's curves ahead
  end
  local vCmd = M.clamp(fr.targetAlong + ctl.relCmd, 0, cap)
  local pushing = ctl.pit ~= nil and ctl.pit.phase == "contact"
  if spec.squeeze and ctl.cmd.squeeze then
    -- Squeeze: never faster than the target minus boxSqueezeSpeed, so it closes up behind us and has to brake.
    vCmd = math.max(0, math.min(vCmd, fr.targetAlong - cfg.boxSqueezeSpeed))
  end
  local speedErr = vCmd - fr.policeAlong
  -- The speed along the target's heading (or trail) is below the true speed whenever the car
  -- points across it, so a cap compared with it alone lets the car speed up in a curve.
  speedErr = math.min(speedErr, cap - speed)
  if ctl.preload then
    M.pidPreload(ctl.speedPid, ctl.pedal, speedErr)
    ctl.preload = false
  end
  local pedalGoal = M.pidStep(ctl.speedPid, speedErr, dt)
  ctl.pedal = M.slew(ctl.pedal, pedalGoal, cfg.pedalSlewRate, dt)
  if pushing then ctl.pedal = math.max(ctl.pedal, -cfg.pitMaxBrake) end -- committed: never a hard stop in the push
  pedalsOut(ctl, out, speed)
  out.speedCmd = vCmd

  -- Safety: pushing against something (first in-game run: a car kept flooring it behind a
  -- barrier). Stop and report; the GE side decides what to do with a stuck unit.
  if vCmd >= cfg.stuckSpeedCmd and speed < cfg.stuckSpeed and ctl.pedal >= cfg.stuckThrottle then
    ctl.stuckTime = ctl.stuckTime + dt
    if ctl.stuckTime > cfg.stuckHold then
      abort(ctl, "stuck", { err = 0, s = fr.s, y = fr.y, headingDeg = math.deg(fr.relHeading),
        speed = speed, trail = fr.trail == true })
      return finish(ctl, brakeStep(ctl, out, speed, heading, dt))
    end
  else
    ctl.stuckTime = 0
  end

  -- Steering sign probe: until it has run the wheel is held straight, then it wiggles
  -- once (+probe, -probe). The lateral setpoint follows the car meanwhile, so no error
  -- builds up and control resumes smoothly.
  if not M.steerSignSettled(ctl) then
    local raw = probeUpdate(ctl, speed, p.yawRate or 0, dt)
    if ctl.yDes ~= nil then
      ctl.yDes = fr.y
    end
    if raw ~= nil then
      steerOut(ctl, out, raw * ctl.inputForLeft, dt)
      return finish(ctl, out)
    end
    if not M.steerSignSettled(ctl) then
      steerOut(ctl, out, 0, dt)
      return finish(ctl, out)
    end
  end

  -- Lateral.
  local wheel
  if spec.goal then
    local eY = ctl.yDes - fr.y
    if math.abs(eY) < cfg.lateralIBand then
      ctl.latI = ctl.latI + eY * dt
      if cfg.lateralKi > 0 then
        local maxI = cfg.lateralILimit / cfg.lateralKi
        ctl.latI = M.clamp(ctl.latI, -maxI, maxI)
      end
    end
    -- Our rear axle sits at the same fraction of our length as the target's (estimate).
    local lf = (1 - cfg.rearAxleFraction) * ctl.own.length
    local ff
    if fr.trail then
      -- On a curve of curvature k, a car whose front bumper and rear axle both sit on the
      -- trail points asin(lf * k / 2) behind the trail's heading at the front bumper.
      ff = -math.asin(M.clamp(lf * fr.curvature / 2, -1, 1))
    else
      ff = M.curveHeading(fr.yawRate, fr.s, lf, cfg.rearAxleFraction * fr.length, speed, cfg.minSteerSpeed)
    end
    local slowShare = (not fr.trail and fr.targetAlong)
      and 1 - math.max(0, fr.targetAlong) / cfg.blockSlowSpeed or 0
    wheel = M.lateralWheelAngle(cfg, eY, fr.relHeading, speed, fr.yawRate, ff, slowShare) + cfg.lateralKi * ctl.latI
    if pushing then
      -- The push: nose turned into the rear quarter and held there, so the car's drive shoves the quarter
      -- sideways (the tyres alone cannot push another car round; the body angled into it can).
      wheel = M.pitPushWheel(cfg, ctl.cmd.side or DEFAULT_SIDE, ctl.pit.t, fr.relHeading, speed, fr.yawRate)
    end
    -- Safety: lost the lateral position against the slewed setpoint (not during a PIT push or break-off,
    -- where the target pushes back by design).
    local pitBusy = ctl.pit and ctl.pit.phase ~= "align"
    if math.abs(eY) > cfg.lateralAbort and not pitBusy then
      ctl.lateralTime = ctl.lateralTime + dt
      if ctl.lateralTime > cfg.lateralAbortHold then
        abort(ctl, "lateral", { err = eY, s = fr.s, y = fr.y, headingDeg = math.deg(fr.relHeading),
          speed = speed, trail = fr.trail == true })
        return finish(ctl, brakeStep(ctl, out, speed, heading, dt))
      end
    else
      ctl.lateralTime = 0
    end
  else
    -- matchSpeed: hold the target's heading (plus its yaw rate), keeping our lane as
    -- long as the target keeps its own.
    wheel = M.lateralWheelAngle(cfg, 0, fr.relHeading, speed, fr.yawRate)
  end
  steerOut(ctl, out, wheel / cfg.maxWheelAngle, dt, speed)
  return finish(ctl, out)
end

return M

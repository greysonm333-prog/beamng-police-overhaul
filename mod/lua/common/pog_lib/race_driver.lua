-- pog_lib/race_driver: drives a car along the racing line through a corridor. Pure math (no engine
-- calls): runs in the vehicle VM behind pog/driver.lua, and in tests on a simulated car.
--
-- The GE side sends a corridor a few times a second: the road ahead as centre points with the room on
-- each side (a route to the suspect and on along the road they will probably take), plus the cars to
-- keep clear of. This module plans the line and its speeds through that corridor (pog_lib/raceline)
-- and then, every frame, steers and works the pedals to drive it on the limit of the tyres:
--
--   local RD = require("pog_lib/race_driver")
--   local d = RD.new({ wheelbase = 2.9 })                    -- overrides of RD.DEFAULTS
--   RD.command(d, { gap = 8, aggression = 0.75, speedCap = 60 })
--   RD.setCorridor(d, flat, { obstacles = { ... }, vEnd = 0 })   -- flat = { x, y, z, wl, wr, cap, ... }
--   local out = RD.update(d, inp, dt)                        -- every frame
--
--   inp = { x, y (front bumper), fx, fy (unit heading), vx, vy (velocity), speed, yawRate (+ left),
--           grip (tyre-road friction the car reports, optional), wheelSlip (m/s, average over the wheels,
--           optional), driveSlip (m/s, driven wheels, optional), airborne (optional),
--           target = { x, y (suspect's rear bumper), vx, vy } (optional), targetAge (s) }
--   out = { state = "wait" | "drive" | "hold", steer (+1 = full left), throttle, brake, fault, stale, ... }
--
-- Conventions: metres, seconds, radians; + = left for offsets, curvature, yaw rate and steering.
--
-- Steering: the line's curvature a moment ahead fed forward (the wheel angle a car needs for that arc),
-- plus feedback on the "lookahead error" (lateral error + lookahead distance x heading error), with the
-- gain and the lookahead scheduled over speed so the closed loop has the same natural frequency and
-- damping at any speed. Pedals: the line's speed envelope with its planned braking fed forward, a gap
-- to the suspect that grows with speed, the friction circle on the way out of corners, ABS and traction
-- control from wheel slip. Grip: what the car reports (or a default), times a share set by the
-- commanded aggression, times a scale the driver learns by itself: when the car slides, runs wide or
-- its wheels slip under braking, what it manages at that moment is the grip there is.

local RL = require("pog_lib/raceline")
local RB = require("pog_lib/rubber_band")

local M = {}

M.DEFAULTS = {
  -- the car
  wheelbase = 2.9,              -- m
  maxWheelAngle = 0.55,         -- rad of road wheel at steer = 1 (estimate, as pog_driver_control)
  frontOverhang = 0.95,         -- m from the front bumper back to the front axle (the point that tracks the line)
  courseMinSpeed = 3.0,         -- m/s below which the car's heading stands in for its course
  rearSlip = 0.08,              -- rad the body points into a corner per g of lateral acceleration (rear tyres)
  halfWidth = 0.95,             -- m
  understeer = 0.02,            -- rad of extra wheel angle per g of lateral acceleration (typical road car)

  -- the line
  stationSpacing = 4.0,         -- m between line points
  maxStations = 100,            -- 400 m of line at most
  edgeMargin = 0.45,            -- m kept between the car's side and the corridor's edge
  obstacleClearance = 0.8,      -- m beside a car it passes
  obstacleFollowGap = 8.0,      -- m behind a car it cannot pass
  maxObstacles = 8,
  commitTime = 0.4,             -- s of line ahead of the car that a new plan leaves untouched
  reanchorFrom = 0.6,           -- m off the line from which a new plan starts to move towards the car ...
  reanchorFull = 1.5,           -- ... and at which it starts at the car
  stopMargin = 2.0,             -- m: the front bumper stops this far short of where the line's speed reaches zero

  -- grip
  defaultGrip = 0.80,           -- friction assumed when the car does not report one
  gripReadShare = 0.95,         -- share of a reported friction that is believed
  gripMin = 0.2, gripMax = 1.3, -- plausible range of a reported friction
  gripSmoothing = 0.5,          -- s, low-pass on the reported friction
  utilBase = 0.55,              -- share of the grip used at aggression 0 ...
  utilSpan = 0.40,              -- ... plus this much at aggression 1
  -- Catch-up (Greyson 2026-12-11: "a catch-up mode that drives at 100% when a cop is far behind"): the chase
  -- sets it for a unit far behind; it then plans on all of the grip it believes in and brakes as late.
  catchUpUtil = 1.0,
  catchUpBrakeShare = 1.0,
  defaultAggression = 0.75,
  brakeShare = 0.9,             -- planned straight-line braking as a share of the planned cornering grip
  gripScaleMin = 0.5,           -- the learned scale never goes below this
  wideLearnShare = 0.7,         -- running wide teaches only when the car used this share of its planned grip
                                -- (wide at a gentle pace is the line, not the tyres)
  wideError = 0.6,              -- m outside the line in a corner that counts as running wide
  wideCurvature = 0.004,        -- 1/m: only corners tighter than this teach anything
  slideAngle = 0.14,            -- rad of body slip that counts as sliding
  absSlipping = 0.7,            -- ABS factor (see wheelSlip below) under which the brakes are at the limit
  gripLearnRate = 1.5,          -- scale lost per s at most, towards what the car manages at the limit
  gripRecoverRate = 0.02,       -- scale won back per s without a sign of the limit (up to 1)
  minLearnSpeed = 6.0,          -- m/s: nothing is learned below this

  -- steering
  steerFrequency = 4.0,         -- rad/s, natural frequency of the lateral loop
  steerDamping = 0.9,           -- damping ratio of the lateral loop
  trimRate = 1.5,               -- 1/s: integral action on the lateral error (as a share of the steering gain)
  trimMax = 0.08,               -- rad of wheel angle the trim may add
  trimCurvature = 0.002,        -- 1/m: a line straighter than this is a straight
  trimFade = 0.5,               -- s over which the trim fades on a straight
  trimFlipFade = 0.15,          -- s over which it fades when the road turns the other way
  trimSmall = 0.002,            -- rad: a trim below this is gone
  yawDamping = 0.5,             -- share of the wheel angle that would cancel a yaw rate error outright
  minSteerSpeed = 4.0,          -- m/s, floor of the speed used in the gain schedule
  maxSteerGain = 0.6,           -- rad of wheel per m of lookahead error at most
  steerPreview = 0.15,          -- s the curvature feed-forward looks ahead (actuator lag)
  steerRate = 5.0,              -- steer units per s
  steerGripFactor = 1.5,        -- the wheel is never turned further than this multiple of the grip limit's angle
  steerLimitSlack = 0.04,       -- rad added to that limit

  -- speed and pedals
  maxSpeed = 80.0,              -- m/s, hard cap (GE setting drivers.raceMaxSpeed)
  speedGain = 1.2,              -- (m/s^2) per (m/s) of speed error
  accelFull = 2.5,              -- m/s^2 of demand at which the throttle is fully open
  brakeFullDecel = 10.0,        -- m/s^2 of demand at which the brake is fully pressed
  brakeBand = 1.0,              -- m/s below the envelope from which the planned braking starts to be applied
  coastBand = 0.5,              -- m/s^2 of deceleration demand met by lifting off alone
  pedalRate = 8.0,              -- pedal units per s
  brakeRate = 12.0,             -- pedal units per s towards the brakes
  speedPreviewMin = 3.0,        -- m, and ...
  speedPreviewTime = 0.3,       -- ... s ahead over which the planned braking is read off the envelope
  powerPerMass = 150.0,         -- W/kg, to judge how hard full throttle pushes at a speed
  driveAccelMax = 6.0,          -- m/s^2 at full throttle at low speed
  -- Traction control leaves alone the wheel slip a tyre needs to drive at all. (With the game AI's
  -- formula from the first m/s of slip, the simulated car never got past 93% throttle on a straight
  -- and lost 2 m/s to the same car with the pedal on the floor. [unverified in game: the size of
  -- wheels[i].lastSlip under full throttle])
  tcFreeSlip = 1.0,             -- m/s of driven-wheel slip that is free, or ...
  tcFreeShare = 0.08,           -- ... this share of the speed, whichever is more ...
  tcFreeGrip = 0.9,             -- ... on a road with this grip or more (less below it, by the square)
  gapAccelMax = 8.0,            -- m/s^2: the most of the suspect's speeding up that is fed forward
  gapAccelTau = 0.15,           -- s, low-pass on that estimate
  gapAccelOnLine = 1.0,         -- m: the unit must be this close to its line for it
  drivenLoadShare = 0.4,        -- share of the car's weight on the driven wheels (limits throttle in corners)
  minCornerThrottle = 0.1,
  cornerThrottleFrom = 0.25,    -- share of the grip used sideways from which the throttle is limited ...
  cornerThrottleFull = 0.6,     -- ... and at which the limit applies in full
  slideThrottleBand = 0.15,     -- rad of body slip beyond slideAngle over which the throttle goes to zero
  slideBrakeMin = 0.4,          -- brake pedal still allowed in a full slide
  brakeCornerShare = 0.85,      -- share of the grip kept for turning when the line turns (rest: brakes)
  brakeFloor = 0.5,             -- share of the grip the brakes may always use
  brakeCircleShare = 0.85,      -- share of the grip that braking for the suspect and turning may use together
  brakeCircleFrom = 0.2,        -- ... from this share of the grip being needed for turning
  offLineCoast = 1.5,           -- m off the line beyond which the car does not accelerate
  holdBrake = 0.5,              -- brake while waiting or holding at the end of the line
  standstill = 0.4,             -- m/s

  -- gap to the suspect
  defaultGap = 8.0,             -- m at standstill between front bumper and the suspect's rear bumper
  -- How boldly it closes on the suspect goes with the commanded aggression (in-game run 2026-12-09: "when I
  -- slowed down the cop slowed down as well, way too quick; it should keep its speed until it gets to me").
  gapHeadway = 0.35,            -- s of own speed added to the gap at aggression 0 ...
  gapHeadwayHot = 0.12,         -- ... and at aggression 1
  gapCloseShare = 0.4,          -- share of the planned braking used to close a gap at aggression 0 ...
  gapCloseShareHot = 0.9,       -- ... and at aggression 1 (it brakes late, right behind the suspect)
  gapBackoff = 0.8,             -- (m/s) per m inside the gap
  gapDecelTau = 0.15,           -- s: low-pass on the suspect's measured braking
  gapDecelMin = 1.0,            -- m/s2: braking harder than this, the suspect is slowing down on purpose
  gapDecelMax = 12.0,           -- m/s2: no car brakes harder (a jump in the measured position is not braking)
  gapStopMargin = 3.0,          -- m kept in the emergency braking calculation
  gapReactS = 0.15,             -- s of own speed taken off the room when the suspect brakes (the estimate and
                                -- the brakes lag by about this much)
  gapSideLimit = 6.0,           -- m: a suspect further than this from the line is not being followed
  -- Swerve: a brake check that braking alone cannot answer ("a bit farther so it can swerve if i brake
  -- check", Greyson 2026-12-10). With room beside the suspect it goes round it instead of into it.
  swerveNeedShare = 1.0,        -- share of the full braking: needing more than this to keep its distance, it swerves
  swerveMinSpeed = 6.0,         -- m/s: slower than this it only brakes
  swerveClearance = 0.8,        -- m between the two cars' sides as it goes round
  swerveWideMax = 2.5,          -- m further over than that it may stay when it is there already
  swerveClear = 0.2,            -- m between the sides from which it counts as past the suspect's corner
  swerveRate = 8.0,             -- m/s: how fast the place it steers for moves over, at most, ...
  swerveSideShare = 0.75,       -- ... with this share of the grip as its sideways acceleration
  swerveReturnRate = 2.0,       -- m/s: ... and back into line afterwards
  swerveLatShare = 0.8,         -- share of the grip kept for steering until it is clear (the brakes get the rest)
  swerveHold = 1.0,             -- s after the suspect has stopped braking before it gets back in line
  swerveDirSpeed = 2.0,         -- m/s: above this the suspect's direction of travel is read from its velocity
  swerveAlign = 0.94,           -- cos of 20 degrees: the suspect must be travelling along the line this closely.
                                -- (Slowing to turn off or round a hairpin is no brake check, and "beside it"
                                -- means nothing across a direction the unit is not driving in.)
  swerveDropBack = 2.0,         -- m/s slower than a suspect that drives on, until it is behind it again
  swerveLookS = { 0, 0.75, 1.5 }, -- s of its speed ahead of the suspect where the room is measured
  swerveBehindM = 6.0,          -- m behind the suspect's rear bumper ...
  swerveAheadS = 2.0,           -- ... to this many s of its speed ahead of it: a car there blocks that side
  targetWidth = 1.9,            -- m, when the target does not say
  targetTimeout = 0.5,          -- s: an older target position is not used
  targetHold = 1.0,             -- s without a target (when a gap is commanded) before the car stops

  -- safety
  staleAfter = 1.5,             -- s without a new corridor
  stuckSpeedCmd = 3.0,          -- m/s wanted ...
  stuckSpeed = 1.0,             -- ... while slower than this ...
  stuckThrottle = 0.3,          -- ... on at least this much throttle ...
  stuckHold = 3.0,              -- ... for this long: stuck
  offLineError = 8.0,           -- m from the line ...
  offLineHold = 1.5,            -- ... for this long (or no line possible for this long): off the line
  offCorridor = 12.0,           -- m outside the corridor's edge from which no line is planned
}

local MAX_STEP_DT = 0.1         -- s, a longer frame is integrated as this long
local ACCEL_FILTER_S = 0.15     -- s, low-pass of the measured acceleration
local REENVELOPE_SHARE = 0.04   -- recompute the speeds when the usable grip changed by this share

local sqrt, abs, min, max, atan, sin, floor = math.sqrt, math.abs, math.min, math.max, math.atan, math.sin, math.floor

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

local function finite(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function slew(current, goal, rate, dt)
  local step = rate * dt
  return current + clamp(goal - current, -step, step)
end

--- A driver. `overrides` replaces keys of M.DEFAULTS (wrong types are ignored).
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == type(M.DEFAULTS[k]) and (type(v) ~= "number" or finite(v)) then
      cfg[k] = v
    end
  end
  local d = { cfg = cfg, cmd = {} }
  M.reset(d)
  return d
end

--- Forget the line and everything learned on it (mode change, teleport). Keeps the command.
function M.reset(d)
  d.pending, d.meta = nil, nil      -- corridor waiting to be planned
  d.st, d.line, d.hint = nil, nil, nil
  d.corridorAge = math.huge
  d.steer, d.pedal = 0, 0
  d.grip = nil                      -- smoothed reported friction
  -- d.gripScale is the car's: kept across stints (PIT, turn-rounds, game AI spells) once learned
  d.gripScale = d.gripScale or 1.0
  d.trim, d.trimSide = 0, 0         -- integral steering trim (rad of wheel) and the corner it belongs to
  d.envALat = nil
  d.accel, d.lastSpeed = 0, nil
  d.stuckTime, d.offTime, d.noTargetTime = 0, 0, 0
  d.swerve, d.swerveO, d.swerveV, d.corridor = nil, nil, 0, nil
  d.tDirX, d.tDirY = nil, nil
  d.fault = nil
  d.plans = 0
end

--- The chase command: { gap (m, nil = default), pass (true: ignore the suspect's gap), speedCap (m/s),
-- aggression (0..1) }. Unknown or invalid fields are dropped.
function M.command(d, cmd)
  cmd = type(cmd) == "table" and cmd or {}
  d.cmd = {
    gap = finite(cmd.gap) and cmd.gap > 0 and cmd.gap or nil,
    pass = cmd.pass == true,
    speedCap = finite(cmd.speedCap) and cmd.speedCap > 0 and cmd.speedCap or nil,
    aggression = finite(cmd.aggression) and clamp(cmd.aggression, 0, 1) or nil,
    catchUp = cmd.catchUp == true,
  }
  d.envALat = nil -- speeds depend on the cap and the aggression
end

--- A new corridor from the GE side. flat = { x, y, z, wl, wr, cap, ... } (6 numbers per point, cap <= 0 =
-- none). meta = { obstacles = { { x, y, vx, vy, length, width }, ... }, vEnd = speed allowed at the
-- corridor's end (default 0: what lies beyond is unknown), boost = rubber-band help 0..1 (pog_lib/rubber_band:
-- the car is pushed down into the road, so it plans on that much more grip) }. Returns true when it was accepted.
function M.setCorridor(d, flat, meta)
  if type(flat) ~= "table" or #flat < 12 or #flat % 6 ~= 0 then
    return false
  end
  for i = 1, #flat do
    if not finite(flat[i]) then return false end
  end
  local C = RL.corridorFromFlat(flat)
  if not C then
    return false
  end
  meta = type(meta) == "table" and meta or {}
  local obstacles = {}
  if type(meta.obstacles) == "table" then
    for _, ob in ipairs(meta.obstacles) do
      if #obstacles >= d.cfg.maxObstacles then break end
      if type(ob) == "table" and finite(ob.x) and finite(ob.y) then
        obstacles[#obstacles + 1] = { x = ob.x, y = ob.y, vx = finite(ob.vx) and ob.vx or 0,
          vy = finite(ob.vy) and ob.vy or 0, length = finite(ob.length) and ob.length or 4.6,
          width = finite(ob.width) and ob.width or 1.9 }
      end
    end
  end
  d.pending = C
  d.meta = { obstacles = obstacles, vEnd = finite(meta.vEnd) and max(0, meta.vEnd) or 0,
    boost = finite(meta.boost) and min(1, max(0, meta.boost)) or 0 }
  d.corridorAge = 0
  return true
end

-- Usable accelerations (m/s^2) right now: cornering, braking, and the tyres' real limit.
local function limits(d)
  local cfg = d.cfg
  local mu = d.grip or cfg.defaultGrip
  local util = cfg.utilBase + cfg.utilSpan * (d.cmd.aggression or cfg.defaultAggression)
  if d.cmd.catchUp then util = math.max(util, cfg.catchUpUtil) end
  local full = mu * RL.G * d.gripScale * RB.gripGain(d.meta and d.meta.boost)
  local aLat = util * full
  return aLat, (d.cmd.catchUp and cfg.catchUpBrakeShare or cfg.brakeShare) * aLat, full
end

local function envelope(d)
  local aLat, aBrake = limits(d)
  RL.envelope(d.line, { aLat = aLat, aBrake = aBrake, vEnd = d.vEnd or 0,
    vMax = min(d.cmd.speedCap or d.cfg.maxSpeed, d.cfg.maxSpeed) })
  d.envALat = aLat
end

-- Put the obstacles into station coordinates and let the planner route around them or slow for them.
local function avoidObstacles(d, st, speed)
  local cfg = d.cfg
  local car = { v = speed, halfWidth = cfg.halfWidth, front = cfg.frontOverhang }
  local opts = { clearance = cfg.obstacleClearance, followGap = cfg.obstacleFollowGap }
  for _, ob in ipairs(d.meta.obstacles) do
    local best, bestD2
    for i = 1, st.n do
      local d2 = (ob.x - st.x[i]) ^ 2 + (ob.y - st.y[i]) ^ 2
      if not bestD2 or d2 < bestD2 then best, bestD2 = i, d2 end
    end
    local dx, dy = ob.x - st.x[best], ob.y - st.y[best]
    local along, side = dx * st.tx[best] + dy * st.ty[best], dx * st.nx[best] + dy * st.ny[best]
    local reach = max(st.hi[best], -st.lo[best]) + cfg.halfWidth + ob.width / 2 + cfg.obstacleClearance
    local beyondEnd = (best == st.n and along > ob.length) or (best == 1 and along < -ob.length)
    if abs(side) < reach and not beyondEnd then
      RL.avoid(st, { s = (best - 1) * st.ds + along, o = side, u = ob.vx * st.tx[best] + ob.vy * st.ty[best],
        length = ob.length, width = ob.width }, car, opts)
    end
  end
end

-- Vertex headings of a line (unit vectors), so the heading error does not step from segment to segment.
local function headings(line)
  local hx, hy = {}, {}
  local n = line.n
  for i = 1, n do
    local a, b = max(1, i - 1), min(n, i + 1)
    local ex, ey = line.x[b] - line.x[a], line.y[b] - line.y[a]
    local len = sqrt(ex * ex + ey * ey)
    hx[i], hy[i] = len > 1e-6 and ex / len or 1, len > 1e-6 and ey / len or 0
  end
  line.hx, line.hy = hx, hy
end

-- Plan the line through the pending corridor from where the car is. Returns true when a line exists.
--
-- Every plan is made from scratch through the whole corridor (the best line through a corner depends on
-- the corner after it). What ties it to the line driven so far is its start: close to the old line the
-- new one begins on it and keeps the stretch the car covers before the next plan (it is already
-- steering for that, and a line that jumped to the car twice a second would make the steering twitch);
-- well off the old line, or without one, it begins where the car really is.
local function plan(d, ax, ay, cx, cy, speed)
  local cfg = d.cfg
  local C = d.pending
  d.pending, d.corridor = nil, C
  local shrink = cfg.halfWidth + cfg.edgeMargin
  local ds = cfg.stationSpacing
  local s0, off, seg = RL.locate(C, ax, ay)
  local room = off >= 0 and C.wl[seg] or C.wr[seg]
  if abs(off) > room + cfg.offCorridor then
    return false
  end
  local old, shift, commit, hint = nil, 0, 0, d.hint
  if d.line then
    local pr = RL.project(d.line, ax, ay, hint, 12)
    if pr and not pr.past and abs(pr.y) < cfg.offLineError then
      local anchor = clamp((abs(pr.y) - cfg.reanchorFrom) / (cfg.reanchorFull - cfg.reanchorFrom), 0, 1)
      old, shift = d.line, pr.y * anchor
      if anchor == 0 then
        commit = floor(speed * cfg.commitTime / ds + 0.5)
      end
    end
  end
  -- The line starts one station behind the car, so that the car sits at a point with a line on both
  -- sides of it (the curvature at a line's very first point is only a copy of the next one).
  local behind = s0 >= ds and 1 or 0
  local st = RL.plan(C, s0 - behind * ds, { ds = ds, maxN = cfg.maxStations, shrink = shrink,
    prepare = function(stations, round)
      avoidObstacles(d, stations, speed)
      if not old then
        if round > 0 then return 0, 0 end
        -- From the car: where it is against its station, and where it is going.
        local k = 1 + behind
        local tx, ty, nx, ny = stations.tx[k], stations.ty[k], stations.nx[k], stations.ny[k]
        local o = (ax - stations.x[k]) * nx + (ay - stations.y[k]) * ny
        local slope = clamp((cx * nx + cy * ny) / max(0.2, cx * tx + cy * ty), -0.5, 0.5)
        return o + slope * (1 - k) * stations.ds, o + slope * (2 - k) * stations.ds
      end
      -- From the old line: every station up to the committed stretch sits where the old line is.
      local start, h = {}, hint
      for k = 1, min(stations.n - 3, 2 + behind + commit) do
        local pr = RL.project(old, stations.x[k], stations.y[k], h, 12)
        if not pr or pr.past then break end
        h = pr.i
        local o = shift - (pr.y * (pr.tx * stations.tx[k] + pr.ty * stations.ty[k]))
        if k <= 2 then
          start[k] = o
        else
          stations.lo[k], stations.hi[k] = o, o
        end
      end
      return start[1] or 0, start[2] or start[1] or 0
    end })
  if not st then
    return false
  end
  d.plans = d.plans + 1
  d.st, d.line, d.hint = st, RL.line(st), 1
  headings(d.line)
  d.vEnd = d.meta.vEnd
  envelope(d)
  return true
end

local function output(d, state, steer, throttle, brake)
  return { state = state, steer = steer, throttle = throttle, brake = brake, fault = d.fault,
    stale = d.corridorAge > d.cfg.staleAfter, gripScale = d.gripScale, grip = d.grip, trim = d.trim }
end

-- No line: brake in a straight line.
local function waitStep(d, dt)
  d.steer = slew(d.steer, 0, d.cfg.steerRate, dt)
  d.pedal = slew(d.pedal, -d.cfg.holdBrake, d.cfg.brakeRate, dt)
  return output(d, "wait", d.steer, 0, max(0, -d.pedal))
end

local function wrap(a)
  while a > math.pi do a = a - 2 * math.pi end
  while a < -math.pi do a = a + 2 * math.pi end
  return a
end

-- Which side a swerve round the suspect can take: 1 = left, -1 = right, nil = neither.
--   tx, ty = the suspect's rear bumper, dx, dy = the line's direction there, keep = m between the two
--   cars' centre lines as it goes round, own = the unit's offset from the suspect's centre line (+ left)
-- A side needs room inside the corridor at the suspect and for the next 1.5 s of driving, and no other car
-- in that lane from a little behind the suspect to 2 s ahead of it. With both sides open: the side the unit
-- is already on, else the one with more room, else the right (the roadside, in right-hand traffic).
local function swerveSide(d, tx, ty, dx, dy, speed, keep, own)
  local cfg, C = d.cfg, d.corridor
  if not C then return nil end
  local room = { [1] = math.huge, [-1] = math.huge }
  for _, look in ipairs(cfg.swerveLookS) do
    local _, off, seg = RL.locate(C, tx + dx * speed * look, ty + dy * speed * look)
    local edge = cfg.halfWidth + cfg.edgeMargin
    room[1] = min(room[1], C.wl[seg] - edge - (off + keep))
    room[-1] = min(room[-1], C.wr[seg] - edge - (keep - off))
  end
  for _, ob in ipairs(d.meta and d.meta.obstacles or {}) do
    local rx, ry = ob.x - tx, ob.y - ty
    local along, side = rx * dx + ry * dy, ry * dx - rx * dy
    if along > -cfg.swerveBehindM - ob.length and along < speed * cfg.swerveAheadS + ob.length then
      for _, sgn in ipairs({ 1, -1 }) do
        if abs(side - sgn * keep) < cfg.halfWidth + ob.width / 2 + cfg.swerveClearance then
          room[sgn] = -1
        end
      end
    end
  end
  local left, right = room[1] >= 0, room[-1] >= 0
  if left and right then
    if abs(own) > 0.3 then return own > 0 and 1 or -1 end
    return room[1] > room[-1] + 0.5 and 1 or -1
  end
  return left and 1 or (right and -1 or nil)
end

--- One control step (see the header for inp and out). Extra fields in out for telemetry: s (m along the
-- line), lateralError (m, + left of the line), speedCmd, envelope (m/s), gap (m, when following), stale.
function M.update(d, inp, dt)
  local cfg = d.cfg
  if not finite(dt) or dt <= 0 then
    return output(d, d.line and "drive" or "wait", d.steer, 0, 0)
  end
  dt = min(dt, MAX_STEP_DT)
  d.corridorAge = d.corridorAge + dt
  local speed = inp.speed or sqrt(inp.vx * inp.vx + inp.vy * inp.vy)
  local fx, fy = inp.fx, inp.fy
  -- The front axle tracks the line.
  local ax, ay = inp.x - fx * cfg.frontOverhang, inp.y - fy * cfg.frontOverhang
  -- Course: where the car is going (its heading at walking pace, where the velocity is noise).
  local cx, cy = fx, fy
  if speed > cfg.courseMinSpeed then cx, cy = inp.vx / speed, inp.vy / speed end

  -- Measured acceleration along the car and reported grip, both smoothed.
  if d.lastSpeed then
    d.accel = d.accel + ((speed - d.lastSpeed) / dt - d.accel) * min(1, dt / ACCEL_FILTER_S)
  end
  d.lastSpeed = speed
  if finite(inp.grip) then
    local mu = clamp(inp.grip * cfg.gripReadShare, cfg.gripMin, cfg.gripMax)
    d.grip = d.grip and d.grip + (mu - d.grip) * min(1, dt / cfg.gripSmoothing) or mu
  end

  if d.pending then
    local ok = plan(d, ax, ay, cx, cy, speed)
    if not ok and not d.line then
      d.offTime = d.offTime + cfg.offLineHold / 3 -- three failed corridors in a row: off the line
    end
  end
  if not d.line then
    if d.offTime >= cfg.offLineHold then d.fault = "offLine" end
    return waitStep(d, dt)
  end
  local line = d.line
  local aLat, aBrake, aFull = limits(d)
  if not d.envALat or abs(aLat - d.envALat) > REENVELOPE_SHARE * d.envALat then
    envelope(d)
  end
  local stale = d.corridorAge > cfg.staleAfter
  if stale and (d.vEnd or 0) > 0 then
    d.vEnd = 0 -- nothing new is coming: the end of this line is the end of the road
    envelope(d)
  end

  local pr = RL.project(line, ax, ay, d.hint, 12)
  d.hint = pr.i
  local i = pr.i
  local u = clamp(pr.u, 0, 1)
  local hx = line.hx[i] + (line.hx[i + 1] - line.hx[i]) * u
  local hy = line.hy[i] + (line.hy[i + 1] - line.hy[i]) * u
  local kHere = line.k[i] + (line.k[i + 1] - line.k[i]) * u
  -- Heading error against where the body points when the car is on the line: in a corner the front
  -- axle's path is turned in by asin(wheelbase x curvature) from the body, less the rear tyres' slip.
  local headingErr = wrap(math.atan2(fy, fx) - math.atan2(hy, hx))
    + math.asin(clamp(cfg.wheelbase * kHere, -0.9, 0.9)) - cfg.rearSlip * speed * speed * kHere / RL.G
  -- The line is an arc through its points, the projection measures from the chord between them.
  local chord = line.s[i + 1] - line.s[i]
  local e = pr.y + kHere * u * (1 - u) * chord * chord / 2

  -- Off the line for good?
  if abs(e) > cfg.offLineError then
    d.offTime = d.offTime + dt
    if d.offTime >= cfg.offLineHold then d.fault = "offLine" end
  else
    d.offTime = 0
  end

  -- The suspect on the line (for the gap, and for a swerve round it).
  local wantGap = not d.cmd.pass
  local target = inp.target
  local fresh = target and finite(inp.targetAge) and inp.targetAge <= cfg.targetTimeout
  local prT = wantGap and fresh and RL.project(line, target.x, target.y, i, line.n) or nil

  ---------------------------------------------------------------- steering
  -- In a swerve the car steers for a place beside the suspect, not for the line: d.swerveO = that place, m
  -- left of the suspect's centre line. (Measured from the suspect, so that a new line, which begins at the
  -- car when the car is well off the old one, does not move the place.)
  -- "Beside the suspect" is measured across its own direction of travel, not across the line: a line that
  -- was planned again from where the car is runs back to the middle of the road at an angle, and steering
  -- parallel to that is not parallel to the suspect.
  local eLine, own = e, nil
  if prT then
    local tvx, tvy = target.vx or 0, target.vy or 0
    local tv = sqrt(tvx * tvx + tvy * tvy)
    if tv > cfg.swerveDirSpeed then
      d.tDirX, d.tDirY = tvx / tv, tvy / tv
    elseif not d.tDirX then
      d.tDirX, d.tDirY = prT.tx, prT.ty
    end
    own = (ay - target.y) * d.tDirX - (ax - target.x) * d.tDirY -- m left of the suspect's centre line
    if d.swerveO then
      e = own - d.swerveO
      headingErr = wrap(math.atan2(fy, fx) - math.atan2(d.tDirY, d.tDirX))
    end
  else
    d.tDirX, d.tDirY = nil, nil
  end
  local vs = max(speed, cfg.minSteerSpeed)
  local L = cfg.wheelbase
  local gain = min(cfg.maxSteerGain, L * (cfg.steerFrequency / vs) ^ 2)
  local lookahead = 2 * cfg.steerDamping * vs / cfg.steerFrequency
  local ahead = RL.at(line, pr.s + speed * cfg.steerPreview, i)
  local kFF = ahead.k
  local ayFF = speed * speed * kFF
  -- Integral trim: whatever the feed-forward gets wrong for this car in this corner (understeer under
  -- braking, a steering ratio that is not the assumed one) shows as a steady error, and is steered
  -- away. It belongs to one corner: it fades on a straight and starts again when the road turns the
  -- other way.
  local side = kFF > cfg.trimCurvature and 1 or (kFF < -cfg.trimCurvature and -1 or 0)
  if side == 0 or side == -d.trimSide then
    -- A straight, or the road now turns the other way: let go of the last corner's trim (quickly, not
    -- at once: the wheel must not jump).
    d.trim = d.trim * max(0, 1 - dt / (side == 0 and cfg.trimFade or cfg.trimFlipFade))
    if side ~= 0 and abs(d.trim) < cfg.trimSmall then d.trimSide = side end
  else
    d.trimSide = side
    if speed > cfg.minLearnSpeed and not inp.airborne and abs(d.steer) < 0.95 then
      d.trim = clamp(d.trim - cfg.trimRate * gain * e * dt, -cfg.trimMax, cfg.trimMax)
    end
  end
  local wheel = atan(L * kFF) + cfg.understeer * ayFF / RL.G + d.trim
    - gain * (e + lookahead * sin(clamp(headingErr, -1.2, 1.2)))
    - cfg.yawDamping * L / vs * ((inp.yawRate or 0) - speed * kHere)
  local wheelLimit = atan(L * cfg.steerGripFactor * aFull / (vs * vs)) + cfg.understeer * cfg.steerGripFactor
    + cfg.trimMax + cfg.steerLimitSlack
  wheel = clamp(wheel, -wheelLimit, wheelLimit)
  local steerGoal = clamp(wheel / cfg.maxWheelAngle, -1, 1)

  ---------------------------------------------------------------- speed
  local lead = cfg.frontOverhang + cfg.stopMargin
  local sRef = pr.s + lead
  local here, iRef = RL.at(line, sRef, i)
  local span = max(cfg.speedPreviewMin, speed * cfg.speedPreviewTime)
  local further = RL.at(line, sRef + span, iRef)
  local env = here.v
  if pr.past or sRef >= line.s[line.n] then env = min(env, line.v[line.n]) end
  local planned = min(0, (further.v * further.v - env * env) / (2 * span))
  -- The planned braking is fed forward only once the car is about on the envelope: before that it is
  -- still on the throttle (brake late, like a racing driver).
  local vCmd, aFF = env, max(planned, -aFull) * clamp(1 - (env - speed) / cfg.brakeBand, 0, 1)

  -- Gap to the suspect, measured along the line.
  local vLine, aLine = vCmd, aFF
  local gap, emergency
  local forSuspect = false -- the suspect, not the road, is what it is slowing down for
  local swerving = false
  if wantGap and fresh then
    d.noTargetTime = 0
    if prT and abs(prT.y) <= cfg.gapSideLimit then
      gap = prT.s - (pr.s + cfg.frontOverhang)
      if gap > -2 or d.swerve then -- (beside the suspect in a swerve it still goes by the suspect's speed)
        local vT = max(0, target.vx * prT.tx + target.vy * prT.ty)
        -- How hard the suspect is braking right now (a brake check), m/s2 >= 0.
        if d.vTPrev then
          local raw = clamp((d.vTPrev - vT) / dt, 0, cfg.gapDecelMax)
          d.aT = (d.aT or 0) + (raw - (d.aT or 0)) * min(1, dt / cfg.gapDecelTau)
          -- ... and how hard it is speeding up (it floors it: so does the unit, at once).
          local up = clamp((vT - d.vTPrev) / dt, 0, cfg.gapAccelMax)
          d.aUp = (d.aUp or 0) + (up - (d.aUp or 0)) * min(1, dt / cfg.gapAccelTau)
        end
        d.vTPrev = vT
        local aT = d.aT or 0
        local hot = d.cmd.aggression or cfg.defaultAggression
        local gapDes = (d.cmd.gap or cfg.defaultGap)
          + (cfg.gapHeadway + (cfg.gapHeadwayHot - cfg.gapHeadway) * hot) * speed
        local closeShare = cfg.gapCloseShare + (cfg.gapCloseShareHot - cfg.gapCloseShare) * hot
        local aClose = closeShare * aBrake
        local vGap
        if gap >= gapDes then
          -- Close at the speed that can still be braked off, relative to the suspect, by the time the gap is right.
          vGap = vT + sqrt(2 * aClose * (gap - gapDes))
          if aT > cfg.gapDecelMin then
            -- It is braking: where it will come to rest is what counts, not the speed it still has. Braking
            -- gentler than the closing plan, it is matched (no closing in on a car that slows down beyond
            -- the room there is); braking harder, the unit must be slower than it already.
            local room = max(0, gap - gapDes - cfg.gapReactS * speed)
            vGap = min(vGap, sqrt(2 * aClose * room + vT * vT * min(1, aClose / aT)))
          end
        else
          vGap = max(0, vT - cfg.gapBackoff * (gapDes - gap))
        end
        if vGap < vCmd then
          -- (Following a braking car on the speed error alone lags behind it by its braking / speedGain,
          -- for as long as it brakes: metres of gap. Its braking is fed forward.)
          -- So is its speeding up: on the speed error alone the unit was 1.5 m/s slower than an identical
          -- car pulling away within a second, and an identical car never gets that back.)
          -- (Only behind a suspect that drives along the unit's line, with the unit on that line: joining
          -- the tracks of one that has just turned off, the extra speed made the turn metres wider.)
          local inLine = d.tDirX * prT.tx + d.tDirY * prT.ty >= cfg.swerveAlign and abs(eLine) < cfg.gapAccelOnLine
          vCmd, aFF = vGap, aT > cfg.gapDecelMin and -aT or (inLine and d.aUp or 0)
          forSuspect = true
        end
        -- The safety net under the late braking above: the braking it takes to match the suspect's speed
        -- before the gap is gone, or to stop behind it when it is braking itself. It takes over only when
        -- that is more than the closing plan uses (it used to at 1 m/s2, which made the car slow down with
        -- the suspect from far behind).
        local closing = speed - vT
        local roomE = max(0.3, gap - cfg.gapStopMargin)
        local need = closing > 0 and closing * closing / (2 * roomE) or 0
        if aT > cfg.gapDecelMin then
          need = max(need, speed * speed / (2 * max(0.3, roomE - cfg.gapReactS * speed + vT * vT / (2 * aT))))
        end
        if need > aClose then emergency, forSuspect = need, true end

        -- Swerve: braking will not do, and there is room beside the suspect.
        local keep = (finite(target.width) and target.width or cfg.targetWidth) / 2 + cfg.halfWidth
          + cfg.swerveClearance
        local sw = d.swerve
        local along = d.tDirX * prT.tx + d.tDirY * prT.ty >= cfg.swerveAlign
        if not sw and along and aT > cfg.gapDecelMin and speed > cfg.swerveMinSpeed and gap > 0
            and need > cfg.swerveNeedShare * aFull then
          local way = swerveSide(d, target.x, target.y, prT.tx, prT.ty, speed, keep, own)
          if way then
            -- (Already further over than it has to be, on its own line through a bend: it stays there.
            -- Steering towards the suspect to pass it closer would be no way to avoid it.)
            sw = { side = way, calm = 0, wide = clamp(way * own - keep, 0, cfg.swerveWideMax) }
            d.swerve = sw
            if not d.swerveO then d.swerveO, d.swerveV = own, 0 end -- from where it is
          end
        end
        if sw then
          sw.calm = aT > cfg.gapDecelMin and 0 or sw.calm + dt
          sw.goal = sw.side * (keep + sw.wide)
          if sw.side * own >= keep - cfg.swerveClearance + cfg.swerveClear then
            -- Past its corner: beside it, at its speed (it stops where the suspect stops), whatever the gap
            -- says: braking hard to get back behind it would be braking and steering at once, next to it.
            -- Once the suspect drives on, it drops back behind it.
            emergency = nil
            local onward = sw.calm > cfg.swerveHold and vT > cfg.swerveMinSpeed
            local vBeside = max(0, vT - (onward and cfg.swerveDropBack or 0))
            if vBeside < vLine then
              vCmd, aFF = vBeside, -min(aT, aBrake)
            else
              vCmd, aFF, forSuspect = vLine, aLine, false
            end
          else
            swerving = true -- the tyres are for steering first
          end
          -- Over once the suspect drives on and the car is behind it again. (Never on a clock: getting
          -- back in line while it is still beside the suspect would be steering into it.)
          if sw.calm > cfg.swerveHold and gap > cfg.gapStopMargin and vT > cfg.swerveMinSpeed then
            d.swerve = nil
          end
        end
      else
        gap, d.vTPrev, d.aT, d.aUp = nil, nil, nil, nil
      end
    else
      gap, d.vTPrev, d.aT, d.aUp = nil, nil, nil, nil
    end
  elseif wantGap and d.cmd.gap then
    -- A gap was ordered but nobody says where the suspect is: do not drive blind into them.
    d.noTargetTime = d.noTargetTime + dt
    if d.noTargetTime > cfg.targetHold then
      vCmd, aFF, stale = 0, 0, true
    end
  end

  -- The place a swerve steers for moves over quickly, and back to the line slowly when the swerve is over.
  -- (It moves like a car changing lanes: sideways speed builds up and is taken off again before it arrives.
  -- A place that jumped over would have the steering overshoot it, at speed by metres.)
  if d.swerveO then
    if not prT then
      d.swerve, d.swerveO, d.swerveV = nil, nil, 0 -- no suspect to go round any more
    else
      local goal = d.swerve and d.swerve.goal or own - eLine -- (own - eLine = where the line is)
      local togo = goal - d.swerveO
      local aSide = cfg.swerveSideShare * aFull
      local rate = min(d.swerve and cfg.swerveRate or cfg.swerveReturnRate, sqrt(2 * aSide * abs(togo)))
      d.swerveV = slew(d.swerveV, togo >= 0 and rate or -rate, aSide, dt)
      d.swerveO = d.swerveO + d.swerveV * dt
      if not d.swerve and abs(goal - d.swerveO) < 0.05 then
        d.swerveO, d.swerveV = nil, 0 -- back on the line
      end
    end
  end

  if abs(e) > cfg.offLineCoast then
    vCmd = min(vCmd, speed) -- get back on the line before going faster
  end
  local aCmd = aFF + cfg.speedGain * (vCmd - speed)
  if emergency then aCmd = min(aCmd, -emergency) end

  local pedalGoal
  if aCmd >= 0 then
    pedalGoal = min(1, aCmd / cfg.accelFull)
  elseif aCmd > -cfg.coastBand then
    pedalGoal = 0
  else
    pedalGoal = -min(1, -aCmd / cfg.brakeFullDecel)
  end

  -- Friction circle: what the cornering leaves over for the driven wheels.
  local ayNow = abs(speed * (inp.yawRate or 0))
  local axAvail = sqrt(max(0, aFull * aFull - ayNow * ayNow))
  local fullThrottleAccel = min(cfg.driveAccelMax, cfg.powerPerMass / max(speed, 5))
  local throttleMax = clamp(cfg.drivenLoadShare * axAvail / fullThrottleAccel, cfg.minCornerThrottle, 1)
  -- Only where the tyres are busy cornering: on a straight wheelspin costs nothing sideways (and the
  -- traction control below deals with it).
  local busy = clamp((ayNow / aFull - cfg.cornerThrottleFrom) / (cfg.cornerThrottleFull - cfg.cornerThrottleFrom),
    0, 1)
  throttleMax = 1 + (throttleMax - 1) * busy
  -- Body slip: the car is sliding, stay off the throttle.
  local slip = 0
  if speed > cfg.minLearnSpeed then
    slip = abs(math.atan2(inp.vx * (-fy) + inp.vy * fx, inp.vx * fx + inp.vy * fy))
    if slip > cfg.slideAngle then
      throttleMax = throttleMax * clamp(1 - (slip - cfg.slideAngle) / cfg.slideThrottleBand, 0, 1)
    end
  end
  -- Wheel slip (the game's own AI uses the same two formulas): traction control and ABS.
  local brakeMax = 1
  if slip > cfg.slideAngle then
    -- Braking keeps a sliding tail light: ease off (not all the way: the car still has to slow down).
    brakeMax = max(cfg.slideBrakeMin, 1 - (slip - cfg.slideAngle) / cfg.slideThrottleBand)
  end
  if finite(inp.driveSlip) and speed > 1 then
    -- (On a straight only: in a corner wheelspin costs grip sideways, and every m/s of it counts.)
    local straight = max(0, 1 - ayNow / (cfg.cornerThrottleFrom * aFull))
    -- (... and less of it on a slippery road, where the car is quick to step out.)
    straight = straight * min(1, ((d.grip or cfg.defaultGrip) / cfg.tcFreeGrip) ^ 2)
    local over = max(0, inp.driveSlip - straight * max(cfg.tcFreeSlip, cfg.tcFreeShare * speed))
    throttleMax = throttleMax * max(0.05, speed - over * over) / speed
  end
  local brakeSlipping = false
  if finite(inp.wheelSlip) and speed > 1 then
    local abs8 = 1.5 * (max(0, speed - inp.wheelSlip) / speed) ^ 8
    brakeMax = min(brakeMax, abs8)
    brakeSlipping = pedalGoal < 0 and abs8 < cfg.absSlipping
  end
  -- Friction circle for the brakes too: a car that is too fast for the corner it is in still has to
  -- turn, so the brakes get what the cornering it needs leaves over (never less than brakeFloor).
  local ayNeed = min(abs(ayFF), cfg.brakeCornerShare * aFull)
  if swerving then ayNeed = max(ayNeed, cfg.swerveLatShare * aFull) end
  -- (With a margin when it brakes for the suspect in a bend: braking on the whole of what is left over, a
  -- brake check in the middle of a bend had the tail come round and the car off the road on the inside.
  -- Not for the road's own corners: a car that is too fast for one needs all the braking there is. Not in
  -- a swerve either, which has its own share above.)
  local margin = forSuspect and not swerving and ayNeed > cfg.brakeCircleFrom * aFull
  local circle = aFull * (margin and cfg.brakeCircleShare or 1)
  local brakeRoom = max(cfg.brakeFloor * aFull, sqrt(max(0, circle * circle - ayNeed * ayNeed)))
  brakeMax = min(brakeMax, brakeRoom / cfg.brakeFullDecel)
  pedalGoal = clamp(pedalGoal, -brakeMax, throttleMax)

  ---------------------------------------------------------------- learning the grip
  -- The tyres tell when they are at their limit: the body slides, the wheels slip under braking (ABS),
  -- or the car runs wide of the line in a corner. Whatever the car manages at that moment, braking and
  -- cornering together, is the grip there is: the scale goes straight to it. Without such a sign it
  -- slowly returns, and at once when the car proves it has more than believed.
  if speed > cfg.minLearnSpeed and not inp.airborne then
    local mu = d.grip or cfg.defaultGrip
    local ayMeas = speed * (inp.yawRate or 0)
    local aMeas = sqrt(d.accel * d.accel + ayMeas * ayMeas)
    local outside = -e * (kHere > 0 and 1 or -1)
    local wide = abs(kHere) > cfg.wideCurvature and outside > cfg.wideError
      and aMeas > cfg.wideLearnShare * (d.envALat or aFull)
    local atLimit = slip > cfg.slideAngle or brakeSlipping or wide
    if atLimit then
      local goal = clamp(aMeas / (mu * RL.G), cfg.gripScaleMin, 1)
      if goal < d.gripScale then
        d.gripScale = max(goal, d.gripScale - cfg.gripLearnRate * dt)
      end
    elseif aMeas > aFull and d.gripScale < 1 then
      d.gripScale = min(1, aMeas / (mu * RL.G)) -- it proved at least what it believed before
    elseif d.gripScale < 1 then
      d.gripScale = min(1, d.gripScale + cfg.gripRecoverRate * dt)
    end
  end

  ---------------------------------------------------------------- outputs
  local state = "drive"
  if inp.airborne then
    -- Nothing the wheels do matters in the air; land with them straight and unloaded.
    d.steer = slew(d.steer, 0, cfg.steerRate, dt)
    d.pedal = 0
  else
    d.steer = slew(d.steer, steerGoal, cfg.steerRate, dt)
    d.pedal = slew(d.pedal, pedalGoal, pedalGoal < d.pedal and cfg.brakeRate or cfg.pedalRate, dt)
    if vCmd < cfg.standstill and speed < cfg.standstill then
      state = "hold"
      d.pedal = min(d.pedal, -cfg.holdBrake)
    end
  end

  -- Stuck: asking to go, throttle on, not moving.
  if vCmd >= cfg.stuckSpeedCmd and speed < cfg.stuckSpeed and d.pedal >= cfg.stuckThrottle then
    d.stuckTime = d.stuckTime + dt
    if d.stuckTime > cfg.stuckHold then d.fault = "stuck" end
  else
    d.stuckTime = 0
  end

  local out = output(d, state, d.steer, max(0, d.pedal), max(0, -d.pedal))
  out.stale = stale
  out.s, out.lateralError, out.speedCmd, out.envelope, out.gap = pr.s, eLine, vCmd, env, gap
  out.swerve = d.swerve and d.swerve.side or nil
  out.remaining = line.s[line.n] - pr.s
  return out
end

--- Numbers for status and telemetry.
function M.status(d)
  return { hasLine = d.line ~= nil, points = d.line and d.line.n or 0, plans = d.plans,
    gripScale = d.gripScale, grip = d.grip, fault = d.fault, corridorAge = d.corridorAge }
end

return M

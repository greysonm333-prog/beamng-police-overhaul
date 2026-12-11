-- A simulated car for closed-loop driver tests: a dynamic bicycle model with tyres that saturate
-- (Pacejka-shaped side force inside a friction circle), a steering actuator with a rate limit, an
-- engine with limited power and brakes with ABS. Nothing here is BeamNG: it only has to be a car
-- that understeers, slides and spins when a driver asks too much of it, so that tests can tell a
-- good driver from a bad one.
--
--   local Sim = require("sim_car")
--   local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 20, mu = 0.9 })
--   Sim.step(car, leftCmd, throttle, brake, dt)      -- leftCmd +1 = full left
--   local inp = Sim.pose(car)                         -- what the driver glue would measure
--
-- Conventions as in pog_lib/raceline: left of heading (fx, fy) is (-fy, fx); yaw rate + = turning left.

local M = {}

local G = 9.81
local SUBSTEP_S = 0.001           -- integration step
local LOW_SPEED = 3.0             -- m/s: below this the kinematic model takes over (tyre model is singular at 0)
-- Pacejka shape. The rear tyres are stiffer than the fronts, as on a road car: it understeers a little
-- (about 0.024 rad of extra steering per g) and stays stable under braking up to motorway speeds.
local TYRE_B_FRONT, TYRE_B_REAR, TYRE_C = 9.0, 12.0, 1.3
local SLIP_AT_LIMIT = 0.06        -- slip (share of the speed) of a wheel that is just using all its grip lengthwise
local ABS_SHARE = 0.95            -- share of the grip the brakes (ABS) and the drive wheels may use lengthwise

M.DEFAULTS = {
  x = 0, y = 0, heading = 0, speed = 0,
  mu = 0.9,                 -- tyre-road friction
  mass = 1900,              -- kg
  inertia = 3600,           -- kg m^2 about the vertical axis
  cgToFront = 1.35,         -- m, centre of gravity to the front axle
  cgToRear = 1.55,          -- m
  cgHeight = 0.55,          -- m
  frontOverhang = 0.95,     -- m, front axle to the front bumper
  rearOverhang = 1.1,       -- m
  width = 1.9,              -- m
  maxWheelAngle = 0.55,     -- rad at leftCmd = 1
  steerRate = 4.0,          -- leftCmd units per s the actuator can move (the game's FILTER_AI cap)
  power = 280e3,            -- W at the wheels
  maxDriveAccel = 6.5,      -- m/s^2 at low speed (traction and gearing)
  brakeDecel = 12.0,        -- m/s^2 the brakes could give at brake = 1 on endless grip
  brakeFrontShare = 0.72,    -- front-biased like a road car: the front wheels reach their limit first
  dragCoef = 0.42,          -- N per (m/s)^2
  rolling = 0.15,           -- m/s^2
}

--- Make a car. opts: any key of M.DEFAULTS.
function M.new(opts)
  local car = {}
  for k, v in pairs(M.DEFAULTS) do car[k] = v end
  for k, v in pairs(opts or {}) do car[k] = v end
  car.vx, car.vy, car.r = car.speed, 0, 0
  car.delta = 0             -- road wheel angle, rad, + left
  car.steerPos = 0          -- actuator position in leftCmd units
  car.ax, car.ay = 0, 0     -- last accelerations in the body frame (m/s^2), for the tests
  car.wheelSlip, car.driveSlip = 0, 0
  car.t = 0
  return car
end

local function clamp(x, lo, hi)
  return x < lo and lo or (x > hi and hi or x)
end

local function tyre(alpha, peak, stiffness)
  return peak * math.sin(TYRE_C * math.atan(stiffness * alpha))
end

local function substep(car, leftCmd, throttle, brake, dt)
  local a, b = car.cgToFront, car.cgToRear
  local L = a + b
  local m = car.mass
  -- steering actuator
  local dMax = car.steerRate * dt
  car.steerPos = car.steerPos + clamp(clamp(leftCmd, -1, 1) - car.steerPos, -dMax, dMax)
  car.delta = car.steerPos * car.maxWheelAngle
  local delta = car.delta
  local vx, vy, r = car.vx, car.vy, car.r
  local mu = type(car.mu) == "function" and car.mu(car) or car.mu
  -- Braking and accelerating move load between the axles (from the last step's acceleration).
  local shift = clamp(m * car.ax * car.cgHeight / L, -0.5 * m * G * a / L, 0.5 * m * G * b / L)
  local fzF, fzR = m * G * b / L - shift, m * G * a / L + shift
  -- lengthwise forces: rear-wheel drive, brakes on both axles, neither beyond what the tyres hold
  local drive = clamp(throttle, 0, 1) * math.min(car.power / math.max(vx, 5), m * car.maxDriveAccel)
  local brakeForce = clamp(brake, 0, 1) * m * car.brakeDecel
  local fxF = -math.min(brakeForce * car.brakeFrontShare, ABS_SHARE * mu * fzF)
  local fxR = clamp(drive - brakeForce * (1 - car.brakeFrontShare), -ABS_SHARE * mu * fzR, ABS_SHARE * mu * fzR)
  if vx <= 0.05 and drive <= 0 then
    fxF, fxR = 0, 0 -- brakes hold a stopped car, they do not push it backwards
    if brake > 0 then vx = 0 end -- ... and they do hold it: no creeping at a crawl
  end
  local resist = car.dragCoef * vx * vx + (vx > 0.05 and m * car.rolling or 0)
  local ax, ay, rDot
  if vx < LOW_SPEED then
    -- kinematic: the wheels roll where they point
    local rKin = vx * math.tan(delta) / L
    r = r + (rKin - r) * math.min(1, dt / 0.05)
    vy = vy + (b * r - vy) * math.min(1, dt / 0.05)
    ax = (fxF + fxR - resist) / m
    ay = vx * r
    vx = math.max(0, vx + ax * dt)
  else
    local alphaF = delta - math.atan2(vy + a * r, vx)
    local alphaR = -math.atan2(vy - b * r, vx)
    local peakF = mu * fzF * math.sqrt(math.max(0, 1 - (fxF / (mu * fzF)) ^ 2))
    local peakR = mu * fzR * math.sqrt(math.max(0, 1 - (fxR / (mu * fzR)) ^ 2))
    local fyF, fyR = tyre(alphaF, peakF, TYRE_B_FRONT), tyre(alphaR, peakR, TYRE_B_REAR)
    local cd, sd = math.cos(delta), math.sin(delta)
    -- An outside push (car.push: body-frame force x/y in N and torque in N m, e.g. from tests/support/sim_contact)
    local push = car.push
    local px, py, pt = 0, 0, 0
    if push then px, py, pt = push.x or 0, push.y or 0, push.torque or 0 end
    ax = (fxR + fxF * cd - fyF * sd - resist + px) / m
    ay = (fyF * cd + fxF * sd + fyR + py) / m
    rDot = (a * (fyF * cd + fxF * sd) - b * fyR + pt) / car.inertia
    vx = math.max(0, vx + (ax + vy * r) * dt)
    vy = vy + (ay - vx * r) * dt
    r = r + rDot * dt
  end
  car.vx, car.vy, car.r = vx, vy, r
  car.ax, car.ay = ax, ay
  -- Wheel slip as the game reports it (m/s at the contact patch): a few percent of the speed in normal
  -- driving, rising steeply once a wheel is asked for more than the road gives.
  local function lengthwise(asked, limit)
    local share = math.abs(asked) / math.max(limit, 1)
    return SLIP_AT_LIMIT * math.min(share, 1) + math.max(0, share - 1)
  end
  local brakeF, brakeR = brakeForce * car.brakeFrontShare, brakeForce * (1 - car.brakeFrontShare)
  car.wheelSlip = vx * math.min(1, (lengthwise(brakeF, mu * fzF) + lengthwise(brakeR, mu * fzR)) / 2)
  car.driveSlip = vx * math.min(1, lengthwise(drive, mu * fzR))
  local c, s = math.cos(car.heading), math.sin(car.heading)
  car.x = car.x + (vx * c - vy * s) * dt
  car.y = car.y + (vx * s + vy * c) * dt
  car.heading = car.heading + r * dt
  car.speed = math.sqrt(vx * vx + vy * vy)
  car.t = car.t + dt
end

--- Advance the car by dt seconds with the given inputs (held for the whole step).
function M.step(car, leftCmd, throttle, brake, dt)
  local n = math.max(1, math.floor(dt / SUBSTEP_S + 0.5))
  for _ = 1, n do
    substep(car, leftCmd, throttle, brake, dt / n)
  end
end

--- What the driver glue measures: the front bumper's position, heading, velocity, speed, yaw rate.
function M.pose(car)
  local fx, fy = math.cos(car.heading), math.sin(car.heading)
  local reach = car.cgToFront + car.frontOverhang
  return {
    x = car.x + fx * reach, y = car.y + fy * reach, fx = fx, fy = fy,
    vx = car.vx * fx - car.vy * fy, vy = car.vx * fy + car.vy * fx,
    speed = car.speed, yawRate = car.r, wheelSlip = car.wheelSlip, driveSlip = car.driveSlip,
  }
end

--- The rear bumper (what a chasing driver sees of this car): { x, y, fx, fy, vx, vy, length, width }.
function M.rear(car)
  local fx, fy = math.cos(car.heading), math.sin(car.heading)
  local reach = car.cgToRear + car.rearOverhang
  return {
    x = car.x - fx * reach, y = car.y - fy * reach, fx = fx, fy = fy,
    vx = car.vx * fx - car.vy * fy, vy = car.vx * fy + car.vy * fx,
    length = car.cgToFront + car.cgToRear + car.frontOverhang + car.rearOverhang, width = car.width,
  }
end

--- Angle between where the car points and where it goes (rad): large when it slides.
function M.slip(car)
  return car.vx > 1 and math.atan2(car.vy, car.vx) or 0
end

return M

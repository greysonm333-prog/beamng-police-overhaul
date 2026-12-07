local C = require("modfile")("lua/vehicle/extensions/pog/spike/driverControl.lua")

describe("math helpers", function()
  it("clamps", function()
    expect(C.clamp(5, 0, 1)).toBe(1)
    expect(C.clamp(-5, 0, 1)).toBe(0)
    expect(C.clamp(0.5, 0, 1)).toBe(0.5)
  end)

  it("wraps angles into (-pi, pi]", function()
    expect(C.wrapAngle(0)).toBeNear(0, 1e-12)
    expect(C.wrapAngle(3 * math.pi)).toBeNear(math.pi, 1e-9)
    expect(C.wrapAngle(-3 * math.pi / 2)).toBeNear(math.pi / 2, 1e-9)
    expect(C.wrapAngle(2 * math.pi + 0.1)).toBeNear(0.1, 1e-9)
  end)

  it("normalises vectors and survives zero", function()
    local x, y, len = C.unit(3, 4)
    expect(x).toBeNear(0.6, 1e-12)
    expect(y).toBeNear(0.8, 1e-12)
    expect(len).toBeNear(5, 1e-12)
    expect({ C.unit(0, 0) }).toEqual({ 0, 0, 0 })
  end)

  it("slews towards a target without overshoot", function()
    expect(C.slew(0, 10, 2, 0.5)).toBeNear(1, 1e-12)
    expect(C.slew(0, -10, 2, 0.5)).toBeNear(-1, 1e-12)
    expect(C.slew(9.9, 10, 2, 0.5)).toBe(10)
  end)
end)

describe("frames", function()
  it("round-trips world <-> frame for an arbitrary heading", function()
    local fx, fy = C.unit(1, 2)
    local s, y = C.toFrame(7, -3, 1, 1, fx, fy)
    local wx, wy = C.fromFrame(s, y, 1, 1, fx, fy)
    expect(wx).toBeNear(7, 1e-9)
    expect(wy).toBeNear(-3, 1e-9)
  end)

  it("puts a point to the left of the heading at positive y", function()
    -- Heading +x: left is +y.
    local s, y = C.toFrame(5, 2, 0, 0, 1, 0)
    expect(s).toBeNear(5, 1e-12)
    expect(y).toBeNear(2, 1e-12)
    -- Heading +y: left is -x.
    s, y = C.toFrame(-2, 5, 0, 0, 0, 1)
    expect(s).toBeNear(5, 1e-12)
    expect(y).toBeNear(2, 1e-12)
  end)

  it("finds the rear bumper from the front bumper", function()
    local rx, ry = C.rearFromFront(10, 0, 1, 0, 4.5)
    expect(rx).toBeNear(5.5, 1e-12)
    expect(ry).toBeNear(0, 1e-12)
  end)

  it("computes heading and yaw rate with wrap-around", function()
    expect(C.heading(0, 1)).toBeNear(math.pi / 2, 1e-12)
    expect(C.yawRate(math.pi - 0.01, -math.pi + 0.01, 0.1)).toBeNear(0.2, 1e-9)
    expect(C.yawRate(0, 1, 0)).toBe(0)
  end)
end)

describe("pid", function()
  it("combines P, I and D and clamps the output", function()
    local pid = C.newPid({ kp = 1, ki = 0.5, kd = 0.1, outMin = -2, outMax = 2 })
    expect(C.pidStep(pid, 1, 0.1)).toBeNear(1 + 0.05, 1e-9) -- no derivative on the first step
    expect(C.pidStep(pid, 1, 0.1)).toBeNear(1 + 0.1, 1e-9)
    expect(C.pidStep(pid, 100, 0.1)).toBe(2)
  end)

  it("limits the integral contribution (anti-windup)", function()
    local pid = C.newPid({ kp = 0, ki = 1, iLimit = 0.3 })
    for _ = 1, 100 do C.pidStep(pid, 1, 0.1) end
    expect(C.pidStep(pid, 0, 0.1)).toBeNear(0.3, 1e-9)
    C.pidReset(pid)
    expect(pid.integral).toBe(0)
  end)

  it("tolerates dt = 0", function()
    local pid = C.newPid({ kp = 2 })
    expect(C.pidStep(pid, 1, 0)).toBe(2)
  end)
end)

describe("steering laws", function()
  it("cascaded lateral law: zero when aligned, steers towards the error", function()
    local cfg = C.newController().cfg
    expect(C.lateralWheelAngle(cfg, 0, 0, 13, 0)).toBeNear(0, 1e-12)
    expect(C.lateralWheelAngle(cfg, 1, 0, 13, 0) > 0).toBe(true)
    expect(C.lateralWheelAngle(cfg, -1, 0, 13, 0) < 0).toBe(true)
    -- Already pointing left at the commanded heading: no extra steering.
    local headingDes = math.asin(cfg.lateralKp * 0.5 / 13)
    expect(C.lateralWheelAngle(cfg, 0.5, headingDes, 13, 0)).toBeNear(0, 1e-9)
    -- Feed-forward of the target's yaw rate on a curve.
    expect(C.lateralWheelAngle(cfg, 0, 0, 13, 0.1) > 0).toBe(true)
  end)

  it("caps the commanded lateral speed and relative heading", function()
    local cfg = C.newController().cfg
    local big = C.lateralWheelAngle(cfg, 100, 0, 13, 0)
    local heading = math.asin(cfg.maxLateralSpeed / 13)
    expect(big).toBeNear(math.atan(cfg.wheelbase * cfg.headingKpLat * heading / 13), 1e-9)
    local slow = C.newController({ maxLateralSpeed = 10 }).cfg
    local capped = C.lateralWheelAngle(slow, 100, 0, 13, 0)
    expect(capped).toBeNear(math.atan(slow.wheelbase * slow.headingKpLat * slow.maxRelHeading / 13), 1e-9)
  end)

  it("decides the steering sign from the probe", function()
    -- +input gave a right turn (negative yaw): +input is NOT left.
    expect({ C.decideSteerSign(-0.08, 0.08, 0.02, -1) }).toEqual({ -1, true })
    expect({ C.decideSteerSign(0.08, -0.08, 0.02, -1) }).toEqual({ 1, true })
    expect({ C.decideSteerSign(0.005, 0, 0.02, -1) }).toEqual({ -1, false })
    expect({ C.decideSteerSign(nil, 0, 0.02, -1) }).toEqual({ -1, false })
  end)
end)

describe("desired positions", function()
  it("follows behind on the centre line and sets up PIT at the rear axle", function()
    local cfg = C.newController().cfg
    expect({ C.desiredPosition(cfg, "follow", 4.6) }).toEqual({ -cfg.followGap, 0 })
    local s, y = C.desiredPosition(cfg, "pitSetup", 5)
    expect(s).toBeNear(cfg.rearAxleFraction * 5, 1e-12)
    expect(y).toBeNear(cfg.pitLateral, 1e-12)
    local right = C.newController({ side = -1 }).cfg
    local _, yr = C.desiredPosition(right, "pitSetup", 5)
    expect(yr).toBeNear(-right.pitLateral, 1e-12)
  end)

  it("lets overrides replace defaults without touching the defaults table", function()
    local ctl = C.newController({ followGap = 15 })
    expect(ctl.cfg.followGap).toBe(15)
    expect(C.defaults.followGap).toBe(10.0)
  end)
end)

---------------------------------------------------------------------------
-- Closed-loop check against a kinematic bicycle model. This does not prove
-- the controller works on BeamNG's soft-body physics; it proves the maths and
-- signs are right and that the default gains are stable in an ideal world.
---------------------------------------------------------------------------

local SIM_DT = 1 / 60
local WHEELBASE = 2.9
local FRONT_OVERHANG = 1.0
local CAR_LENGTH = 4.8
local STEER_RATE = 4.0       -- FILTER_AI steering slew limit, input units per second
local TARGET_SPEED = 13.41   -- 30 mph

local function newCar(x, y, heading, speed)
  return { x = x, y = y, h = heading, v = speed, steer = 0 }
end

-- inputForLeft: the raw input sign that turns the simulated car left.
local function stepCar(car, rawSteer, throttle, brake, inputForLeftTruth, dt)
  car.steer = C.slew(car.steer, rawSteer, STEER_RATE, dt)
  local wheel = car.steer * inputForLeftTruth * C.defaults.maxWheelAngle
  local accel = throttle * 4.0 - brake * 8.0 - 0.02 * car.v
  car.v = math.max(0, car.v + accel * dt)
  car.x = car.x + car.v * math.cos(car.h) * dt
  car.y = car.y + car.v * math.sin(car.h) * dt
  local prev = car.h
  car.h = car.h + car.v / WHEELBASE * math.tan(wheel) * dt
  return C.yawRate(prev, car.h, dt)
end

local function frontOf(car)
  local d = WHEELBASE + FRONT_OVERHANG
  return car.x + math.cos(car.h) * d, car.y + math.sin(car.h) * d
end

local function simulate(phasePlan, inputForLeftTruth, overrides)
  local ctl = C.newController(overrides)
  local police = newCar(-30, 0.5, 0.02, 0)
  local target = newCar(0, 0, 0, TARGET_SPEED)
  local yawRate = 0
  local log = {}
  for _, entry in ipairs(phasePlan) do
    C.setPhase(ctl, entry.phase)
    local steps = math.floor(entry.seconds / SIM_DT + 0.5)
    for i = 1, steps do
      local pfX, pfY = frontOf(police)
      local tfX, tfY = frontOf(target)
      local out = C.update(ctl, {
        police = { frontX = pfX, frontY = pfY, fx = math.cos(police.h), fy = math.sin(police.h),
          vx = police.v * math.cos(police.h), vy = police.v * math.sin(police.h) },
        target = { frontX = tfX, frontY = tfY, fx = 1, fy = 0, vx = TARGET_SPEED, vy = 0, length = CAR_LENGTH },
        yawRate = yawRate,
      }, SIM_DT)
      yawRate = stepCar(police, out.steer, out.throttle, out.brake, inputForLeftTruth, SIM_DT)
      stepCar(target, 0, 0, 0, 1, SIM_DT)
      target.v = TARGET_SPEED
      log[#log + 1] = { phase = entry.phase, i = i, eLat = out.eLat, eLong = out.eLong, out = out }
    end
  end
  return ctl, log, police
end

local function phaseRms(log, phase, field, fromFraction)
  local rows = {}
  for _, r in ipairs(log) do
    if r.phase == phase then rows[#rows + 1] = r end
  end
  local start = math.floor(#rows * fromFraction) + 1
  local sum, n = 0, 0
  for i = start, #rows do
    sum = sum + rows[i][field] ^ 2
    n = n + 1
  end
  return math.sqrt(sum / n)
end

describe("closed loop (kinematic bicycle)", function()
  local plan = {
    { phase = "warmup", seconds = 15 },
    { phase = "follow", seconds = 10 },
    { phase = "pitSetup", seconds = 10 },
  }

  it("probes the steering sign correctly when negative input turns left", function()
    local ctl = simulate(plan, -1)
    expect(ctl.probe.state).toBe("done")
    expect(ctl.inputForLeft).toBe(-1)
  end)

  it("probes the steering sign correctly when positive input turns left", function()
    local ctl, log = simulate(plan, 1)
    expect(ctl.probe.state).toBe("done")
    expect(ctl.inputForLeft).toBe(1)
    expect(phaseRms(log, "pitSetup", "eLat", 0.5) < 0.1).toBe(true)
  end)

  it("holds the follow position", function()
    local _, log = simulate(plan, -1)
    expect(phaseRms(log, "follow", "eLat", 0.5) < 0.1).toBe(true)
    expect(phaseRms(log, "follow", "eLong", 0.5) < 0.3).toBe(true)
  end)

  it("reaches and holds the PIT setup position", function()
    local ctl, log = simulate(plan, -1)
    expect(ctl.abortReason).toBeNil()
    expect(phaseRms(log, "pitSetup", "eLat", 0.5) < 0.1).toBe(true)
    -- The longitudinal move is ~11 m at a slewed 3 m/s, so judge the last 30 %.
    expect(phaseRms(log, "pitSetup", "eLong", 0.7) < 0.3).toBe(true)
  end)

  it("works on the right-hand side too", function()
    local _, log = simulate(plan, -1, { side = -1 })
    expect(phaseRms(log, "pitSetup", "eLat", 0.5) < 0.1).toBe(true)
  end)

  it("steers towards the target during the nudge and brakes in release", function()
    local fullPlan = {
      { phase = "warmup", seconds = 15 },
      { phase = "pitSetup", seconds = 10 },
      { phase = "nudge", seconds = 1 },
      { phase = "release", seconds = 3 },
    }
    local _, log = simulate(fullPlan, -1)
    local nudgeLeft, releaseBrake = 0, 0
    for _, r in ipairs(log) do
      if r.phase == "nudge" then nudgeLeft = nudgeLeft + r.out.leftCmd end
      if r.phase == "release" then releaseBrake = math.max(releaseBrake, r.out.brake) end
    end
    expect(nudgeLeft < 0).toBe(true) -- police on the left steers right
    expect(releaseBrake > 0).toBe(true)
  end)
end)

describe("safety", function()
  local function inputAt(speed, lateral)
    return {
      police = { frontX = -5, frontY = lateral, fx = 1, fy = 0, vx = speed, vy = 0 },
      target = { frontX = 10, frontY = 0, fx = 1, fy = 0, vx = speed, vy = 0, length = 4.8 },
    }
  end

  it("aborts and brakes above the speed limit", function()
    local ctl = C.newController()
    C.setPhase(ctl, "follow")
    local out = C.update(ctl, inputAt(25, 0), 0.02)
    expect(out.aborted).toBe(true)
    expect(out.abortReason).toBe("speed")
    expect(out.throttle).toBe(0)
    expect(out.brake > 0).toBe(true)
  end)

  it("aborts on a large lateral error after the phase has settled in", function()
    local ctl = C.newController()
    C.setPhase(ctl, "follow")
    ctl.phaseTime = 5
    local out = C.update(ctl, inputAt(13, 8), 0.02)
    expect(out.abortReason).toBe("lateral")
  end)

  it("never commands the car in observe-only mode", function()
    local ctl = C.newController(nil, true)
    C.setPhase(ctl, "follow")
    local out = C.update(ctl, inputAt(13, 1), 0.02)
    expect(out.steer).toBe(0)
    expect(out.throttle).toBe(0)
    expect(out.brake).toBe(0)
    expect(out.eLat).toBeNear(-1, 1e-9)
  end)
end)

describe("standstill pedals", function()
  local cfg = C.newController().cfg

  it("turns a brake demand at standstill into the parking brake", function()
    expect({ C.standstillPedals(cfg, 0.2, 0, 0.6) }).toEqual({ 0, 0, 1 })
  end)

  it("passes pedals through while moving or when accelerating", function()
    expect({ C.standstillPedals(cfg, 10, 0, 0.4) }).toEqual({ 0, 0.4, 0 })
    expect({ C.standstillPedals(cfg, 0.2, 0.5, 0) }).toEqual({ 0.5, 0, 0 })
  end)
end)

describe("nudge", function()
  it("applies a fixed open-loop input towards the target on either side", function()
    local function nudgeCmd(side)
      local ctl = C.newController({ side = side })
      ctl.probe.state = "done"
      C.setPhase(ctl, "nudge")
      local out = C.update(ctl, {
        police = { frontX = 1, frontY = 2.2 * side, fx = 1, fy = 0, vx = 13.4, vy = 0 },
        target = { frontX = 4.8, frontY = 0, fx = 1, fy = 0, vx = 13.4, vy = 0, length = 4.8 },
      }, 0.02)
      return out.leftCmd
    end
    expect(nudgeCmd(1)).toBeNear(-C.defaults.nudgeSteer, 1e-9)
    expect(nudgeCmd(-1)).toBeNear(C.defaults.nudgeSteer, 1e-9)
  end)
end)

describe("pid anti-windup", function()
  it("stops integrating while saturated in the direction of the error", function()
    local pid = C.newPid({ kp = 1, ki = 1, iLimit = 10, outMin = -0.6, outMax = 0.7 })
    for _ = 1, 100 do C.pidStep(pid, -5, 0.1) end -- long hard-braking stretch
    expect(pid.integral).toBeNear(0, 1e-9)
    -- Once the error reverses, the output responds at once instead of unwinding.
    expect(C.pidStep(pid, 0.2, 0.1) > 0).toBe(true)
  end)

  it("still integrates when the output is not saturated", function()
    local pid = C.newPid({ kp = 0.1, ki = 1, outMin = -1, outMax = 1 })
    C.pidStep(pid, 0.5, 0.1)
    expect(pid.integral).toBeNear(0.05, 1e-12)
  end)
end)

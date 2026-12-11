-- Tests for pog_driver_control, the production police driver's control law.
-- Pure maths first, then closed-loop runs against a kinematic bicycle model. The model
-- does not prove the controller works on BeamNG's soft-body physics; it proves the
-- maths, signs and transitions are right and that the default gains are stable.

local C = require("modfile")("lua/vehicle/extensions/pog/driver/control.lua")

---------------------------------------------------------------------------
-- kinematic world
---------------------------------------------------------------------------

local SIM_DT = 1 / 60
local STEER_RATE = 4.0         -- input units per second (input filter slew)
local FRONT_OVERHANG = 1.0     -- m, front axle to front bumper
local POLICE = { length = 4.9, width = 2.0, wheelbase = 2.9 }
local TARGET = { length = 4.6, width = 1.9, wheelbase = 2.8 }
local MPH30 = 13.41

local function newCar(dims, x, y, h, v)
  return { dims = dims, x = x, y = y, h = h, v = v, steer = 0 }
end

-- Rear axle (x, y) is the state; bumpers derive from it.
local function frontOf(car)
  local d = car.dims.wheelbase + FRONT_OVERHANG
  return car.x + math.cos(car.h) * d, car.y + math.sin(car.h) * d
end

local function rearOf(car)
  local fx, fy = frontOf(car)
  return fx - math.cos(car.h) * car.dims.length, fy - math.sin(car.h) * car.dims.length
end

-- Place a car so that its front bumper is at (fx, fy).
local function carWithFront(dims, fx, fy, h, v)
  local d = dims.wheelbase + FRONT_OVERHANG
  return newCar(dims, fx - math.cos(h) * d, fy - math.sin(h) * d, h, v)
end

local function corners(car)
  local rx, ry = rearOf(car)
  local c, s = math.cos(car.h), math.sin(car.h)
  local out = {}
  for _, a in ipairs({ 0, car.dims.length }) do
    for _, b in ipairs({ -car.dims.width / 2, car.dims.width / 2 }) do
      out[#out + 1] = { rx + c * a - s * b, ry + s * a + c * b }
    end
  end
  return out
end

-- Separating-axis gap between two oriented rectangles (negative = overlapping).
local function boxGap(a, b)
  local best = -math.huge
  for _, car in ipairs({ a, b }) do
    for _, axis in ipairs({ { math.cos(car.h), math.sin(car.h) }, { -math.sin(car.h), math.cos(car.h) } }) do
      local function range(cs)
        local lo, hi = math.huge, -math.huge
        for _, p in ipairs(cs) do
          local d = p[1] * axis[1] + p[2] * axis[2]
          lo, hi = math.min(lo, d), math.max(hi, d)
        end
        return lo, hi
      end
      local alo, ahi = range(corners(a))
      local blo, bhi = range(corners(b))
      best = math.max(best, math.max(blo - ahi, alo - bhi))
    end
  end
  return best
end

-- One run. opts: overrides, truth (raw sign that turns left, default -1), police/target
-- start, targetScript(t) -> speed, yawRate, known sign, plan = { {cmd, seconds}, ... },
-- staleFrom/staleTo (s: no target updates in that window).
local function simulate(opts)
  local ctl = C.new(opts.overrides)
  C.setOwnDims(ctl, { length = POLICE.length, width = POLICE.width, front = 2.0 })
  if opts.known then C.setSteerSign(ctl, opts.known) end
  local truth = opts.truth or -1
  local target = opts.target or carWithFront(TARGET, 0, 0, 0, MPH30)
  local police = opts.police or carWithFront(POLICE, -target.dims.length - 25, 0.4, 0.02, MPH30)
  local script = opts.targetScript or function() return MPH30, 0 end
  local log, t, yawRate = {}, 0, 0
  local lastPose = nil
  for _, entry in ipairs(opts.plan) do
    local ok, err = C.setMode(ctl, entry[1])
    assert(ok, err)
    for _ = 1, math.floor(entry[2] / SIM_DT + 0.5) do
      t = t + SIM_DT
      local pfX, pfY = frontOf(police)
      local stale = opts.staleFrom and t >= opts.staleFrom and t < opts.staleTo
      local trX, trY = rearOf(target)
      if not stale then
        lastPose = { rearX = trX, rearY = trY, fx = math.cos(target.h), fy = math.sin(target.h),
          vx = target.v * math.cos(target.h), vy = target.v * math.sin(target.h),
          length = target.dims.length, width = target.dims.width, yawRate = target.yawRate or 0, t = t }
      end
      local out = C.update(ctl, {
        police = { x = pfX, y = pfY, fx = math.cos(police.h), fy = math.sin(police.h),
          vx = police.v * math.cos(police.h), vy = police.v * math.sin(police.h), speed = police.v,
          yawRate = yawRate },
        target = lastPose, targetAge = lastPose and (t - lastPose.t) or nil,
      }, SIM_DT)
      -- police physics
      if out.drive then
        police.steer = C.slew(police.steer, out.steer, STEER_RATE, SIM_DT)
        local accel = out.throttle * 4.0 - out.brake * 8.0 - out.parkingbrake * 6.0 - 0.02 * police.v
        police.v = math.max(0, police.v + accel * SIM_DT)
      else
        police.steer = C.slew(police.steer, 0, STEER_RATE, SIM_DT)
      end
      local wheel = police.steer * truth * C.DEFAULTS.maxWheelAngle
      local prevH = police.h
      police.x = police.x + police.v * math.cos(police.h) * SIM_DT
      police.y = police.y + police.v * math.sin(police.h) * SIM_DT
      police.h = police.h + police.v / POLICE.wheelbase * math.tan(wheel) * SIM_DT
      yawRate = C.yawRate(prevH, police.h, SIM_DT)
      -- target follows its script
      local v, w = script(t, ctl)
      target.v, target.yawRate = v, w
      target.x = target.x + v * math.cos(target.h) * SIM_DT
      target.y = target.y + v * math.sin(target.h) * SIM_DT
      target.h = target.h + w * SIM_DT
      log[#log + 1] = { t = t, phase = entry[1].mode, label = entry.label or entry[1].mode, out = out,
        gap = boxGap(police, target), police = { v = police.v, h = police.h }, target = { h = target.h } }
    end
  end
  return ctl, log, police, target
end

local function rows(log, label, fromFraction)
  local list = {}
  for _, r in ipairs(log) do
    if r.label == label then list[#list + 1] = r end
  end
  local out = {}
  for i = math.floor(#list * (fromFraction or 0)) + 1, #list do out[#out + 1] = list[i] end
  return out
end

local function rms(list, field)
  local sum = 0
  for _, r in ipairs(list) do sum = sum + (r.out[field] or 0) ^ 2 end
  return math.sqrt(sum / math.max(#list, 1))
end

local function minGap(log)
  local g = math.huge
  for _, r in ipairs(log) do g = math.min(g, r.gap) end
  return g
end

---------------------------------------------------------------------------
-- pure helpers
---------------------------------------------------------------------------

describe("math helpers", function()
  it("clamps, wraps and normalises", function()
    expect(C.clamp(5, 0, 1)).toBe(1)
    expect(C.clamp(-5, 0, 1)).toBe(0)
    expect(C.wrapAngle(3 * math.pi)).toBeNear(math.pi, 1e-9)
    expect(C.wrapAngle(-3 * math.pi / 2)).toBeNear(math.pi / 2, 1e-9)
    local x, y, len = C.unit(3, 4)
    expect(x).toBeNear(0.6, 1e-12)
    expect(y).toBeNear(0.8, 1e-12)
    expect(len).toBeNear(5, 1e-12)
    expect({ C.unit(0, 0) }).toEqual({ 0, 0, 0 })
  end)

  it("slews without overshoot", function()
    expect(C.slew(0, 10, 2, 0.5)).toBeNear(1, 1e-12)
    expect(C.slew(0, -10, 2, 0.5)).toBeNear(-1, 1e-12)
    expect(C.slew(9.9, 10, 2, 0.5)).toBe(10)
  end)

  it("slows a profiled slew down before the target", function()
    expect(C.slewProfiled(0, 10, 2, 1, 0.5)).toBeNear(1, 1e-12)           -- far: full rate
    expect(C.slewProfiled(0, 0.5, 2, 1, 0.5)).toBeNear(0.5, 1e-12)        -- sqrt(2*1*0.5) = 1 m/s
    expect(C.slewProfiled(0, 2, 4, 1, 0.1)).toBeNear(0.2, 1e-12)          -- capped at sqrt(4) = 2 m/s
    expect(C.slewProfiled(0, -2, 4, 1, 0.1)).toBeNear(-0.2, 1e-12)
    expect(C.slewProfiled(3, 3, 4, 1, 0.1)).toBe(3)
  end)

  it("computes the curve heading feed-forward", function()
    -- 15 m behind the target's axle, turning left at 0.08 rad/s at 13.41 m/s: point right.
    local h = C.curveHeading(0.08, -10, 3.8, 1.2, 13.41, 3)
    expect(h).toBeNear(math.asin(0.08 * -15 / 13.41), 1e-12)
    expect(h < 0).toBe(true)
    expect(C.curveHeading(0, -10, 3.8, 1.2, 13.41, 3)).toBe(0)
    expect(C.curveHeading(nil, -10, 3.8, 1.2, 13.41, 3)).toBe(0)
    expect(C.curveHeading(5, -100, 0, 0, 0, 3)).toBeNear(-math.pi / 2, 1e-12) -- clamped, no NaN
  end)

  it("round-trips frames and puts left at +y", function()
    local fx, fy = C.unit(1, 2)
    local s, y = C.toFrame(7, -3, 1, 1, fx, fy)
    local wx, wy = C.fromFrame(s, y, 1, 1, fx, fy)
    expect(wx).toBeNear(7, 1e-9)
    expect(wy).toBeNear(-3, 1e-9)
    s, y = C.toFrame(-2, 5, 0, 0, 0, 1)
    expect(s).toBeNear(5, 1e-12)
    expect(y).toBeNear(2, 1e-12)
  end)

  it("computes yaw rate across the wrap and survives dt = 0", function()
    expect(C.yawRate(math.pi - 0.01, -math.pi + 0.01, 0.1)).toBeNear(0.2, 1e-9)
    expect(C.yawRate(0, 1, 0)).toBe(0)
    expect(C.yawRate(0, 1, nil)).toBe(0)
  end)

  it("knows finite numbers", function()
    expect(C.isFinite(1)).toBe(true)
    expect(C.isFinite(0 / 0)).toBe(false)
    expect(C.isFinite(math.huge)).toBe(false)
    expect(C.isFinite("1")).toBe(false)
  end)
end)

describe("telemetry encoding", function()
  it("keeps numbers, booleans and identifier strings only", function()
    local text = C.encode({ a = 1.5, b = true, mode = "holdBeside", bad = "x); os.exit()", nan = 0 / 0,
      inf = math.huge, nested = { 1 }, ["not a key"] = 1, [3] = 4 })
    expect(text).toBe('{a=1.5,b=true,mode="holdBeside"}')
    local chunk = assert(loadstring("return " .. text))
    expect(chunk().mode).toBe("holdBeside")
    expect(C.encode(nil)).toBe("{}")
  end)
end)

describe("pid", function()
  it("combines P, I and D and clamps", function()
    local pid = C.newPid({ kp = 1, ki = 0.5, kd = 0.1, outMin = -2, outMax = 2 })
    expect(C.pidStep(pid, 1, 0.1)).toBeNear(1.05, 1e-9)
    expect(C.pidStep(pid, 1, 0.1)).toBeNear(1.1, 1e-9)
    expect(C.pidStep(pid, 100, 0.1)).toBe(2)
    expect(C.pidStep(C.newPid({ kp = 2 }), 1, 0)).toBe(2)
  end)

  it("limits and conditions the integral (anti-windup)", function()
    local pid = C.newPid({ kp = 0, ki = 1, iLimit = 0.3 })
    for _ = 1, 100 do C.pidStep(pid, 1, 0.1) end
    expect(C.pidStep(pid, 0, 0.1)).toBeNear(0.3, 1e-9)
    local sat = C.newPid({ kp = 1, ki = 1, iLimit = 10, outMin = -0.6, outMax = 0.7 })
    for _ = 1, 100 do C.pidStep(sat, -5, 0.1) end
    expect(sat.integral).toBeNear(0, 1e-9)
    C.pidReset(pid)
    expect(pid.integral).toBe(0)
  end)

  it("preloads for a bumpless start", function()
    local pid = C.newPid({ kp = 0.4, ki = 0.3, iLimit = 0.3, outMin = -0.6, outMax = 0.7 })
    C.pidPreload(pid, 0.2, 0.1)
    expect(C.pidStep(pid, 0.1, 1e-6)).toBeNear(0.2, 1e-4)
    C.pidPreload(pid, -0.6, 0) -- beyond the integral limit: as close as allowed
    expect(pid.ki * pid.integral).toBeNear(-0.3, 1e-9)
    local p = C.newPid({ kp = 1 })
    C.pidPreload(p, 0.5, 0)
    expect(p.integral).toBe(0)
  end)
end)

describe("geometry and laws", function()
  it("derives the beside offset from both widths plus the gap (M0 bug 3)", function()
    expect(C.besideOffset(2.23, 2.23, 0.5)).toBeNear(2.73, 1e-12)
    expect(C.besideOffset(1.8, 2.2, 0.5)).toBeNear(2.5, 1e-12)
    expect(C.besideOffset(2.23, 2.23, 0.5) > 2.2).toBe(true)
  end)

  it("steers towards the lateral error and feeds forward the target's yaw rate", function()
    local cfg = C.new().cfg
    expect(C.lateralWheelAngle(cfg, 0, 0, 13, 0)).toBeNear(0, 1e-12)
    expect(C.lateralWheelAngle(cfg, 1, 0, 13, 0) > 0).toBe(true)
    expect(C.lateralWheelAngle(cfg, -1, 0, 13, 0) < 0).toBe(true)
    expect(C.lateralWheelAngle(cfg, 0, 0, 13, 0.1) > 0).toBe(true)
    local heading = math.asin(cfg.maxLateralSpeed / 13)
    expect(C.lateralWheelAngle(cfg, 100, 0, 13, 0))
      .toBeNear(math.atan(cfg.wheelbase * cfg.headingKpLat * heading / 13), 1e-9)
    expect(C.headingHoldWheelAngle(cfg, 0.1, 10) > 0).toBe(true)
    expect(C.headingHoldWheelAngle(cfg, 2 * math.pi, 10)).toBeNear(0, 1e-9)
  end)

  it("decides the steering sign from the probe", function()
    expect({ C.decideSteerSign(-0.08, 0.08, 0.02, -1) }).toEqual({ -1, true })
    expect({ C.decideSteerSign(0.08, -0.08, 0.02, -1) }).toEqual({ 1, true })
    expect({ C.decideSteerSign(0.005, 0, 0.02, -1) }).toEqual({ -1, false })
    expect({ C.decideSteerSign(nil, 0, 0.02, -1) }).toEqual({ -1, false })
  end)

  it("uses the parking brake instead of the brake at standstill", function()
    local cfg = C.new().cfg
    expect({ C.standstillPedals(cfg, 0.2, 0, 0.6) }).toEqual({ 0, 0, 1 })
    expect({ C.standstillPedals(cfg, 10, 0, 0.4) }).toEqual({ 0, 0.4, 0 })
    expect({ C.standstillPedals(cfg, 0.2, 0.5, 0) }).toEqual({ 0.5, 0, 0 })
  end)
end)

describe("setpoint routing", function()
  local cfg = C.new().cfg
  local own = { length = 4.9, width = 2.0 }
  local function view(s, y) return { s = s, y = y, length = 4.6, width = 1.9 } end
  local besideY = C.besideOffset(1.9, 2.0, cfg.lateralGap)

  it("moves out to the side before moving alongside", function()
    local s, y = C.pathSetpoints(cfg, -10, 0, 1.0, besideY, view(-10, 0), own, 1)
    expect(y).toBeNear(1.0, 1e-9)       -- lateral slew 1 m/s
    expect(s).toBeNear(-7, 1e-9)        -- forward only up to the clearance edge (-2), 3 m/s
    s = C.pathSetpoints(cfg, -2, 0.5, 1.0, besideY, view(-2, 0.5), own, 1)
    expect(s).toBe(-2)                  -- held at the edge until out
  end)

  it("drops back before moving in line", function()
    local s, y = C.pathSetpoints(cfg, 1.0, besideY, -10, 0, view(1.0, besideY), own, 0.5)
    -- 3 m to the edge: the setpoint already slows to stop there (sqrt(2 * decel * 3) m/s).
    expect(s).toBeNear(1.0 - math.sqrt(2 * cfg.setpointDecel * 3) * 0.5, 1e-9)
    local clear = (1.9 + 2.0) / 2 + cfg.lateralGap / 2
    expect(y).toBeNear(clear + cfg.pathTolerance, 1e-9) -- only in to the pass line
    s, y = C.pathSetpoints(cfg, -2, clear, -10, 0, view(-2, clear), own, 0.5)
    expect(y).toBeNear(clear - 0.5, 1e-9) -- clear lengthways: now it may come in
    expect(s).toBeNear(-3.5, 1e-9)
  end)

  it("waits for the car before taking the next step", function()
    -- Setpoint already out, but the car still in line: s stays at the edge.
    local s = C.pathSetpoints(cfg, -2, besideY, 1.0, besideY, view(-2, 0.3), own, 1)
    expect(s).toBe(-2)
  end)

  it("passes on the left when it starts ahead in the target's lane", function()
    local s, y = C.pathSetpoints(cfg, 20, 0, -10, 0, view(20, 0), own, 1)
    expect(y > 0).toBe(true)
    expect(s >= 4.6 + 4.9 + cfg.longClearance).toBe(true)
  end)

  it("switches sides behind the target", function()
    local s, y = C.pathSetpoints(cfg, 1.0, besideY, 1.0, -besideY, view(1.0, besideY), own, 1)
    expect(s < 1.0).toBe(true)          -- backing out lengthways first ...
    expect(y > 0).toBe(true)            -- ... still on the left
    for _ = 1, 20 do s, y = C.pathSetpoints(cfg, s, y, 1.0, -besideY, view(s, y), own, 0.1) end
    expect(s).toBeNear(-2, 1e-9)        -- reaches the edge behind the target and stops there
    expect(y > 0).toBe(true)
  end)
end)

describe("commands and configuration", function()
  it("normalises commands and refuses bad ones", function()
    expect(C.normalizeCommand({ mode = "holdBeside", side = "right", along = 1 }))
      .toEqual({ mode = "holdBeside", side = -1, along = 1 })
    expect(C.normalizeCommand({ mode = "follow", side = 1 }).side).toBe(1)
    expect(C.normalizeCommand({ mode = "fly" })).toBeNil()
    expect(select(2, C.normalizeCommand({ mode = "fly" }))).toContain("unknown mode")
    expect(C.normalizeCommand({ mode = "follow", gap = 0 })).toBeNil()
    expect(C.normalizeCommand({ mode = "follow", gap = 0 / 0 })).toBeNil()
    expect(C.normalizeCommand({ mode = "follow", speedCap = -1 })).toBeNil()
    expect(C.normalizeCommand({ mode = "holdBeside", side = "up" })).toBeNil()
    expect(C.normalizeCommand("follow")).toBeNil()
  end)

  it("applies overrides of the right type only, without touching the defaults", function()
    local ctl = C.new({ followGap = 15, steerProbe = false, maxSpeed = "fast", nope = 1, lateralGap = 0 / 0 })
    expect(ctl.cfg.followGap).toBe(15)
    expect(ctl.cfg.steerProbe).toBe(false)
    expect(ctl.cfg.maxSpeed).toBe(C.DEFAULTS.maxSpeed)
    expect(ctl.ignoredOverrides).toEqual({ "lateralGap", "maxSpeed", "nope" })
    expect(C.DEFAULTS.followGap).toBe(10.0)
    expect(ctl.probe.state).toBe("skipped")
  end)

  it("validates its own dimensions", function()
    local ctl = C.new()
    expect(C.setOwnDims(ctl, { length = 5.2, width = 2.2, front = 1.4 })).toBe(true)
    expect(ctl.own.width).toBe(2.2)
    expect(C.setOwnDims(ctl, { length = 500, width = 0 / 0 })).toBe(false)
    expect(ctl.own.length).toBe(5.2)
    expect(ctl.own.front).toBeNear(2.6, 1e-12)
  end)

  it("keeps the mode when a command is refused, and does nothing in idle", function()
    local ctl = C.new()
    expect(C.setMode(ctl, { mode = "follow" })).toBe(true)
    local ok, err = C.setMode(ctl, { mode = "warp" })
    expect(ok).toBe(false)
    expect(err).toContain("warp")
    expect(ctl.mode).toBe("follow")
    C.setMode(ctl, { mode = "idle" })
    local out = C.update(ctl, { police = { x = 0, y = 0, fx = 1, fy = 0, vx = 0, vy = 0 } }, 0.02)
    expect(out.drive).toBe(false)
    C.setMode(ctl, { mode = "aiTraffic" })
    expect(C.update(ctl, { police = { x = 0, y = 0, fx = 1, fy = 0, vx = 0, vy = 0 } }, 0.02).drive).toBe(false)
  end)

  it("ignores bad time steps", function()
    local ctl = C.new()
    C.setMode(ctl, { mode = "stop" })
    local inp = { police = { x = 0, y = 0, fx = 1, fy = 0, vx = 10, vy = 0 } }
    expect(C.update(ctl, inp, 0).drive).toBe(false)
    expect(C.update(ctl, inp, 0 / 0).drive).toBe(false)
    expect(C.update(ctl, inp, 5).drive).toBe(true) -- integrated as MAX_STEP_DT
    expect(ctl.modeTime).toBeNear(0.25, 1e-12)
  end)
end)

---------------------------------------------------------------------------
-- closed loop
---------------------------------------------------------------------------

describe("steering probe (closed loop)", function()
  local plan = { { { mode = "follow" }, 12 } }

  it("confirms negative = left", function()
    local ctl, log = simulate({ plan = plan, truth = -1 })
    expect(ctl.probe.state).toBe("done")
    expect(ctl.inputForLeft).toBe(-1)
    expect(rms(rows(log, "follow", 0.6), "lateralError") < 0.1).toBe(true)
  end)

  it("detects positive = left and still holds position", function()
    local ctl, log = simulate({ plan = plan, truth = 1 })
    expect(ctl.probe.state).toBe("done")
    expect(ctl.inputForLeft).toBe(1)
    expect(rms(rows(log, "follow", 0.6), "lateralError") < 0.1).toBe(true)
  end)

  it("is skipped when the sign is known or probing is off", function()
    local ctl, log = simulate({ plan = plan, known = -1 })
    expect(ctl.probe.state).toBe("known")
    local maxProbeSteer = 0
    for i = 1, 60 do maxProbeSteer = math.max(maxProbeSteer, math.abs(log[i].out.steer)) end
    expect(maxProbeSteer < C.DEFAULTS.probeSteer).toBe(true)
    local off = simulate({ plan = plan, overrides = { steerProbe = false } })
    expect(off.probe.state).toBe("skipped")
    expect(off.inputForLeft).toBe(-1)
  end)

  it("waits for speed, and gives up after the attempt limit when the car does not turn", function()
    local ctl = C.new()
    C.setMode(ctl, { mode = "matchSpeed" })
    local function step(speed)
      return C.update(ctl, {
        police = { x = -10, y = 0, fx = 1, fy = 0, vx = speed, vy = 0, speed = speed, yawRate = 0 },
        target = { rearX = 0, rearY = 0, fx = 1, fy = 0, vx = speed, vy = 0, length = 4.6, width = 1.9 },
        targetAge = 0,
      }, 0.02)
    end
    for _ = 1, 50 do step(2) end
    expect(ctl.probe.state).toBe("pending")
    for _ = 1, 400 do step(10) end -- yaw never responds: inconclusive, retried, then settled
    expect(ctl.probe.attempts).toBe(C.DEFAULTS.probeMaxAttempts)
    expect(C.steerSignSettled(ctl)).toBe(true)
    expect(ctl.inputForLeft).toBe(-1)
  end)
end)

describe("modes (closed loop)", function()
  it("follow converges to the gap and the centre line", function()
    local _, log = simulate({ known = -1, plan = { { { mode = "follow", gap = 8 }, 20 } } })
    local steady = rows(log, "follow", 0.6)
    expect(rms(steady, "lateralError") < 0.05).toBe(true)
    expect(rms(steady, "gapError") < 0.2).toBe(true)
  end)

  it("follow uses the configured gap by default", function()
    local _, log = simulate({ known = -1, overrides = { followGap = 14 }, plan = { { { mode = "follow" }, 20 } } })
    local last = log[#log].out
    expect(last.gapError).toBeNear(0, 0.2)
    expect(last.s).toBeNear(-14, 0.2)
  end)

  it("holdBeside converges on both sides with a width-based offset", function()
    for _, side in ipairs({ "left", "right" }) do
      local ctl, log = simulate({ known = -1, plan = { { { mode = "holdBeside", side = side }, 25 } } })
      local steady = rows(log, "holdBeside", 0.7)
      expect(rms(steady, "lateralError") < 0.05).toBe(true)
      expect(rms(steady, "gapError") < 0.2).toBe(true)
      local expected = C.besideOffset(TARGET.width, POLICE.width, ctl.cfg.lateralGap)
      local last = log[#log].out
      expect(math.abs(last.y)).toBeNear(expected, 0.05)
      expect(last.y > 0).toBe(side == "left")
      expect(last.s).toBeNear(ctl.cfg.rearAxleFraction * TARGET.length, 0.2)
      expect(minGap(log) > 0.2).toBe(true)
    end
  end)

  it("holdBeside honours along and a custom lateral gap", function()
    local ctl, log = simulate({ known = -1, overrides = { lateralGap = 1.0 },
      plan = { { { mode = "holdBeside", along = 3.0 }, 25 } } })
    local last = log[#log].out
    expect(last.s).toBeNear(3.0, 0.2)
    expect(last.y).toBeNear(C.besideOffset(TARGET.width, POLICE.width, 1.0), 0.05)
    expect(ctl.cfg.lateralGap).toBe(1.0)
  end)

  it("holdBeside takes a side clearance on the command (a unit that pulls alongside to fire)", function()
    local _, log = simulate({ known = -1, plan = { { { mode = "holdBeside", along = 3.0, gap = 1.6 }, 25 } } })
    local last = log[#log].out
    expect(last.y).toBeNear(C.besideOffset(TARGET.width, POLICE.width, 1.6), 0.05)
  end)

  it("matchSpeed matches speed and heading without position control", function()
    local police = carWithFront(POLICE, -30, 3.5, 0, 9)
    local _, log, p, target = simulate({ known = -1, police = police, plan = { { { mode = "matchSpeed" }, 15 } } })
    expect(p.v).toBeNear(MPH30, 0.1)
    expect(p.h).toBeNear(target.h, 0.01)
    expect(log[#log].out.y).toBeNear(3.5, 0.3) -- kept its own lane
  end)

  it("matchSpeed turns with the target on a curve", function()
    local police = carWithFront(POLICE, -30, 3.5, 0, MPH30)
    local _, _, p, target = simulate({ known = -1, police = police,
      targetScript = function(t) return MPH30, t > 3 and 0.1 or 0 end,
      plan = { { { mode = "matchSpeed" }, 12 } } })
    expect(C.wrapAngle(p.h - target.h)).toBeNear(0, 0.03)
  end)

  it("follow holds position on a curve (yaw-rate feed-forward)", function()
    local _, log = simulate({ known = -1,
      targetScript = function(t) return MPH30, t > 8 and 0.08 or 0 end, -- ~170 m radius
      plan = { { { mode = "follow" }, 25 } } })
    local steady = rows(log, "follow", 0.7)
    expect(rms(steady, "lateralError") < 0.15).toBe(true)
    expect(rms(steady, "gapError") < 0.3).toBe(true)
  end)

  -- First in-game run: follow aborted on "lateral" 4 s into a curve, because the target
  -- frame swings sideways by gap * turn angle. Follow now drives the target's trail.
  it("follow drives the target's path through a 90 degree city turn", function()
    local v = 9.0
    local turnRate = v / 25 -- 25 m radius, left
    local turnEnd = 6 + (math.pi / 2) / turnRate
    local _, log, _, target = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, v), police = carWithFront(POLICE, -TARGET.length - 25, 0, 0, v),
      targetScript = function(t) return v, (t > 6 and t < turnEnd) and turnRate or 0 end,
      plan = { { { mode = "follow", gap = 12 }, 30 } } })
    expect(log[#log].out.aborted).toBe(false)
    local worst = 0
    for _, row in ipairs(log) do
      worst = math.max(worst, math.abs(row.out.lateralError or 0))
    end
    expect(worst < 1.0).toBe(true)
    expect(C.wrapAngle(target.h - math.pi / 2)).toBeNear(0, 0.01)
    local last = log[#log].out
    expect(last.gapError).toBeNear(0, 0.3)
    expect(last.lateralError).toBeNear(0, 0.1)
  end)

  it("follow takes an S-bend and a right turn without aborting", function()
    local v = 11.0
    local function script(t)
      if t > 4 and t < 7 then return v, 0.25 end
      if t > 7 and t < 10 then return v, -0.25 end
      if t > 13 and t < 18 then return v, -0.3 end
      return v, 0
    end
    local _, log = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, v), police = carWithFront(POLICE, -TARGET.length - 14, 0.5, 0, v),
      targetScript = script, plan = { { { mode = "follow", gap = 12 }, 28 } } })
    expect(log[#log].out.aborted).toBe(false)
    local steady = rows(log, "follow", 0.25)
    expect(rms(steady, "lateralError") < 0.4).toBe(true)
    expect(minGap(log) > 0.2).toBe(true)
  end)

  -- Run 5 retest: a car placed behind the player, who then turned before follow started,
  -- began 20 m off the trail and aborted at once. The trail now starts at the police car.
  it("follow starts cleanly when the target has turned since the car was placed", function()
    local v = 8.0
    local target = carWithFront(TARGET, 0, 0, math.pi / 2, v) -- now heading north
    local police = carWithFront(POLICE, -30, -4, 0, 0)        -- still facing east, standing
    local _, log = simulate({ known = -1, target = target, police = police,
      targetScript = function() return v, 0 end, plan = { { { mode = "follow", gap = 12 }, 30 } } })
    local worst = 0
    for _, row in ipairs(log) do worst = math.max(worst, math.abs(row.out.lateralError or 0)) end
    expect(worst < 1.5).toBe(true)
    expect(log[#log].out.aborted).toBe(false)
    expect(log[1].out.lateralError).toBeNear(0, 0.5)
    local last = log[#log].out
    expect(last.gapError).toBeNear(0, 0.5)
    expect(last.lateralError).toBeNear(0, 0.2)
  end)

  it("follow slows for a tight curve even while closing the gap", function()
    local v, r = 14.0, 30
    local _, log = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, v), police = carWithFront(POLICE, -TARGET.length - 30, 0, 0, v),
      targetScript = function(t) return v, (t > 3 and t < 3 + (math.pi / 2) * r / v) and v / r or 0 end,
      plan = { { { mode = "follow", gap = 12 }, 20 } } })
    expect(log[#log].out.aborted).toBe(false)
    local capped = false
    for _, row in ipairs(log) do
      if row.out.speedCmd and row.out.speedCmd < math.sqrt(5.0 * r) + 0.5 then capped = true end
    end
    expect(capped).toBe(true)
  end)

  it("holdBeside holds its slot on a curve, on the inside and the outside", function()
    for _, side in ipairs({ "left", "right" }) do
      local ctl, log = simulate({ known = -1,
        targetScript = function(t) return MPH30, t > 10 and 0.08 or 0 end,
        plan = { { { mode = "holdBeside", side = side }, 30 } } })
      local steady = rows(log, "holdBeside", 0.75)
      expect(rms(steady, "lateralError") < 0.15).toBe(true)
      expect(rms(steady, "gapError") < 0.3).toBe(true)
      expect(ctl.aborted).toBe(false)
      expect(minGap(log) > 0.2).toBe(true)
    end
  end)

  it("follow is stable at the default speed cap", function()
    -- Stability at speed, not closing speed: only 1 m/s of headroom is left under the cap,
    -- so the car starts near its slot (2 m short of the gap, 0.5 m off the centre line).
    local v = C.DEFAULTS.maxSpeed - 1
    local target = carWithFront(TARGET, 0, 0, 0, v)
    local police = carWithFront(POLICE, -TARGET.length - 15 - 2, 0.5, 0, v)
    local _, log = simulate({ known = -1, target = target, police = police,
      targetScript = function() return v, 0 end, plan = { { { mode = "follow", gap = 15 }, 20 } } })
    local steady = rows(log, "follow", 0.6)
    expect(rms(steady, "lateralError") < 0.05).toBe(true)
    expect(rms(steady, "gapError") < 0.3).toBe(true)
    for _, r in ipairs(log) do
      expect(r.out.speedCmd <= C.DEFAULTS.maxSpeed).toBe(true)
    end
  end)

  it("closes a large gap no faster than the speed cap allows", function()
    local v = C.DEFAULTS.maxSpeed - 1
    local target = carWithFront(TARGET, 0, 0, 0, v)
    local police = carWithFront(POLICE, -TARGET.length - 35, 0, 0, v)
    local _, log, p = simulate({ known = -1, target = target, police = police,
      targetScript = function() return v, 0 end, plan = { { { mode = "follow", gap = 15 }, 10 } } })
    expect(p.v < C.DEFAULTS.maxSpeed + 0.2).toBe(true)
    expect(log[#log].out.gapError > 5).toBe(true) -- 20 m at <= 1 m/s: still closing
    expect(log[#log].out.gapError < 20).toBe(true)
  end)

  it("never asks for more than the speed cap", function()
    local _, log, p = simulate({ known = -1, targetScript = function() return 20, 0 end,
      plan = { { { mode = "follow", speedCap = 12 }, 20 } } })
    expect(p.v < 12.2).toBe(true)
    expect(log[#log].out.speedCmd <= 12).toBe(true)
  end)

  it("stop brakes in a straight line, then holds the parking brake", function()
    local ctl, log, p = simulate({ known = -1, plan = { { { mode = "follow" }, 5 }, { { mode = "stop" }, 6 } } })
    expect(p.v).toBe(0)
    local last = log[#log].out
    expect(last.parkingbrake).toBe(1)
    expect(last.brake).toBe(0)
    expect(last.throttle).toBe(0)
    expect(ctl.parked).toBe(true)
    local stops = rows(log, "stop")
    expect(math.abs(C.wrapAngle(p.h - stops[1].police.h)) < 0.01).toBe(true)
  end)

  it("stop needs no target", function()
    local ctl = C.new()
    C.setMode(ctl, { mode = "stop" })
    local out = C.update(ctl, { police = { x = 0, y = 0, fx = 1, fy = 0, vx = 10, vy = 0 } }, 0.02)
    expect(out.drive).toBe(true)
    expect(out.stale).toBe(false)
    expect(out.brake > 0).toBe(true)
  end)
end)

describe("transitions (closed loop)", function()
  local plan = {
    { { mode = "follow" }, 12, label = "follow1" },
    { { mode = "holdBeside", side = "left" }, 14, label = "beside" },
    { { mode = "follow", gap = 12 }, 14, label = "follow2" },
    { { mode = "holdBeside", side = "right" }, 16, label = "right" },
    { { mode = "holdBeside", side = "left" }, 20, label = "left" },
    { { mode = "matchSpeed" }, 6, label = "match" },
    { { mode = "follow" }, 12, label = "follow3" },
    { { mode = "stop" }, 6, label = "stop" },
  }

  it("never steps the steering, the pedal or the setpoints", function()
    local ctl, log = simulate({ known = -1, plan = plan })
    local cfg = ctl.cfg
    local eps = 1e-9
    for i = 2, #log do
      local a, b = log[i - 1].out, log[i].out
      expect(math.abs(b.leftCmd - a.leftCmd) <= cfg.steerSlewRate * SIM_DT + eps).toBe(true)
      local pa, pb = a.throttle - a.brake, b.throttle - b.brake
      if a.parkingbrake == 0 and b.parkingbrake == 0 then
        expect(math.abs(pb - pa) <= cfg.pedalSlewRate * SIM_DT + cfg.brakeDeadband + eps).toBe(true)
      end
      if a.sDes and b.sDes then
        -- Switching into or out of follow re-expresses the setpoints in the trail frame,
        -- which agrees with the target frame to within millimetres here.
        local frameEps = 1e-3
        expect(math.abs(b.sDes - a.sDes) <= cfg.longitudinalSlewRate * SIM_DT + frameEps).toBe(true)
        expect(math.abs(b.yDes - a.yDes) <= cfg.lateralSlewRate * SIM_DT + frameEps).toBe(true)
      end
    end
  end)

  it("routes around the target: no contact through every change", function()
    local ctl, log = simulate({ known = -1, plan = plan })
    expect(ctl.aborted).toBe(false)
    expect(minGap(log) > 0.2).toBe(true)
    -- And each position mode still reached its goal.
    for _, label in ipairs({ "beside", "follow2", "right", "left" }) do
      local last = rows(log, label)
      last = last[#last].out
      expect(math.abs(last.lateralError) < 0.1).toBe(true)
      expect(math.abs(last.gapError) < 0.4).toBe(true)
    end
  end)

  it("lets the target pass when commanded to follow from ahead in its lane", function()
    local police = carWithFront(POLICE, 18, 0, 0, MPH30)
    local ctl, log = simulate({ known = -1, police = police, plan = { { { mode = "follow" }, 35 } } })
    expect(ctl.aborted).toBe(false)
    expect(minGap(log) > 0.2).toBe(true)
    local last = log[#log].out
    expect(last.gapError).toBeNear(0, 0.3)
    expect(last.lateralError).toBeNear(0, 0.1)
  end)
end)

describe("safety", function()
  local function inputAt(speed, lateral, targetAge, longitudinal)
    return {
      police = { x = longitudinal or -5, y = lateral, fx = 1, fy = 0, vx = speed, vy = 0, speed = speed },
      target = { rearX = 0, rearY = 0, fx = 1, fy = 0, vx = speed, vy = 0, length = 4.6, width = 1.9 },
      targetAge = targetAge or 0,
    }
  end

  it("brakes on a stale target, resumes when it is fresh, aborts when it is lost", function()
    local ctl, log = simulate({ known = -1, staleFrom = 10, staleTo = 11.2,
      plan = { { { mode = "follow" }, 20 } } })
    local staleRows, braking = 0, true
    for _, r in ipairs(log) do
      if r.out.stale then
        staleRows = staleRows + 1
        if r.t > 10.9 then braking = braking and r.out.brake > 0 and r.out.throttle == 0 end
      end
    end
    expect(staleRows > 0).toBe(true)
    expect(braking).toBe(true)
    expect(ctl.aborted).toBe(false)
    expect(math.abs(log[#log].out.gapError) < 0.5).toBe(true)

    local lost = simulate({ known = -1, staleFrom = 10, staleTo = 99, plan = { { { mode = "follow" }, 16 } } })
    expect(lost.aborted).toBe(true)
    expect(lost.abortReason).toBe("targetLost")
    expect(lost.mode).toBe("stop")
  end)

  it("treats a missing target as stale", function()
    local ctl = C.new()
    C.setMode(ctl, { mode = "follow" })
    local out = C.update(ctl, { police = { x = 0, y = 0, fx = 1, fy = 0, vx = 10, vy = 0 } }, 0.02)
    expect(out.stale).toBe(true)
  end)

  it("aborts on sustained overspeed only", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    local fast = C.DEFAULTS.maxSpeed + C.DEFAULTS.overspeedMargin + 1
    C.update(ctl, inputAt(fast, 0), 1.0)
    expect(ctl.aborted).toBe(false)
    C.update(ctl, inputAt(10, 0), 0.1) -- dips below: the timer restarts
    for _ = 1, 9 do C.update(ctl, inputAt(fast, 0), 0.25) end
    expect(ctl.aborted).toBe(true)
    expect(ctl.abortReason).toBe("overspeed")
    local out = C.update(ctl, inputAt(fast, 0), 0.1)
    expect(out.aborted).toBe(true)
    expect(out.mode).toBe("stop")
    expect(out.throttle).toBe(0)
  end)

  it("aborts as stuck when it pushes without moving", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    local inp = {
      police = { x = -30, y = 0, fx = 1, fy = 0, vx = 0, vy = 0, speed = 0 },
      target = { rearX = 0, rearY = 0, fx = 1, fy = 0, vx = 10, vy = 0, length = 4.6, width = 1.9 },
      targetAge = 0,
    }
    for _ = 1, 150 do C.update(ctl, inp, 0.02) end -- 3.0 s: not yet
    expect(ctl.aborted).toBe(false)
    for _ = 1, 25 do C.update(ctl, inp, 0.02) end
    expect(ctl.abortReason).toBe("stuck")
    expect(ctl.mode).toBe("stop")
  end)

  it("does not call a car stuck while it gets moving", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    local v = 0
    for _ = 1, 400 do
      v = math.min(v + 0.02 * 2.0, 12) -- a slow car: 2 m/s^2
      C.update(ctl, {
        police = { x = -30, y = 0, fx = 1, fy = 0, vx = v, vy = 0, speed = v },
        target = { rearX = 0, rearY = 0, fx = 1, fy = 0, vx = 10, vy = 0, length = 4.6, width = 1.9 },
        targetAge = 0,
      }, 0.02)
    end
    expect(ctl.aborted).toBe(false)
  end)

  it("aborts when the lateral position is lost for a while", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    C.update(ctl, inputAt(13, 0), 0.02)  -- latch the setpoint on the centre line
    ctl.yDes = 0
    for _ = 1, 3 do C.update(ctl, inputAt(13, 6), 0.25) end
    expect(ctl.aborted).toBe(false)
    for _ = 1, 4 do C.update(ctl, inputAt(13, 6), 0.25) end
    expect(ctl.abortReason).toBe("lateral")
    expect(type(ctl.abortDetail.err)).toBe("number")
  end)

  it("aborts on contact", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    local out = C.update(ctl, inputAt(13, 0.2, 0, 2.0), 0.02) -- front bumper 2 m into the target
    expect(out.aborted).toBe(true)
    expect(out.abortReason).toBe("contact")
  end)

  it("a new command clears an abort", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    C.update(ctl, inputAt(13, 0.2, 0, 2.0), 0.02)
    expect(ctl.aborted).toBe(true)
    C.setMode(ctl, { mode = "follow" })
    expect(ctl.aborted).toBe(false)
    expect(ctl.abortReason).toBeNil()
  end)
end)

describe("release and teleports", function()
  it("brakes to a standstill, parks, then reports released and goes idle", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    expect(C.release(ctl)).toBe("stop")
    local speed, released = 12, false
    for _ = 1, 600 do
      local out = C.update(ctl, { police = { x = 0, y = 0, fx = 1, fy = 0, vx = speed, vy = 0, speed = speed } },
        1 / 60)
      speed = math.max(0, speed - out.brake * 8 / 60 - out.parkingbrake * 6 / 60)
      if out.released then
        released = true
        expect(out.parkingbrake).toBe(1)
        break
      end
    end
    expect(released).toBe(true)
    expect(ctl.mode).toBe("idle")
    expect(ctl.parked).toBe(true)
    local idle = C.new()
    expect(C.release(idle)).toBe("idle")
  end)

  it("releases out of aiTraffic through a stop too", function()
    local ctl = C.new()
    C.setMode(ctl, { mode = "aiTraffic" })
    expect(C.release(ctl)).toBe("stop")
  end)

  it("re-latches the setpoints after a teleport", function()
    local ctl = C.new({ steerProbe = false })
    C.setMode(ctl, { mode = "follow" })
    local inp = {
      police = { x = -20, y = 1, fx = 1, fy = 0, vx = 13, vy = 0, speed = 13 },
      target = { rearX = 0, rearY = 0, fx = 1, fy = 0, vx = 13, vy = 0, length = 4.6, width = 1.9 },
      targetAge = 0,
    }
    C.update(ctl, inp, 0.02)
    C.onTeleport(ctl)
    expect(ctl.sDes).toBeNil()
    inp.police.x, inp.police.y = -40, 3
    local out = C.update(ctl, inp, 0.02)
    -- Follow restarts its trail at the car's new position: a straight leg to the target.
    expect(out.sDes).toBeNear(-math.sqrt(40 * 40 + 3 * 3), 0.1)
    expect(out.yDes).toBeNear(0, 0.05)
  end)
end)

describe("follow trail", function()
  it("stores points at the spacing and always ends at the newest sample", function()
    local tr = C.newTrail()
    for i = 0, 50 do C.trailPush(tr, i * 0.25, 0, 1.0, 250) end
    expect(tr.x[tr.n]).toBeNear(12.5, 1e-9)
    expect(tr.arc[tr.n]).toBeNear(12.5, 1e-9)
    expect(tr.n).toBe(14) -- 0, 1, ..., 12 and the newest 12.5
  end)

  it("drops points far behind the target", function()
    local tr = C.newTrail()
    for i = 0, 600 do C.trailPush(tr, i, 0, 1.0, 100) end
    expect(tr.arc[tr.n] - tr.arc[1] <= 100 + 16 + 1e-9).toBe(true)
    expect(tr.x[tr.n]).toBe(600)
  end)

  it("projects a point: arc behind the target, side, heading", function()
    local tr = C.newTrail()
    for i = 0, 20 do C.trailPush(tr, i, 0, 1.0, 250) end
    local p = C.trailProject(tr, 5, 1.5, 3)
    expect(p.s).toBeNear(-15, 1e-9)
    expect(p.y).toBeNear(1.5, 1e-9)
    expect(p.fx).toBeNear(1, 1e-9)
    local behind = C.trailProject(tr, -10, -2, 3) -- before the first point: extended backwards
    expect(behind.s).toBeNear(-30, 1e-9)
    expect(behind.y).toBeNear(-2, 1e-9)
  end)

  it("measures the curvature of a circle", function()
    local tr, r = C.newTrail(), 30
    for i = 0, 60 do
      local a = i / r
      C.trailPush(tr, r * math.sin(a), r - r * math.cos(a), 1.0, 250) -- left turn from the origin
    end
    local a = 30 / r
    local p = C.trailProject(tr, r * math.sin(a), r - r * math.cos(a), 3)
    expect(p.curvature).toBeNear(1 / r, 0.002)
    expect(p.y).toBeNear(0, 0.01)
  end)

  it("returns nil until the trail has a segment", function()
    local tr = C.newTrail()
    expect(C.trailProject(tr, 0, 0, 3)).toBe(nil)
    C.trailPush(tr, 0, 0, 1.0, 250)
    expect(C.trailProject(tr, 0, 0, 3)).toBe(nil)
  end)
end)

describe("follow trail window", function()
  it("stays on the part of the trail it was on when the trail loops back past it", function()
    local tr = C.newTrail()
    for i = 0, 40 do C.trailPush(tr, i, 0, 1.0, 250) end          -- east 40 m
    for i = 1, 40 do C.trailPush(tr, 40 - i, 6, 1.0, 250) end     -- then back west, 6 m north
    -- A point 4 m north of the first leg is nearer the return leg (2 m, to its left as it
    -- heads west) than its own (4 m).
    local global = C.trailProject(tr, 10, 4, 3)
    expect(global.y).toBeNear(2, 1e-6)
    expect(global.arc > 40).toBe(true)
    local windowed = C.trailProject(tr, 10, 4, 3, 0, 30)
    expect(windowed.y).toBeNear(4, 1e-6)
    expect(windowed.arc).toBeNear(10, 1e-6)
  end)

  it("finds the sharpest curve ahead", function()
    local tr = C.newTrail()
    for i = 0, 30 do C.trailPush(tr, i, 0, 1.0, 250) end
    local r = 20
    for i = 1, 31 do
      local a = i / r
      C.trailPush(tr, 30 + r * math.sin(a), r - r * math.cos(a), 1.0, 250)
    end
    expect(C.trailMaxCurvature(tr, 0, 10, 3)).toBeNear(0, 1e-6)
    expect(C.trailMaxCurvature(tr, 20, 25, 3)).toBeNear(1 / r, 0.01)
  end)
end)

describe("steering limit", function()
  it("allows more lock at walking pace than at road speed", function()
    local cfg = C.new().cfg
    expect(C.steerLimitAt(cfg, 2)).toBe(cfg.steerLimitLow)
    expect(C.steerLimitAt(cfg, 30)).toBe(cfg.steerLimit)
    expect(C.steerLimitAt(cfg, 10)).toBeNear((cfg.steerLimitLow + cfg.steerLimit) / 2, 1e-9)
  end)
end)

describe("pit mode (closed loop)", function()
  -- The kinematic model has no collisions, so a "spin" is scripted: the target starts rotating once the
  -- controller reports the contact phase.
  local function phases(log)
    local seen, order = {}, {}
    for _, r in ipairs(log) do
      local ph = r.out.pitPhase
      if ph and not seen[ph] then seen[ph] = true; order[#order + 1] = ph end
    end
    return order
  end

  it("aligns at the rear quarter, pushes, then breaks off when the push time is up", function()
    local ctl, log = simulate({ known = -1, plan = { { { mode = "pit", side = 1 }, 20 } } })
    expect(table.concat(phases(log), ",")).toBe("align,contact,clear")
    expect(ctl.pit.result).toBe("pushed")
    for _, r in ipairs(log) do expect(r.out.drive).toBe(true) end -- contact never aborts a PIT
    expect(log[#log].gap > 3).toBe(true) -- broke off and dropped back clear of the target
  end)

  it("reports a spin as success", function()
    local spin = function(_, ctl)
      if ctl.pit and ctl.pit.phase ~= "align" then return MPH30, 1.2 end
      return MPH30, 0
    end
    local ctl, log = simulate({ known = -1, targetScript = spin, plan = { { { mode = "pit", side = -1 }, 20 } } })
    expect(ctl.pit.result).toBe("spun")
    expect(table.concat(phases(log), ",")).toBe("align,contact,clear")
  end)

  it("lines up and pushes at 80 mph too (PITs are allowed up to 90 mph)", function()
    local v = 35.8
    local ctl = simulate({ known = -1, target = carWithFront(TARGET, 0, 0, 0, v),
      police = carWithFront(POLICE, -TARGET.length - 20, 0.4, 0.02, v),
      targetScript = function() return v, 0 end, plan = { { { mode = "pit", side = 1 }, 14 } } })
    expect(ctl.pit.result).toBe("pushed")
    expect(ctl.aborted).toBe(false)
  end)

  it("taking over at speed from the race driver, it does not brake back to the slow modes' cap", function()
    local v = 31.3 -- 70 mph, the unit arriving 3 m/s faster
    local _, log = simulate({ known = -1, target = carWithFront(TARGET, 0, 0, 0, v),
      police = carWithFront(POLICE, -TARGET.length - 15, 0.4, 0.02, v + 3),
      targetScript = function() return v, 0 end, plan = { { { mode = "pit", side = 1 }, 3 } } })
    local slowest = math.huge
    for _, r in ipairs(log) do slowest = math.min(slowest, r.police.v) end
    expect(slowest > v - 1).toBe(true)
  end)

  it("slows with a car it pushes that slows down instead of running up its side, without a hard brake", function()
    local slows = function(_, ctl) -- the pushed car loses 4 m/s as soon as the contact begins
      if ctl.pit and ctl.pit.phase == "contact" then return MPH30 - 4, 0 end
      return MPH30, 0
    end
    local _, log = simulate({ known = -1, targetScript = slows, plan = { { { mode = "pit", side = 1 }, 20 } } })
    local past, brake, n = 0, 0, 0
    for _, r in ipairs(log) do
      if r.out.pitPhase == "contact" then
        past, brake, n = math.max(past, -r.out.gapError), math.max(brake, r.out.brake), n + 1
      end
    end
    expect(n * SIM_DT > 2.0).toBe(true) -- it stays in for longer than a tap
    expect(past < 3.5).toBe(true)      -- a step of 4 m/s at a light brake; in his run it ran 20-27 m past
    expect(brake <= C.DEFAULTS.pitMaxBrake + 1e-9).toBe(true)
  end)

  it("gives up when it cannot line up in time", function()
    local fast = function() return MPH30 * 2, 0 end -- the target runs away
    local ctl, log = simulate({ known = -1, targetScript = fast, plan = { { { mode = "pit", side = 1 }, 14 } } })
    expect(ctl.pit.result).toBe("alignTimeout")
    expect(log[#log].out.pitPhase).toBe("clear")
  end)
end)

describe("blocking a car that stands still (closed loop)", function()
  local function standing()
    return carWithFront(TARGET, 0, 0, 0, 0)
  end
  local function still() return 0, 0 end

  -- Fastest the police car moved while its body was within `within` m of the target's.
  local function speedNear(log, within)
    local worst = 0
    for _, r in ipairs(log) do
      if r.gap < within then worst = math.max(worst, r.police.v) end
    end
    return worst
  end

  -- Share of the standing car's lane (its own width, straight ahead) that the police car's body covers.
  local function laneCovered(police)
    local lo, hi = math.huge, -math.huge
    for _, c in ipairs(corners(police)) do lo, hi = math.min(lo, c[2]), math.max(hi, c[2]) end
    local half = TARGET.width / 2
    return math.max(0, math.min(hi, half) - math.max(lo, -half)) / TARGET.width
  end

  local function block(side)
    return simulate({ known = -1, target = standing(), targetScript = still,
      police = carWithFront(POLICE, -TARGET.length - 16, 0.3, 0, 6),
      plan = { { { mode = "boxLead", gap = 2, box = true, closing = 2.5, side = side }, 40 } } })
  end

  it("pulls round a standing car and stops at an angle across its nose", function()
    local ctl, log, police = block()
    local last = log[#log]
    expect(ctl.aborted).toBeFalsy()
    expect(last.police.v < 0.2).toBe(true)
    expect(minGap(log) > 0.4).toBe(true) -- never touched it on the way round
    -- just in front of its nose (m from its front bumper to our front bumper, less our own length)
    local nose = last.out.s - TARGET.length - POLICE.length
    expect(nose > 1.5 and nose < 6.5).toBe(true)
    expect(laneCovered(police) >= 0.6).toBe(true)     -- it cannot drive straight on
    expect(police.h < -0.15).toBe(true)                -- still turned in: its length lies across the lane
  end)

  it("passes on the right when told to (a wall on the left)", function()
    local ctl, log, police = block("right")
    expect(ctl.aborted).toBeFalsy()
    expect(minGap(log) > 0.4).toBe(true)
    expect(laneCovered(police) >= 0.6).toBe(true)
    expect(police.h > 0.15).toBe(true)
    local passedRight = false
    for _, r in ipairs(log) do
      if r.out.s > 2 and r.out.s < TARGET.length and r.out.y < -1.5 then passedRight = true end
    end
    expect(passedRight).toBe(true)
  end)

  it("stays behind when it is too close to pull out (it cannot reverse)", function()
    local ctl, log = simulate({ known = -1, target = standing(), targetScript = still,
      police = carWithFront(POLICE, -TARGET.length - 3, 0, 0, 0),
      plan = { { { mode = "boxLead", gap = 2, box = true, closing = 2.5 }, 12 } } })
    expect(ctl.aborted).toBeFalsy()
    expect(minGap(log) > 0.4).toBe(true)
    expect(log[#log].out.s < 0).toBe(true)
  end)

  it("closes on a standing car no faster than the command's closing speed", function()
    local _, log = simulate({ known = -1, target = standing(), targetScript = still,
      police = carWithFront(POLICE, -TARGET.length - 30, 0, 0, 10),
      plan = { { { mode = "follow", gap = 2, box = true, closing = 1.2 }, 30 } } })
    local last = log[#log]
    expect(last.out.s).toBeNear(-2, 0.4)
    expect(last.police.v < 0.2).toBe(true)
    expect(speedNear(log, 6) <= 1.5).toBe(true)
    expect(minGap(log) > 0.5).toBe(true)
  end)

  it("refuses a closing speed that is not a positive number", function()
    local cmd, err = C.normalizeCommand({ mode = "follow", closing = 0 })
    expect(cmd).toBeNil()
    expect(err).toContain("closing")
    expect(C.normalizeCommand({ mode = "follow", closing = 2 }).closing).toBe(2)
  end)
end)

describe("rolling box and offsets (closed loop)", function()
  it("boxLead passes the target without touching it and settles in front, centred", function()
    local ctl, log = simulate({ known = -1, plan = { { { mode = "boxLead" }, 35 } } })
    local last = log[#log].out
    local want = TARGET.length + POLICE.length + ctl.cfg.boxLeadGap
    expect(last.s).toBeNear(want, 0.4)
    expect(math.abs(last.y) < 0.15).toBe(true)
    expect(minGap(log) > 0.2).toBe(true) -- routed around the target while passing
  end)

  it("squeezes: once in front it drives slower than the target", function()
    local _, log = simulate({ known = -1, plan = {
      { { mode = "boxLead" }, 35 },
      { { mode = "boxLead", squeeze = true, box = true }, 2, label = "squeeze" },
    } })
    for _, r in ipairs(rows(log, "squeeze", 0.0)) do
      expect(r.out.speedCmd <= MPH30 - C.DEFAULTS.boxSqueezeSpeed + 1e-6).toBe(true)
      expect(r.out.drive).toBe(true)
    end
  end)

  it("follow holds a lateral offset (parking offset to the left)", function()
    local _, log = simulate({ known = -1, plan = { { { mode = "follow", gap = 8, offset = 1.0 }, 25 } } })
    local steady = rows(log, "follow", 0.7)
    expect(rms(steady, "lateralError") < 0.1).toBe(true)
    expect(log[#log].out.y).toBeNear(1.0, 0.15)
  end)

  it("validates the new command fields", function()
    expect(C.normalizeCommand({ mode = "follow", offset = 9 })).toBeNil()
    expect(C.normalizeCommand({ mode = "follow", offset = 0 / 0 })).toBeNil()
    local cmd = C.normalizeCommand({ mode = "boxLead", squeeze = 1, box = true, gap = 2 })
    expect(cmd.squeeze).toBe(false) -- only true counts
    expect(cmd.box).toBe(true)
    expect(cmd.gap).toBe(2)
  end)
end)

describe("off-road and high-speed pursuits (closed loop)", function()
  -- Off the road there is no lane to keep: the unit must drive the suspect's own tracks (trail follow).
  it("tracks a suspect weaving across open ground with speed changes", function()
    local function script(t)
      local v = 12 + 4 * math.sin(t * 0.4)          -- 8 .. 16 m/s, throttle on and off
      local w = 0.22 * math.sin(t * 0.9) + 0.08 * math.sin(t * 2.3) -- uneven weaving
      return v, w
    end
    local _, log = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, 12), police = carWithFront(POLICE, -TARGET.length - 15, 0, 0, 12),
      targetScript = script, plan = { { { mode = "follow", gap = 12 }, 40 } } })
    expect(log[#log].out.aborted).toBe(false)
    local steady = rows(log, "follow", 0.2)
    expect(rms(steady, "lateralError") < 0.6).toBe(true)
    expect(minGap(log) > 0.2).toBe(true)
  end)

  it("follows a tight off-road U-turn", function()
    local v, r = 6.0, 10
    local turnEnd = 5 + math.pi * r / v
    local _, log, _, target = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, v), police = carWithFront(POLICE, -TARGET.length - 12, 0, 0, v),
      targetScript = function(t) return v, (t > 5 and t < turnEnd) and v / r or 0 end,
      plan = { { { mode = "follow", gap = 10 }, 30 } } })
    expect(log[#log].out.aborted).toBe(false)
    expect(math.abs(C.wrapAngle(target.h - math.pi)) < 0.05).toBe(true)
    local last = log[#log].out
    expect(math.abs(last.lateralError) < 0.3).toBe(true)
    expect(math.abs(last.gapError) < 1.0).toBe(true)
    expect(minGap(log) > 0.2).toBe(true)
  end)

  it("lines up a PIT at 45 mph", function()
    local v = 20.0
    local ctl, log = simulate({ known = -1,
      target = carWithFront(TARGET, 0, 0, 0, v), police = carWithFront(POLICE, -TARGET.length - 15, 0.5, 0, v),
      targetScript = function() return v, 0 end, plan = { { { mode = "pit", side = 1 }, 20 } } })
    local phases = {}
    for _, r in ipairs(log) do phases[r.out.pitPhase or "none"] = true end
    expect(phases.contact).toBe(true)
    expect(ctl.pit.result).toBe("pushed") -- no collision model here: the push runs its time
    for _, r in ipairs(log) do expect(r.out.drive).toBe(true) end
  end)
end)

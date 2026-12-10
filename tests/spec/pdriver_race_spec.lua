-- Race mode of pog_driver_control: the control law hands the car to pog_lib/race_driver (racing line
-- on the tyre limit) and keeps its own safety net (aborts, speed caps, mode switches).
-- Closed-loop runs use the simulated tyre-limited car from tests/support/sim_car.lua.

local C = require("modfile")("lua/vehicle/extensions/pog/driver/control.lua")
local Sim = require("sim_car")
local Drive = require("sim_drive")

local DT = 1 / 60

local function below(value, limit, what)
  if not (value < limit) then -- luacheck: ignore 581
    error(string.format("%s: %.3f is not below %.3f", what, value, limit), 2)
  end
end

local function above(value, limit, what)
  if not (value > limit) then -- luacheck: ignore 581
    error(string.format("%s: %.3f is not above %.3f", what, value, limit), 2)
  end
end

-- Drive.run through the control law instead of the race driver itself.
local function api(extra)
  return {
    setCorridor = function(ctl, flat, meta) return C.setCorridor(ctl, flat, meta) end,
    update = function(ctl, inp, dt)
      local frame = { police = inp, target = nil, targetAge = inp.targetAge, grip = inp.grip,
        wheelSlip = inp.wheelSlip, driveSlip = inp.driveSlip }
      if inp.target then
        frame.target = { rearX = inp.target.x, rearY = inp.target.y, fx = 1, fy = 0, vx = inp.target.vx,
          vy = inp.target.vy, length = 4.6, width = 1.9, yawRate = 0 }
      end
      local out = C.update(ctl, frame, dt)
      if extra then extra(out) end
      return { steer = out.leftCmd, throttle = out.throttle, brake = out.brake, state = out.raceState, raw = out }
    end,
  }
end

local function raceCtl(cmd, overrides)
  local ctl = C.new(overrides)
  local c = { mode = "race" }
  for k, v in pairs(cmd or {}) do c[k] = v end
  local ok, err = C.setMode(ctl, c)
  if not ok then error(err) end
  return ctl
end

local function straightFlat(length, half)
  return Drive.window(Drive.track({ { "s", length } }, half or 5), 0, length)
end

local function pose(x, y, speed)
  return { x = x, y = y, fx = 1, fy = 0, vx = speed or 0, vy = 0, speed = speed or 0, yawRate = 0 }
end

describe("race mode: commands", function()
  it("is a driving mode of its own that needs no target", function()
    local spec = C.MODES.race
    expect(spec.drives).toBe(true)
    expect(spec.ai).toBe("disabled")
    expect(spec.target).toBe(false)
  end)

  it("accepts race with a gap, a pass flag and an aggression", function()
    local cmd = C.normalizeCommand({ mode = "race", gap = 12, pass = true, aggression = 0.9, speedCap = 40 })
    expect(cmd).toEqual({ mode = "race", gap = 12, pass = true, aggression = 0.9, speedCap = 40 })
  end)

  it("takes a corridor only while racing", function()
    local ctl = C.new()
    local ok, why = C.setCorridor(ctl, straightFlat(200))
    expect(ok).toBe(false)
    expect(why).toBe("not racing")
    C.setMode(ctl, { mode = "race" })
    expect(C.setCorridor(ctl, straightFlat(200))).toBe(true)
  end)

  it("refuses a broken corridor", function()
    local ctl = raceCtl()
    local ok, why = C.setCorridor(ctl, { 1, 2, 3 })
    expect(ok).toBe(false)
    expect(why).toBe("bad corridor")
  end)
end)

describe("race mode: driving", function()
  it("waits on the brakes until the first corridor arrives", function()
    local ctl = raceCtl()
    local out
    for _ = 1, 30 do
      out = C.update(ctl, { police = pose(0, 0, 6) }, DT)
    end
    expect(out.drive).toBe(true)
    expect(out.mode).toBe("race")
    expect(out.raceState).toBe("wait")
    expect(out.throttle).toBe(0)
    above(out.brake, 0.2, "brake while waiting")
    out = C.update(ctl, { police = pose(0, 0, 0) }, DT)
    expect(out.brake).toBe(0) -- at a standstill the parking brake holds the car (a held brake can select reverse)
    expect(out.parkingbrake).toBe(1)
  end)

  it("sends its inputs unsmoothed (the game's AI input filter)", function()
    local ctl = raceCtl()
    C.setCorridor(ctl, straightFlat(300))
    local out = C.update(ctl, { police = pose(10, 0, 5) }, DT)
    expect(out.filter).toBe("ai")
    C.setMode(ctl, { mode = "stop" })
    out = C.update(ctl, { police = pose(10, 0, 5) }, DT)
    expect(out.filter).toBeNil()
  end)

  it("steers at once, without the steering probe", function()
    local ctl = raceCtl()
    C.setCorridor(ctl, straightFlat(300))
    local out
    for _ = 1, 20 do
      out = C.update(ctl, { police = pose(10, -4.2, 15) }, DT)
    end
    expect(ctl.probe.state).toBe(C.PROBE.pending)
    above(out.leftCmd, 0.005, "steering left, away from the road edge")
    expect(out.steer).toBeNear(out.leftCmd * ctl.inputForLeft, 1e-12)
  end)

  it("goes far beyond the old 25 m/s cap on a long straight and takes the corner after it", function()
    local track = Drive.track({ { "s", 500 }, { "a", 40, 90 }, { "s", 200 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 10 })
    local ctl = raceCtl()
    local aborted
    local log = Drive.run({ track = track, car = car, driver = ctl, seconds = 60, grip = 1.0,
      api = api(function(out) aborted = aborted or out.abortReason end) })
    expect(aborted).toBeNil()
    expect(log.finished).toBe(true)
    below(log.outside, 0, "outside the road")
    local _, top = Drive.range(log.samples, "v")
    above(top, 45, "top speed")
  end)

  it("keeps to raceMaxSpeed", function()
    local track = Drive.track({ { "s", 900 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 10 })
    local ctl = raceCtl(nil, { raceMaxSpeed = 30 })
    local log = Drive.run({ track = track, car = car, driver = ctl, seconds = 25, grip = 1.0, api = api() })
    local _, top = Drive.range(log.samples, "v")
    above(top, 28, "top speed")
    below(top, 31, "top speed")
  end)

  it("keeps to the command's speed cap", function()
    local track = Drive.track({ { "s", 900 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 10 })
    local ctl = raceCtl({ speedCap = 20 })
    local log = Drive.run({ track = track, car = car, driver = ctl, seconds = 25, grip = 1.0, api = api() })
    local _, top = Drive.range(log.samples, "v")
    above(top, 18.5, "top speed")
    below(top, 21, "top speed")
  end)

  it("holds the ordered gap behind the suspect and reports it", function()
    local track = Drive.track({ { "s", 1500 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 20 })
    local ctl = raceCtl({ gap = 10 })
    local tx = 60
    local last
    local log = Drive.run({ track = track, car = car, driver = ctl, seconds = 30, grip = 1.0,
      api = api(function(out) last = out end),
      target = function(_, dt)
        tx = tx + 25 * dt
        return { x = tx, y = 0, vx = 25, vy = 0 }
      end })
    local tail = log.samples[#log.samples]
    -- 10 m ordered + the headway at the default aggression 0.75 (0.35 s calm .. 0.12 s hot: 0.18 s) at 25 m/s
    expect(tail.gap).toBeNear(10 + 0.18 * 25, 1.5)
    expect(last.gap).toBeNear(tail.gap, 1.0)
    expect(last.mode).toBe("race")
  end)

  -- "... so it can swerve if i brake check" (Greyson, 2026-12-10): the race driver goes round a suspect
  -- it cannot stop behind. It needs the suspect's width for that, and the GE side wants to know.
  it("goes round a wide suspect that brake-checks it, by that suspect's width, and reports the swerve", function()
    local function run(width)
      local track = Drive.track({ { "s", 3000 } }, 7)
      local sT, vT = 60, 25
      local over, swerve = 0, nil
      Drive.run({ track = track, car = Sim.new({ speed = 25 }), driver = raceCtl({ gap = 4.5, aggression = 1 }),
        seconds = 30, grip = 0.9, stopAtEnd = false,
        api = {
          setCorridor = function(ctl, flat, meta) return C.setCorridor(ctl, flat, meta) end,
          update = function(ctl, inp, dt)
            local frame = { police = inp, targetAge = inp.targetAge, grip = inp.grip, wheelSlip = inp.wheelSlip,
              driveSlip = inp.driveSlip,
              target = { rearX = inp.target.x, rearY = inp.target.y, fx = 1, fy = 0, vx = inp.target.vx,
                vy = inp.target.vy, length = 4.6, width = width, yawRate = 0 } }
            local out = C.update(ctl, frame, dt)
            swerve = swerve or out.swerve
            return { steer = out.leftCmd, throttle = out.throttle, brake = out.brake, state = out.raceState }
          end,
        },
        target = function(t, dt)
          vT = t < 14 and 25 or math.max(0, vT - 10 * dt)
          sT = sT + vT * dt
          return { x = sT, y = 0, vx = vT, vy = 0 }
        end,
        each = function(sample) over = math.max(over, math.abs(sample.o)) end })
      return over, swerve
    end
    local car, side = run(1.9)
    local lorry = run(2.6)
    expect(side == 1 or side == -1).toBe(true)
    above(lorry, car + 0.25, "how far it moved over for a 2.6 m wide suspect (m)")
  end)

  it("stops at the end of the road and parks", function()
    local track = Drive.track({ { "s", 200 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 15 })
    local ctl = raceCtl()
    local last
    Drive.run({ track = track, car = car, driver = ctl, seconds = 25, grip = 1.0, stopAtEnd = false,
      api = api(function(out) last = out end) })
    below(car.speed, 0.2, "speed at the end")
    below(car.x, 200, "front of the car")
    expect(last.raceState).toBe("hold")
    expect(last.parkingbrake).toBe(1)
    expect(last.mode).toBe("race")
  end)
end)

describe("race mode: safety net", function()
  it("aborts with 'stuck' when the car pushes against something", function()
    local ctl = raceCtl()
    local out
    for i = 1, 60 * 6 do
      if i % 30 == 1 then C.setCorridor(ctl, straightFlat(300)) end
      out = C.update(ctl, { police = pose(10, 0, 0) }, DT) -- never moves
    end
    expect(out.aborted).toBe(true)
    expect(out.abortReason).toBe("stuck")
    expect(out.mode).toBe("stop")
    expect(out.throttle).toBe(0)
  end)

  it("aborts with 'offLine' when the car is far from its corridor", function()
    local ctl = raceCtl()
    local out
    for i = 1, 60 * 4 do
      if i % 30 == 1 then C.setCorridor(ctl, straightFlat(300)) end
      out = C.update(ctl, { police = pose(50, 30, 10) }, DT)
    end
    expect(out.aborted).toBe(true)
    expect(out.abortReason).toBe("offLine")
  end)

  it("reports a corridor feed that dried up and stops on the road it knows", function()
    local track = Drive.track({ { "s", 900 } }, 5)
    local car = Sim.new({ x = 0, y = 0, heading = 0, speed = 15 })
    local ctl = raceCtl()
    local last
    local log = Drive.run({ track = track, car = car, driver = ctl, seconds = 30, grip = 1.0, feedUntil = 2,
      api = api(function(out) last = out end) })
    expect(log.finished).toBe(false)
    below(car.speed, 0.2, "speed")
    expect(last.stale).toBe(true)
    expect(last.aborted).toBe(false)
    expect(last.parkingbrake).toBe(1)
  end)

  it("aborts on overspeed only above the race cap", function()
    local ctl = raceCtl()
    C.setCorridor(ctl, straightFlat(900))
    local out
    for i = 1, 120 do
      if i % 30 == 1 then C.setCorridor(ctl, straightFlat(900)) end
      out = C.update(ctl, { police = pose(10, 0, 50) }, DT)
    end
    expect(out.aborted).toBe(false)
    for _ = 1, 150 do
      out = C.update(ctl, { police = pose(10, 0, ctl.cfg.raceMaxSpeed + ctl.cfg.overspeedMargin + 5) }, DT)
    end
    expect(out.abortReason).toBe("overspeed")
  end)

  it("forgets the old road when the mode is left and entered again", function()
    local ctl = raceCtl()
    C.setCorridor(ctl, straightFlat(300))
    local out = C.update(ctl, { police = pose(10, 0, 10) }, DT)
    expect(out.raceState).toBe("drive")
    C.setMode(ctl, { mode = "stop" })
    C.update(ctl, { police = pose(10, 0, 10) }, DT)
    C.setMode(ctl, { mode = "race" })
    out = C.update(ctl, { police = pose(10, 0, 10) }, DT)
    expect(out.raceState).toBe("wait")
  end)

  it("keeps the road when only the orders change", function()
    local ctl = raceCtl({ gap = 10 })
    C.setCorridor(ctl, straightFlat(300))
    C.update(ctl, { police = pose(10, 0, 10) }, DT)
    C.setMode(ctl, { mode = "race", gap = 6, pass = true })
    local out = C.update(ctl, { police = pose(10.2, 0, 10) }, DT)
    expect(out.raceState).toBe("drive")
  end)

  it("forgets the road after a teleport", function()
    local ctl = raceCtl()
    C.setCorridor(ctl, straightFlat(300))
    C.update(ctl, { police = pose(10, 0, 10) }, DT)
    C.onTeleport(ctl)
    local out = C.update(ctl, { police = pose(500, 500, 0) }, DT)
    expect(out.raceState).toBe("wait")
    expect(out.aborted).toBe(false)
  end)

  it("sizes the race driver from the car's own dimensions", function()
    local ctl = C.new()
    C.setOwnDims(ctl, { length = 5.6, width = 2.2, front = 2.9 })
    local st = C.raceStatus(ctl)
    expect(st.halfWidth).toBeNear(1.1, 1e-9)
    above(st.wheelbase, 3.0, "wheelbase")
    below(st.wheelbase, 3.6, "wheelbase")
  end)
end)

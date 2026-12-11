-- pog_lib/race_driver on a simulated car with real tyre limits (tests/support/sim_car.lua): the driver
-- must use the grip there is, stay on the road, hold a gap without touching, and fail safe.
local RD = require("pog_lib/race_driver")
local RL = require("pog_lib/raceline")
local Sim = require("sim_car")
local Drive = require("sim_drive")

local G = 9.81

local function below(value, limit, what)
  if not (value <= limit) then -- luacheck: ignore 581 (a NaN must fail too)
    error(string.format("%s: %.3f is above %.3f", what, value, limit), 2)
  end
end

local function above(value, limit, what)
  if not (value >= limit) then -- luacheck: ignore 581
    error(string.format("%s: %.3f is below %.3f", what, value, limit), 2)
  end
end

-- A driver at full aggression (uses 95% of the grip it is told about) unless overridden.
local function driver(cmd, overrides)
  local d = RD.new(overrides)
  RD.command(d, cmd or { aggression = 1 })
  return d
end

-- Times the steering changes direction by more than a small amount (weaving).
local function steerReversals(samples, threshold)
  local n, dir, ref = 0, 0, samples[1] and samples[1].steer or 0
  for _, sm in ipairs(samples) do
    local delta = sm.steer - ref
    if math.abs(delta) > threshold then
      local now = delta > 0 and 1 or -1
      if dir ~= 0 and now ~= dir then n = n + 1 end
      dir, ref = now, sm.steer
    end
  end
  return n
end

-- A point target that drives the centre of the track with a speed profile v(t).
local function pointTarget(track, s0, speedAt)
  local s = s0
  return function(t, dt)
    local v = speedAt(t)
    s = s + v * dt
    local x, y, tx, ty = Drive.pointAt(track, s)
    return { x = x, y = y, vx = tx * v, vy = ty * v, s = s }
  end
end

describe("race_driver", function()
  describe("without a line", function()
    it("holds the brakes until a corridor arrives", function()
      local d = driver()
      local out
      for _ = 1, 10 do
        out = RD.update(d, { x = 0, y = 0, fx = 1, fy = 0, vx = 0, vy = 0, speed = 0, yawRate = 0 }, 1 / 60)
      end
      expect(out.state).toBe("wait")
      expect(out.throttle).toBe(0)
      above(out.brake, 0.3, "brake")
      expect(out.steer).toBe(0)
    end)

    it("ignores a corridor that is not a road (too few points, bad numbers)", function()
      local d = driver()
      expect(RD.setCorridor(d, { 0, 0, 0, 3, 3, 0 })).toBeFalsy()
      expect(RD.setCorridor(d, "nonsense")).toBeFalsy()
      expect(RD.setCorridor(d, { 0, 0, 0, 3, 3, 0, 0 / 0, 0, 0, 3, 3, 0 })).toBeFalsy()
      local out = RD.update(d, { x = 0, y = 0, fx = 1, fy = 0, vx = 0, vy = 0, speed = 0, yawRate = 0 }, 1 / 60)
      expect(out.state).toBe("wait")
    end)
  end)

  describe("on a straight", function()
    it("accelerates to the speed cap, holds it and stops before the end of the road", function()
      local track = Drive.track({ { "s", 900 } }, 4)
      local car = Sim.new({ speed = 0 })
      local d = driver({ aggression = 1, speedCap = 30 })
      local log = Drive.run({ track = track, car = car, driver = d, seconds = 60, grip = 0.9, stopAtEnd = false })
      local cruise = Drive.between(log, 400, 600)
      local lo, hi = Drive.range(cruise, "v")
      above(lo, 28.5, "cruise speed")
      below(hi, 30.8, "cruise speed")
      local last = log.samples[#log.samples]
      below(last.v, 0.3, "final speed")
      below(last.s, track.length, "stopping point")
      above(last.s, track.length - 25, "stopping point")
      below(log.outside, 0, "outside the road")
    end)

    it("comes back to the line from 2 m beside it without weaving", function()
      local track = Drive.track({ { "s", 600 } }, 6)
      local car = Sim.new({ speed = 25, y = 2.0 })
      local d = driver({ aggression = 1, speedCap = 25 })
      local log = Drive.run({ track = track, car = car, driver = d, seconds = 12, grip = 0.9 })
      local late = Drive.between(log, 200, 320)
      local lo, hi = Drive.range(late, "o")
      -- On a straight any line is as good as another: the car must settle, not return to the middle.
      below(hi - lo, 0.25, "lateral wander once settled")
      below(steerReversals(log.samples, 0.03), 4, "steering reversals")
      below(log.maxLat, 4.0, "lateral acceleration for a lane change")
    end)

    it("does not twitch the wheel when a new corridor arrives", function()
      local track = Drive.track({ { "s", 200 }, { "a", 60, 60 }, { "s", 300 } }, 5)
      local car = Sim.new({ speed = 22 })
      local d = driver({ aggression = 1, speedCap = 22 })
      local worst, prev = 0, nil
      Drive.run({ track = track, car = car, driver = d, seconds = 20, grip = 0.9, each = function(sm)
        if prev and sm.t > 1 then worst = math.max(worst, math.abs(sm.steer - prev)) end
        prev = sm.steer
      end })
      below(worst, 0.05, "largest steering change in one frame")
    end)
  end)

  describe("corners", function()
    it("takes a 90 degree corner on the racing line: on the road, on the grip limit", function()
      local track = Drive.track({ { "s", 220 }, { "a", 20, 90 }, { "s", 220 } }, 5)
      local car = Sim.new({ speed = 30 })
      local d = driver()
      local log = Drive.run({ track = track, car = car, driver = d, seconds = 40, grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the road")
      local corner = Drive.between(log, 215, 255)
      local vMin = Drive.range(corner, "v")
      -- The centre line's 20 m radius allows sqrt(0.95 * 0.9 * g * 20) = 12.9 m/s; the racing line is wider.
      above(vMin, 1.15 * math.sqrt(0.95 * 0.9 * G * 20), "slowest speed in the corner")
      above(log.maxLat, 0.8 * 0.9 * G, "peak lateral acceleration")
      below(log.maxSlip, 0.12, "body slip angle")
      below(log.time, 21, "time for the section")
    end)

    it("turns right as well as left (mirror image)", function()
      local left = Drive.track({ { "s", 150 }, { "a", 25, 90 }, { "s", 150 } }, 5)
      local right = Drive.track({ { "s", 150 }, { "a", 25, -90 }, { "s", 150 } }, 5)
      local logL = Drive.run({ track = left, car = Sim.new({ speed = 25 }), driver = driver(),
        seconds = 30, grip = 0.9 })
      local logR = Drive.run({ track = right, car = Sim.new({ speed = 25 }), driver = driver(),
        seconds = 30, grip = 0.9 })
      expect(logL.finished and logR.finished).toBeTruthy()
      expect(logL.time).toBeNear(logR.time, 0.05)
      below(logR.outside, 0, "outside the road")
    end)

    it("brakes from 55 m/s for a hairpin and stays on the road", function()
      local track = Drive.track({ { "s", 400 }, { "a", 14, 180 }, { "s", 200 } }, 5)
      local car = Sim.new({ speed = 55 })
      local d = driver()
      local log = Drive.run({ track = track, car = car, driver = d, seconds = 40, grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the road")
      local braking = Drive.between(log, 150, 400)
      local axMin = Drive.range(braking, "ax")
      below(axMin, -0.7 * 0.9 * G, "peak braking (m/s^2)")
      below(log.maxSlip, 0.15, "body slip angle")
    end)

    it("threads an S-bend at speed", function()
      local track = Drive.track({ { "s", 120 }, { "a", 45, 55 }, { "a", 45, -110 },
        { "a", 45, 55 }, { "s", 150 } }, 4.5)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 30 }), driver = driver(),
        seconds = 30, grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the road")
      local bends = Drive.between(log, 120, 290)
      -- The middle bend is long: the best line hugs its inside (41 m radius, 18.5 m/s on this grip).
      above((Drive.range(bends, "v")), 0.92 * math.sqrt(0.95 * 0.9 * G * 41), "slowest speed in the bends")
    end)

    it("drives a long winding road of mixed corners without leaving it", function()
      local track = Drive.track({
        { "s", 150 }, { "a", 35, 80 }, { "s", 60 }, { "a", 22, -120 }, { "s", 90 }, { "a", 80, 45 },
        { "a", 30, -70 }, { "s", 200 }, { "a", 16, 95 }, { "s", 40 }, { "a", 16, -95 }, { "s", 120 },
        { "a", 120, 60 }, { "s", 150 },
      }, 4)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 20 }), driver = driver(),
        seconds = 120, grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the road")
      below(log.maxSlip, 0.15, "body slip angle")
      above(track.length / log.time, 21, "average speed (m/s)")
    end)

    it("stays inside a narrow lane at its normal pace (3 m wide for a 1.9 m car)", function()
      local track = Drive.track({ { "s", 100 }, { "a", 30, 90 }, { "s", 60 }, { "a", 30, -90 }, { "s", 100 } }, 1.5)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 15 }), driver = driver({}), seconds = 40,
        grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the lane")
    end)

    it("obeys a speed limit on the corridor", function()
      local track = Drive.track({ { "s", 200 }, { "a", 60, 90 }, { "s", 200 } }, 5, 8, 13)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 13 }), driver = driver(),
        seconds = 50, grip = 0.9 })
      expect(log.finished).toBeTruthy()
      local _, hi = Drive.range(log.samples, "v")
      below(hi, 13.6, "top speed")
    end)
  end)

  describe("grip", function()
    it("drives slower on a slippery surface the car reports (mu 0.5), still on the road", function()
      local track = Drive.track({ { "s", 220 }, { "a", 25, 90 }, { "s", 60 }, { "a", 25, -90 }, { "s", 150 } }, 5)
      local dry = Drive.run({ track = track, car = Sim.new({ speed = 25, mu = 0.9 }), driver = driver(),
        seconds = 60, grip = 0.9 })
      local wet = Drive.run({ track = track, car = Sim.new({ speed = 25, mu = 0.5 }), driver = driver(),
        seconds = 60, grip = 0.5 })
      expect(wet.finished).toBeTruthy()
      below(wet.outside, 0, "outside the road")
      above(wet.time, dry.time * 1.1, "time on the slippery road")
      below(wet.maxSlip, 0.15, "body slip angle")
    end)

    it("without a grip reading assumes a dry road with some margin", function()
      local track = Drive.track({ { "s", 200 }, { "a", 25, 90 }, { "s", 150 } }, 5)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 25, mu = 0.9 }), driver = driver(), seconds = 40 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 0, "outside the road")
    end)

    it("learns from sliding when the road has less grip than it believes", function()
      -- Believes 0.9, has 0.6: the first corner goes wide, after that it must have the measure of it.
      local track = Drive.track({
        { "s", 200 }, { "a", 30, 90 }, { "s", 120 }, { "a", 30, -90 }, { "s", 120 }, { "a", 30, 90 }, { "s", 150 },
      }, 6)
      local d = driver()
      local log = Drive.run({ track = track, car = Sim.new({ speed = 25, mu = 0.6 }), driver = d, seconds = 80,
        grip = 0.9 })
      expect(log.finished).toBeTruthy()
      below(log.outside, 1.5, "furthest outside the road at any time (m)")
      local later = Drive.between(log, 330, track.length)
      local worst = -math.huge
      for _, sm in ipairs(later) do worst = math.max(worst, math.abs(sm.o) + 0.95 - track.half) end
      below(worst, 0, "outside the road after the first corner")
      below(log.last.gripScale, 0.85, "learned grip scale")
    end)

    it("keeps what it learned about the car's grip across stints (PIT, turn-round, the game's AI)", function()
      local d = driver()
      d.gripScale = 0.8
      RD.reset(d)
      expect(d.gripScale).toBe(0.8)
    end)

    it("plans on all of the grip it believes in catch-up mode, and brakes as late", function()
      local track = Drive.track({ { "s", 100 }, { "a", 40, 90 }, { "s", 100 } }, 5)
      local function planned(cmd)
        local d = driver(cmd)
        RD.setCorridor(d, Drive.window(track, 0, 250))
        RD.update(d, { x = 2.3, y = 0, fx = 1, fy = 0, vx = 20, vy = 0, speed = 20, yawRate = 0, grip = 0.9 }, 1 / 60)
        return d.envALat
      end
      local normal, catchUp = planned({ aggression = 0.75 }), planned({ aggression = 0.75, catchUp = true })
      expect(catchUp).toBeNear(0.9 * 0.95 * G, 0.05) -- the believed grip (read 0.9 x 0.95), all of it
      expect(catchUp > normal * 1.1).toBe(true)
    end)

    it("plans on the rubber band's extra grip that comes with its corridor", function()
      local track = Drive.track({ { "s", 100 }, { "a", 40, 90 }, { "s", 100 } }, 5)
      local function planned(meta)
        local d = driver({ aggression = 0.75, catchUp = true })
        RD.setCorridor(d, Drive.window(track, 0, 250), meta)
        RD.update(d, { x = 2.3, y = 0, fx = 1, fy = 0, vx = 20, vy = 0, speed = 20, yawRate = 0, grip = 0.9 }, 1 / 60)
        return d.envALat
      end
      local plain, banded = planned(nil), planned({ boost = 0.5 })
      expect(banded).toBeNear(plain * (1 + 0.5 * 0.3 * 0.8), 0.05)
      expect(planned({ boost = 0 / 0 })).toBeNear(plain, 1e-9)
    end)

    it("copes with steering that is 20% weaker or stronger than assumed", function()
      local track = Drive.track({ { "s", 150 }, { "a", 30, 90 }, { "s", 80 }, { "a", 30, -90 }, { "s", 150 } }, 4)
      for _, wheel in ipairs({ 0.44, 0.66 }) do
        local log = Drive.run({ track = track, car = Sim.new({ speed = 22, maxWheelAngle = wheel }),
          driver = driver(), seconds = 50, grip = 0.9 })
        expect(log.finished).toBeTruthy()
        below(log.outside, 0, "outside the road with wheel angle " .. wheel)
      end
    end)

    it("eases the pedals when the wheels slip (ABS and traction control)", function()
      local track = Drive.track({ { "s", 600 } }, 5)
      local d = driver({ aggression = 1 })
      RD.setCorridor(d, Drive.window(track, 0, 400))
      local inp = { x = 2.3, y = 0, fx = 1, fy = 0, vx = 10, vy = 0, speed = 10, yawRate = 0, grip = 0.9 }
      local grippy
      for _ = 1, 60 do grippy = RD.update(d, inp, 1 / 60) end
      inp.driveSlip = 1.0 -- the slip a driven tyre needs to push at all: no reason to lift
      local driving
      for _ = 1, 60 do driving = RD.update(d, inp, 1 / 60) end
      inp.driveSlip = 4.0
      local spinning
      for _ = 1, 60 do spinning = RD.update(d, inp, 1 / 60) end
      above(grippy.throttle, 0.9, "throttle with grip")
      above(driving.throttle, 0.9, "throttle with the wheels slipping 1 m/s")
      below(spinning.throttle, 0.3, "throttle with spinning wheels")
    end)

    it("lifts off and holds the wheel straight in the air", function()
      local track = Drive.track({ { "s", 200 }, { "a", 40, 90 }, { "s", 100 } }, 5)
      local d = driver()
      RD.setCorridor(d, Drive.window(track, 190, 200))
      local inp = { x = 190, y = 0, fx = 1, fy = 0, vx = 20, vy = 0, speed = 20, yawRate = 0, airborne = true }
      local out
      for _ = 1, 30 do out = RD.update(d, inp, 1 / 60) end
      expect(out.throttle).toBe(0)
      expect(out.brake).toBe(0)
      expect(out.steer).toBeNear(0, 0.02)
    end)
  end)

  describe("gap to the suspect", function()
    it("closes on a slower car and then holds the gap without touching it", function()
      local track = Drive.track({ { "s", 300 }, { "a", 60, 90 }, { "s", 300 }, { "a", 70, -90 }, { "s", 600 } }, 5)
      local target = pointTarget(track, 80, function() return 20 end)
      local d = driver({ aggression = 1, gap = 8 })
      local log = Drive.run({ track = track, car = Sim.new({ speed = 20 }), driver = d, seconds = 45, grip = 0.9,
        target = target })
      above(log.minGap, 4.0, "closest approach (m)")
      local n = #log.samples
      local late = {}
      for i = n - 600, n do late[#late + 1] = log.samples[i] end
      local lo, hi = Drive.range(late, "gapDist")
      -- 8 m plus 0.12 s of headway (aggression 1) at 20 m/s = 10.4 m.
      above(lo, 8.5, "settled gap")
      below(hi, 12.5, "settled gap")
      below(log.outside, 0, "outside the road")
    end)

    it("a calm driver keeps more distance (aggression 0: 0.35 s of headway)", function()
      local track = Drive.track({ { "s", 1500 } }, 5)
      local target = pointTarget(track, 80, function() return 20 end)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 20 }),
        driver = driver({ aggression = 0, gap = 8 }), seconds = 40, grip = 0.9, target = target, stopAtEnd = false })
      local n = #log.samples
      local late = {}
      for i = n - 600, n do late[#late + 1] = log.samples[i] end
      local lo, hi = Drive.range(late, "gapDist")
      above(lo, 13.0, "settled gap")
      below(hi, 17.0, "settled gap")
    end)

    it("keeps its speed towards a suspect that has slowed down, until it is close", function()
      local track = Drive.track({ { "s", 2000 } }, 5)
      local target = pointTarget(track, 200, function() return 10 end)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 35 }),
        driver = driver({ aggression = 1, gap = 5 }), seconds = 20, grip = 0.9, target = target, stopAtEnd = false })
      local at40
      for _, smp in ipairs(log.samples) do
        if smp.gapDist and smp.gapDist <= 40 then at40 = smp.v; break end
      end
      above(at40, 27.0, "speed 40 m behind a suspect doing 10 m/s")
      above(log.minGap, 1.5, "closest approach (m)")
    end)

    local LENGTH, WIDTH = 4.6, 1.9

    -- The lead unit (gap 4.5 m, full aggression) settled behind a suspect that drives `lane` m left of
    -- the middle at v0 and then brakes at `decel`. Returns the smallest distance between the two cars'
    -- outlines (m; 0 = they touched), how far left and right of the middle the unit's nose went, the log.
    local function brakeCheck(o)
      local track = Drive.track(o.parts or { { "s", 3000 } }, o.half or 5)
      local sT, vT = 60, o.v0
      local target
      local clear, left, right = math.huge, 0, 0
      local log = Drive.run({ track = track, car = Sim.new({ speed = o.v0 }),
        driver = driver({ aggression = o.aggression or 1, gap = 4.5 }), seconds = o.seconds or 30, grip = 0.9,
        stopAtEnd = false,
        obstacles = o.obstacles and function() return o.obstacles(sT, vT) end or nil,
        target = function(t, dt)
          vT = t < (o.from or 14) and o.v0 or math.max(o.vMin or 0, vT - o.decel * dt)
          sT = sT + vT * dt
          local x, y, tx, ty = Drive.pointAt(track, sT)
          local lane = o.lane or 0
          target = { x = x - ty * lane, y = y + tx * lane, vx = tx * vT, vy = ty * vT, width = WIDTH,
            length = LENGTH }
          return target
        end,
        each = function(_, car)
          local nose = Sim.pose(car)
          local sN, oN = RL.locate(track, nose.x, nose.y)
          local along = math.max(sT - sN, (sN - LENGTH) - (sT + LENGTH))
          local beside = math.abs(oN - (o.lane or 0)) - WIDTH
          clear = math.min(clear, math.max(along, beside, 0))
          left, right = math.max(left, oN), math.max(right, -oN)
        end })
      return clear, left, right, log
    end

    -- Greyson, 2026-12-10: "like 10 feet behind me. well maybe a bit farther so it can swerve if i brake
    -- check". The lead's ordered gap is 4.5 m (pog_chase_racing). A brake check the brakes can answer is
    -- answered in line, with room left.
    for _, case in ipairs({ { 15, 5, 1 }, { 35, 5, 1 }, { 25, 8, 0.75 }, { 35, 8, 0.75 },
        { 40, 8, 0.75 } }) do
      local v0, decel, aggression = case[1], case[2], case[3]
      it(string.format("keeps room in line when the suspect brake-checks it from %d m/s at %d m/s2 (aggression %g)",
          v0, decel, aggression), function()
        local clear, left, right, log = brakeCheck({ v0 = v0, decel = decel, aggression = aggression })
        above(clear, 2.5, "closest the two cars came (m)")
        below(math.max(left, right), 0.5, "how far it moved over")
        below(log.samples[#log.samples].v, 0.5, "final speed behind a stopped suspect")
      end)
    end

    -- "... so it can swerve if i brake check" (Greyson, 2026-12-10). When braking alone cannot keep its
    -- distance, and there is room beside the suspect, it goes round it.
    describe("brake check it cannot answer with the brakes", function()
      it("goes round a suspect that brakes harder than the patrol car can, without touching it", function()
        for _, v0 in ipairs({ 15, 25, 35, 40 }) do
          local clear, left, right, log = brakeCheck({ v0 = v0, decel = 10 })
          above(clear, 0.3, "closest the two cars came, from " .. v0 .. " m/s")
          above(math.max(left, right), 2.2, "how far it moved over")
          below(log.outside, 0, "outside the road")
          below(log.maxSlip, 0.5, "slide")
          below(log.samples[#log.samples].v, 0.5, "final speed")
          expect(log.last.fault).toBeNil()
        end
      end)

      it("at full aggression (closest following) goes round a hard brake check a calmer unit answers in line",
          function()
        for _, v0 in ipairs({ 25, 40 }) do
          local clear, left, right, log = brakeCheck({ v0 = v0, decel = 8 })
          above(clear, 0.3, "closest the two cars came, from " .. v0 .. " m/s")
          above(math.max(left, right), 2.2, "how far it moved over")
          below(log.outside, 0, "outside the road")
        end
      end)

      it("does not touch a suspect that stops as hard as any car can (12 m/s2)", function()
        for _, v0 in ipairs({ 15, 25, 35, 40 }) do
          local clear, _, _, log = brakeCheck({ v0 = v0, decel = 12 })
          above(clear, 0.1, "closest the two cars came, from " .. v0 .. " m/s")
          below(log.outside, 0, "outside the road")
        end
      end)

      it("brakes in line when braking is enough (no swerving about behind a car that slows down)", function()
        local clear, left, right = brakeCheck({ v0 = 35, decel = 6 })
        above(clear, 2.5, "closest the two cars came")
        below(math.max(left, right), 0.5, "how far it moved over")
      end)

      it("gets back in line behind a suspect that drives on after the brake check", function()
        for _, v0 in ipairs({ 25, 35, 40 }) do
          local clear, left, right, log = brakeCheck({ v0 = v0, decel = 10, vMin = 12, seconds = 45 })
          local tail = log.samples[#log.samples]
          above(clear, 0.3, "closest the two cars came, from " .. v0 .. " m/s")
          above(math.max(left, right), 2.2, "how far it moved over")
          below(math.abs(tail.o), 0.5, "distance from the suspect's line in the end (m)")
          above(tail.gapDist, 3.0, "gap behind the suspect in the end (m)")
          below(tail.gapDist, 12.0, "gap behind the suspect in the end (m)")
          below(log.outside, 0, "outside the road")
        end
      end)

      -- In a bend the tyres are busy turning: braking takes what is left over, with a margin (braking on
      -- the whole of what is left over had the tail come round, and the car off the road on the inside).
      it("stays on the road and off the suspect when it is brake-checked in the middle of a bend", function()
        for _, case in ipairs({ { 150, 28, 8 }, { -150, 28, 8 }, { 150, 28, 10 }, { 300, 33, 8 }, { -300, 33, 10 } }) do
          local radius, v0, decel = case[1], case[2], case[3]
          local what = string.format(" (radius %d m, %d m/s, %d m/s2)", radius, v0, decel)
          local clear, _, _, log = brakeCheck({ v0 = v0, decel = decel, from = 340 / v0 + 6,
            parts = { { "s", 400 }, { "a", math.abs(radius), radius > 0 and 180 or -180 }, { "s", 400 } } })
          above(clear, 0.2, "closest the two cars came" .. what)
          below(log.outside, 0, "outside the road" .. what)
          below(log.maxSlip, 0.35, "slide" .. what)
          expect(log.last.fault).toBeNil()
        end
      end)

      it("takes the side that has the room", function()
        local clear, _, right = brakeCheck({ v0 = 25, decel = 10, lane = 1.6 }) -- suspect left of the middle
        above(clear, 0.3, "closest the two cars came")
        above(right, 0.8, "moved over to the right")
        local left
        clear, left = brakeCheck({ v0 = 25, decel = 10, lane = -1.6 })
        above(clear, 0.3, "closest the two cars came")
        above(left, 0.8, "moved over to the left")
      end)

      it("stays in line on a road too narrow to go round", function()
        local _, left, right, log = brakeCheck({ v0 = 25, decel = 10, half = 3.2 })
        below(math.max(left, right), 0.5, "how far it moved over")
        below(log.outside, 0, "outside the road")
      end)

      it("does not swerve into a car that is beside the suspect", function()
        -- a car alongside the suspect on its right, at its speed: the left is the way round
        local clear, left, right = brakeCheck({ v0 = 25, decel = 10, lane = 0, half = 6,
          obstacles = function(sT, vT)
            return { { x = sT + 2, y = -3.0, vx = vT, vy = 0, length = LENGTH, width = WIDTH } }
          end })
        above(clear, 0.3, "closest the two cars came")
        above(left, 2.2, "moved over to the left")
        below(right, 0.5, "moved over to the right")
      end)
    end)

    it("does not run into a suspect who brakes as hard as the car can", function()
      local track = Drive.track({ { "s", 2000 } }, 5)
      local target = pointTarget(track, 60, function(t)
        return t < 12 and 35 or math.max(0, 35 - 8.0 * (t - 12))
      end)
      local d = driver({ aggression = 1, gap = 8 })
      local log = Drive.run({ track = track, car = Sim.new({ speed = 35 }), driver = d, seconds = 30, grip = 0.9,
        target = target, stopAtEnd = false })
      above(log.minGap, 1.0, "closest approach (m)")
      below(log.samples[#log.samples].v, 0.5, "final speed behind a stopped suspect")
    end)

    it("with the pass flag ignores the gap and drives its own pace", function()
      local track = Drive.track({ { "s", 1500 } }, 6)
      local target = pointTarget(track, 60, function() return 15 end)
      local d = driver({ aggression = 1, gap = 8, pass = true, speedCap = 40 })
      local log = Drive.run({ track = track, car = Sim.new({ speed = 20 }), driver = d, seconds = 20, grip = 0.9,
        target = target })
      local _, hi = Drive.range(log.samples, "v")
      above(hi, 38, "top speed")
    end)
  end)

  describe("traffic", function()
    it("goes round a stopped car when there is room", function()
      local track = Drive.track({ { "s", 600 } }, 5)
      local ox, oy = 250, -1.5
      local closest = math.huge
      local log = Drive.run({ track = track, car = Sim.new({ speed = 25 }), driver = driver({ speedCap = 25 }),
        seconds = 25, grip = 0.9,
        obstacles = function() return { { x = ox, y = oy, vx = 0, vy = 0, length = 4.8, width = 1.9 } } end,
        each = function(_, car)
          -- Clearance between the two bodies' sides while they overlap lengthwise.
          if math.abs(car.x - ox) < 4.8 then
            closest = math.min(closest, math.abs(car.y - oy) - 1.9)
          end
        end })
      expect(log.finished).toBeTruthy()
      above(closest, 0.4, "side clearance to the stopped car (m)")
      below(log.outside, 0, "outside the road")
    end)

    it("stops behind a car that blocks a narrow road", function()
      local track = Drive.track({ { "s", 600 } }, 1.8)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 25 }), driver = driver({ speedCap = 25 }),
        seconds = 25, grip = 0.9, stopAtEnd = false,
        obstacles = function() return { { x = 300, y = 0, vx = 0, vy = 0, length = 4.8, width = 1.9 } } end })
      local last = log.samples[#log.samples]
      below(last.v, 0.3, "final speed")
      -- Front bumper (2.3 m ahead of the centre) short of the other car's rear (2.4 m before its centre).
      below(last.x + 2.3, 300 - 2.4 - 2.0, "front bumper position")
      above(last.x, 270, "stops near it, not far away")
    end)

    it("slots in behind a slower car it cannot pass and matches its speed", function()
      local track = Drive.track({ { "s", 1200 } }, 1.8)
      local log = Drive.run({ track = track, car = Sim.new({ speed = 25 }), driver = driver({ speedCap = 30 }),
        seconds = 30, grip = 0.9,
        obstacles = function(t) return { { x = 120 + 12 * t, y = 0, vx = 12, vy = 0, length = 4.8, width = 1.9 } } end,
        each = function(sm, car)
          local gap = (120 + 12 * sm.t - 2.4) - (car.x + 2.3)
          if gap < 1.0 then error("ran into the slower car, gap " .. gap) end
        end })
      local last = log.samples[#log.samples]
      expect(last.v).toBeNear(12, 1.5)
    end)
  end)

  describe("failing safe", function()
    it("stops by the end of its line when corridors stop coming, and says so", function()
      local track = Drive.track({ { "s", 2000 } }, 5)
      local d = driver({ speedCap = 40 })
      local log = Drive.run({ track = track, car = Sim.new({ speed = 35 }), driver = d, seconds = 30, grip = 0.9,
        feedUntil = 5 })
      local last = log.samples[#log.samples]
      below(last.v, 0.3, "final speed")
      expect(log.last.stale).toBeTruthy()
      below(last.s, 5 * 40 + Drive.horizon(40), "stopping point within the last line")
    end)

    it("reports being stuck when the car does not move under throttle", function()
      local track = Drive.track({ { "s", 300 } }, 5)
      local d = driver()
      RD.setCorridor(d, Drive.window(track, 0, 200))
      local inp = { x = 2.3, y = 0, fx = 1, fy = 0, vx = 0, vy = 0, speed = 0, yawRate = 0, grip = 0.9 }
      local out
      for _ = 1, 60 * 5 do
        RD.setCorridor(d, Drive.window(track, 0, 200))
        out = RD.update(d, inp, 1 / 60)
      end
      expect(out.fault).toBe("stuck")
    end)

    it("reports having lost the line when the car is far off it and cannot get back", function()
      local track = Drive.track({ { "s", 300 } }, 4)
      local d = driver()
      local out
      -- The car sits 30 m beside the corridor, moving parallel: no plan can start from there.
      for i = 1, 60 * 4 do
        if i % 30 == 1 then RD.setCorridor(d, Drive.window(track, 50, 200)) end
        out = RD.update(d, { x = 50, y = 30, fx = 1, fy = 0, vx = 5, vy = 0, speed = 5, yawRate = 0 }, 1 / 60)
      end
      expect(out.fault).toBe("offLine")
    end)

    it("reset forgets the line", function()
      local track = Drive.track({ { "s", 300 } }, 5)
      local d = driver()
      RD.setCorridor(d, Drive.window(track, 0, 200))
      local inp = { x = 2.3, y = 0, fx = 1, fy = 0, vx = 10, vy = 0, speed = 10, yawRate = 0 }
      expect(RD.update(d, inp, 1 / 60).state).toBe("drive")
      RD.reset(d)
      expect(RD.update(d, inp, 1 / 60).state).toBe("wait")
    end)
  end)

  describe("cost", function()
    it("plans and steers within a frame's budget", function()
      local track = Drive.track({
        { "s", 150 }, { "a", 35, 80 }, { "s", 60 }, { "a", 22, -120 }, { "s", 90 }, { "a", 80, 45 }, { "s", 300 },
      }, 4)
      local d = driver()
      local car = Sim.new({ speed = 20 })
      local t0 = os.clock()
      Drive.run({ track = track, car = car, driver = d, seconds = 20, grip = 0.9 })
      local perFrame = (os.clock() - t0) / (20 * 60)
      -- Includes the simulated car (16 substeps a frame); the driver's share must stay far below a frame.
      below(perFrame * 1000, 0.5, "ms per frame, simulation included")
      expect(RL).toBeTruthy()
    end)
  end)
end)

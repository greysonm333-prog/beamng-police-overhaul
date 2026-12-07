local load = require("modfile")
local Meter = load("lua/ge/extensions/pog/dragy/meter.lua")

local MPH, KMH, MILE, FOOT = Meter.MPH, Meter.KMH, Meter.MILE, Meter.FOOT
local MS = 0.001 -- one millisecond

-- Piecewise constant-acceleration motion, so every crossing has an exact answer.
-- phases = { { duration, accel }, ... } starting at speed v0, distance 0. Speed never goes
-- below zero (a decelerating phase stops the car and holds it).
local function piecewise(v0, phases)
  return function(t)
    local v, d, start = v0, 0, 0
    for _, p in ipairs(phases) do
      local dur, acc = p[1], p[2]
      local tau = math.min(t - start, dur)
      if tau <= 0 then
        break
      end
      if acc < 0 and v + acc * tau < 0 then
        local stopT = -v / acc
        d = d + v * stopT + 0.5 * acc * stopT * stopT
        v = 0
      else
        d = d + v * tau + 0.5 * acc * tau * tau
        v = v + acc * tau
      end
      start = start + dur
    end
    return v, d
  end
end

-- Feed `profile(t) -> speed, dist` sampled at `fps` (or by `dts(i)`) until `duration`.
-- grade: z = grade * dist. Returns the timeslips, every output and the meter.
local function drive(meter, profile, opts)
  opts = opts or {}
  local fps, duration, grade = opts.fps or 60, opts.duration or 40, opts.grade or 0
  local slips, outs = {}, {}
  local t, i = opts.t0 or 0, 0
  while t <= duration + 1e-9 do
    local v, d = profile(t)
    local s = { t = t, speed = v, dist = d, z = (opts.z0 or 0) + grade * d }
    if opts.mutate then
      s = opts.mutate(s, i) or s
    end
    local out = meter:update(s)
    outs[#outs + 1] = out
    for _, slip in ipairs(out.finished or {}) do
      slips[#slips + 1] = slip
    end
    if opts.each then
      opts.each(meter, t, out)
    end
    i = i + 1
    t = (opts.t0 or 0) + (opts.dts and opts.dts(i) or i / fps)
  end
  return slips, outs, meter
end

local function result(slip, id)
  for _, r in ipairs(slip and slip.results or {}) do
    if r.id == id then
      return r
    end
  end
  return nil
end

local function ofKind(slips, kind)
  for _, s in ipairs(slips) do
    if s.kind == kind then
      return s
    end
  end
  return nil
end

-- Analytic answers for a standing start at constant acceleration `a`.
local function tToSpeed(a, v) return v / a end
local function tToDist(a, d) return math.sqrt(2 * d / a) end

describe("dragy meter: measurement table", function()
  it("ships a valid table with every required measurement", function()
    expect(Meter.validateMeasurements(Meter.MEASUREMENTS)).toBe(true)
    local ids = {}
    for _, d in ipairs(Meter.MEASUREMENTS) do ids[#ids + 1] = d.id end
    expect(ids).toEqual({ "0-60mph", "0-100kmh", "60-100mph", "60-130mph", "100-200kmh", "eighth", "quarter",
      "60-0mph" })
  end)

  it("rejects malformed tables with a reason", function()
    local cases = {
      {},
      { { id = "", label = "x", kind = "accel", from = 0, to = 10, standing = true } },
      { { id = "a", label = "x", kind = "accel", from = 0, to = 10 } },               -- from 0, not standing
      { { id = "a", label = "x", kind = "accel", from = 5, to = 10, standing = true } },
      { { id = "a", label = "x", kind = "accel", from = 10, to = 5 } },
      { { id = "a", label = "x", kind = "distance", distM = 100 } },                  -- not standing
      { { id = "a", label = "x", kind = "brake", from = 0.1 } },
      { { id = "a", label = "x", kind = "warp" } },
      { { id = "a", label = "x", kind = "brake", from = 20, rankBy = "speed" } },
      { { id = "a", label = "x", kind = "brake", from = 20 }, { id = "a", label = "y", kind = "brake", from = 30 } },
    }
    for _, defs in ipairs(cases) do
      local ok, err = Meter.validateMeasurements(defs)
      expect(ok).toBe(false)
      expect(type(err)).toBe("string")
    end
  end)

  it("accepts an added measurement and times it", function()
    local defs = { { id = "0-30mph", label = "0-30 mph", kind = "accel", from = 0, to = 30 * MPH, standing = true } }
    local m = Meter.new({ measurements = defs })
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 10, 5 } }), { duration = 8 })
    expect(result(slips[1], "0-30mph").timeS).toBeNear(30 * MPH / 5, MS)
  end)

  it("refuses bad options and keeps the old ones", function()
    local m = Meter.new()
    expect(m:setOptions({ slopeLimitPct = -1 })).toBe(false)
    expect(m:setOptions({ slopeLimitPct = 0 / 0 })).toBe(false)
    expect(m:setOptions({ measurements = {} })).toBe(false)
    expect(m:setOptions("x")).toBe(false)
    expect(m.opts.slopeLimitPct).toBe(Meter.DEFAULT_SLOPE_LIMIT_PCT)
  end)
end)

describe("dragy meter: interpolation helpers", function()
  it("solves distance crossings exactly under constant acceleration", function()
    -- a = 4, from v = 2 at t = 0: d(t) = 2t + 2t^2
    local a = { t = 0, speed = 2, dist = 0, z = 0 }
    local b = { t = 0.5, speed = 4, dist = 1.5, z = 3 }
    local tau = Meter._distCrossing(a, b, 1.0)
    expect(2 * tau + 2 * tau * tau).toBeNear(1.0, 1e-12)
    local p = Meter._pointAt(a, b, tau)
    expect(p.speed).toBeNear(2 + 4 * tau, 1e-12)
    expect(p.z).toBeNear(2.0, 1e-12) -- elevation follows distance
    expect(Meter._speedCrossing(a, b, 3)).toBeNear(0.25, 1e-12)
  end)

  it("handles decelerating and degenerate segments", function()
    local a = { t = 0, speed = 10, dist = 0, z = 0 }
    local b = { t = 1, speed = 6, dist = 8, z = 0 }  -- a = -4: d = 10t - 2t^2
    local tau = Meter._distCrossing(a, b, 4.5)
    expect(10 * tau - 2 * tau * tau).toBeNear(4.5, 1e-12)
    local still = { t = 0, speed = 0, dist = 5, z = 0 }
    expect(Meter._distCrossing(still, { t = 1, speed = 0, dist = 5, z = 0 }, 5)).toBe(1)
    expect(Meter._speedCrossing(still, { t = 1, speed = 0, dist = 5, z = 0 }, 0)).toBe(0)
  end)
end)

describe("dragy meter: standing starts against the analytic answer", function()
  local a = 6.0           -- m/s^2
  local launchAt = 1.2371 -- deliberately between frames
  for _, fps in ipairs({ 20, 60, 144 }) do
    it("times 0-60, 0-100, 1/8 and 1/4 mile to the millisecond at " .. fps .. " fps", function()
      local m = Meter.new()
      local slips = drive(m, piecewise(0, { { launchAt, 0 }, { 60, a } }), { fps = fps, duration = 22 })
      local slip = slips[1]
      expect(slip.kind).toBe("standing")
      expect(slip.rollout).toBe(false)
      expect(slip.startT).toBeNear(launchAt, MS)
      local r060 = result(slip, "0-60mph")
      expect(r060.timeS).toBeNear(tToSpeed(a, 60 * MPH), MS)
      expect(r060.distM).toBeNear((60 * MPH) ^ 2 / (2 * a), 0.01)
      expect(r060.valid).toBe(true)
      expect(result(slip, "0-100kmh").timeS).toBeNear(tToSpeed(a, 100 * KMH), MS)
      local eighth, quarter = result(slip, "eighth"), result(slip, "quarter")
      expect(eighth.timeS).toBeNear(tToDist(a, MILE / 8), MS)
      expect(eighth.trapMps).toBeNear(a * tToDist(a, MILE / 8), 0.01)
      expect(quarter.timeS).toBeNear(tToDist(a, MILE / 4), MS)
      expect(quarter.trapMps).toBeNear(a * tToDist(a, MILE / 4), 0.01)
      expect(quarter.distM).toBeNear(MILE / 4, 0.001)
    end)

    it("times the rolling ranges inside a standing run at " .. fps .. " fps", function()
      local m = Meter.new()
      local slips = drive(m, piecewise(0, { { launchAt, 0 }, { 60, a } }), { fps = fps, duration = 22 })
      local slip = slips[1]
      expect(result(slip, "60-100mph").timeS).toBeNear(40 * MPH / a, MS)
      expect(result(slip, "60-100mph").startMps).toBeNear(60 * MPH, 1e-9)
      expect(result(slip, "60-130mph").timeS).toBeNear(70 * MPH / a, MS)
      expect(result(slip, "100-200kmh").timeS).toBeNear(100 * KMH / a, MS)
      expect(slip.endReason).toBe("complete")
    end)
  end

  it("stays ms-accurate with uneven frame times", function()
    local seed = 12345
    local t = 0
    local times = { [0] = 0 }
    for i = 1, 4000 do
      seed = (seed * 1103515245 + 12345) % 2147483648
      t = t + 1 / 144 + (seed / 2147483648) * (1 / 20 - 1 / 144)
      times[i] = t
    end
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { launchAt, 0 }, { 60, a } }),
      { duration = 22, dts = function(i) return times[i] end })
    expect(result(slips[1], "0-60mph").timeS).toBeNear(tToSpeed(a, 60 * MPH), MS)
    expect(result(slips[1], "quarter").timeS).toBeNear(tToDist(a, MILE / 4), MS)
  end)

  it("stays within a millisecond for a realistic, fading acceleration", function()
    -- v = V (1 - e^(-t/tau)): strong launch that fades with speed.
    local V, tau = 80, 9
    local function profile(t)
      local x = t - launchAt
      if x <= 0 then return 0, 0 end
      return V * (1 - math.exp(-x / tau)), V * (x - tau * (1 - math.exp(-x / tau)))
    end
    local function tAtSpeed(v) return -tau * math.log(1 - v / V) end
    local function tAtDist(d)
      local x = 10
      for _ = 1, 60 do
        local f = V * (x - tau * (1 - math.exp(-x / tau))) - d
        x = x - f / (V * (1 - math.exp(-x / tau)))
      end
      return x
    end
    for _, fps in ipairs({ 20, 60, 144 }) do
      local m = Meter.new()
      local slips = drive(m, profile, { fps = fps, duration = 40 })
      local slip = slips[1]
      expect(result(slip, "0-60mph").timeS).toBeNear(tAtSpeed(60 * MPH), MS)
      expect(result(slip, "60-130mph").timeS).toBeNear(tAtSpeed(130 * MPH) - tAtSpeed(60 * MPH), MS)
      local q = result(slip, "quarter")
      expect(q.timeS).toBeNear(tAtDist(MILE / 4), MS)
      expect(q.trapMps).toBeNear(V * (1 - math.exp(-tAtDist(MILE / 4) / tau)), 0.01)
    end
  end)
end)

describe("dragy meter: rollout", function()
  local a, launchAt = 6.0, 1.113
  for _, fps in ipairs({ 20, 60, 144 }) do
    it("starts the clock one foot after launch at " .. fps .. " fps", function()
      local m = Meter.new({ rollout = true })
      local slips = drive(m, piecewise(0, { { launchAt, 0 }, { 60, a } }), { fps = fps, duration = 22 })
      local slip = slips[1]
      local tR = tToDist(a, FOOT)
      expect(slip.rollout).toBe(true)
      expect(slip.rolloutM).toBeNear(FOOT, 1e-12)
      expect(slip.startT).toBeNear(launchAt + tR, MS)
      local r = result(slip, "0-60mph")
      expect(r.timeS).toBeNear(tToSpeed(a, 60 * MPH) - tR, MS)
      expect(r.startMps).toBeNear(a * tR, 0.001)
      -- The quarter mile is measured from the rollout point, like a drag strip's stage beam.
      expect(result(slip, "quarter").timeS).toBeNear(tToDist(a, MILE / 4 + FOOT) - tR, MS)
      -- Rolling ranges are not affected.
      expect(result(slip, "60-100mph").timeS).toBeNear(40 * MPH / a, MS)
    end)
  end

  it("applies from the next run and is off by default", function()
    local m = Meter.new()
    expect(m.opts.rollout).toBe(false)
    m:setOptions({ rollout = true })
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 60, 6 } }), { duration = 22 })
    expect(slips[1].rollout).toBe(true)
  end)
end)

describe("dragy meter: rolling starts", function()
  it("times 60-100 mph from a roll, without standing results", function()
    local a, cruise = 4.0, 50 * MPH
    local m = Meter.new()
    local slips = drive(m, piecewise(cruise, { { 2.371, 0 }, { 30, a } }), { fps = 20, duration = 25 })
    local slip = slips[1]
    expect(slip.kind).toBe("rolling")
    expect(result(slip, "0-60mph")).toBeNil()
    expect(result(slip, "quarter")).toBeNil()
    expect(result(slip, "60-100mph").timeS).toBeNear(40 * MPH / a, MS)
    expect(result(slip, "60-130mph").timeS).toBeNear(70 * MPH / a, MS)
    expect(result(slip, "100-200kmh").timeS).toBeNear(100 * KMH / a, MS)
    expect(slip.startT).toBeNear(2.371 + 10 * MPH / a, MS)
  end)

  it("skips ranges whose lower bound was already passed", function()
    -- Starts at 61 mph: crosses 100 km/h (62.1 mph) but never 60 mph upward.
    local m = Meter.new()
    local slips = drive(m, piecewise(61 * MPH, { { 1.0, 0 }, { 30, 4 } }), { duration = 25 })
    expect(result(slips[1], "60-100mph")).toBeNil()
    expect(result(slips[1], "100-200kmh").timeS).toBeNear(100 * KMH / 4, MS)
    expect(slips[1].endReason).toBe("complete")
  end)

  it("does not report anything for an acceleration that reaches no target", function()
    local m = Meter.new()
    local slips, outs = drive(m, piecewise(50 * MPH, { { 1.0, 0 }, { 3, 2 }, { 5, -3 } }), { duration = 9 })
    expect(#slips).toBe(0)
    local discarded = 0
    for _, o in ipairs(outs) do discarded = discarded + #(o.discarded or {}) end
    expect(discarded).toBe(1)
  end)
end)

describe("dragy meter: braking", function()
  for _, fps in ipairs({ 20, 60, 144 }) do
    it("times 60-0 mph and the stopping distance at " .. fps .. " fps", function()
      local decel = 9.0
      local m = Meter.new()
      local slips = drive(m, piecewise(70 * MPH, { { 2.137, 0 }, { 30, -decel } }), { fps = fps, duration = 10 })
      local slip = ofKind(slips, "brake")
      local r = result(slip, "60-0mph")
      expect(r.timeS).toBeNear(60 * MPH / decel, MS)
      expect(r.distM).toBeNear((60 * MPH) ^ 2 / (2 * decel), 0.005)
      expect(r.rankBy).toBe("distM")
      expect(r.valid).toBe(true)
      expect(slip.endReason).toBe("stopped")
    end)
  end

  it("finds the stop whether the last sample is slowly rolling or already at zero", function()
    -- Different phase offsets put the stop at different points between 20 fps frames.
    for k = 0, 9 do
      local cruise = 2.1 + k * 0.0053
      local m = Meter.new()
      local slips = drive(m, piecewise(70 * MPH, { { cruise, 0 }, { 30, -9 } }), { fps = 20, duration = 10 })
      local r = result(ofKind(slips, "brake"), "60-0mph")
      expect(r.timeS).toBeNear(60 * MPH / 9, MS)
      expect(r.distM).toBeNear((60 * MPH) ^ 2 / 18, 0.01)
    end
  end)

  it("ignores a gentle stop", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(65 * MPH, { { 1.0, 0 }, { 40, -2.0 } }), { duration = 18 })
    expect(ofKind(slips, "brake")).toBeNil()
  end)

  it("abandons braking when the driver accelerates again, and marks small rises invalid", function()
    local m = Meter.new()
    -- Re-accelerates by 4.5 m/s, but stays below 60 mph, so no second test starts.
    local slips = drive(m, piecewise(65 * MPH, { { 1.0, 0 }, { 1.0, -8 }, { 1.5, 3 }, { 10, -8 } }),
      { duration = 12 })
    expect(ofKind(slips, "brake")).toBeNil()
    m = Meter.new()
    slips = drive(m, piecewise(65 * MPH, { { 1.0, 0 }, { 1.0, -8 }, { 0.5, 3 }, { 10, -8 } }), { duration = 12 })
    local r = result(ofKind(slips, "brake"), "60-0mph")
    expect(r.valid).toBe(false)
    expect(r.invalidReason).toContain("rose")
  end)

  it("abandons braking that takes too long", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(61 * MPH, { { 1.0, 0 }, { 0.2, -8 }, { 30, 0 }, { 5, -9 } }),
      { duration = 30 })
    expect(ofKind(slips, "brake")).toBeNil()
  end)
end)

describe("dragy meter: standstill and launch rules", function()
  it("does not start on jitter at rest", function()
    local m = Meter.new()
    local slips = drive(m, function(t)
      return (math.floor(t * 60) % 2 == 0) and 0.15 or 0.0, t * 0.01
    end, { duration = 5 })
    expect(#slips).toBe(0)
    expect(m:live().state).toBe("ready")
  end)

  it("needs the car to stand for STANDSTILL_HOLD_S first", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { Meter.STANDSTILL_HOLD_S * 0.5, 0 }, { 20, 6 } }),
      { duration = 12 })
    expect(#slips).toBe(1)
    expect(slips[1].kind).toBe("rolling") -- only the rolling ranges, no standing start
  end)

  it("treats a slow creep as no standing start", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 0.1, 4 }, { 2.0, 0 }, { 20, 6 } }), { duration = 12 })
    for _, s in ipairs(slips) do expect(s.kind == "standing").toBe(false) end
  end)

  it("reports ready, launching, running and braking in the live state", function()
    local m = Meter.new()
    local seen = {}
    drive(m, piecewise(0, { { 1.0, 0 }, { 6, 6 }, { 10, -9 } }), {
      fps = 60, duration = 12,
      each = function(meter) seen[meter:live().state] = true end,
    })
    expect(seen.ready).toBe(true)
    expect(seen.launching).toBe(true)
    expect(seen.running).toBe(true)
    expect(seen.braking).toBe(true)
  end)

  it("lists armed and done targets, elapsed time and the last split while running", function()
    local m = Meter.new()
    local live
    drive(m, piecewise(0, { { 1.0, 0 }, { 60, 6 } }), {
      duration = 6.0, each = function(meter) live = meter:live() end,
    })
    expect(live.state).toBe("running")
    expect(live.kind).toBe("standing")
    expect(live.elapsedS).toBeNear(5.0, 0.02)
    expect(live.done).toContain("0-60mph")
    expect(live.armed).toContain("quarter")
    expect(live.armed).toContain("60-100mph")
    expect(live.lastSplit.id).toBe("0-100kmh")
    expect(live.lastSplit.timeS).toBeNear(100 * KMH / 6, MS)
  end)
end)

describe("dragy meter: how runs end", function()
  it("ends on a lift", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 5, 6 }, { 10, -2 } }), { duration = 10 })
    expect(slips[1].endReason).toBe("lift")
    expect(slips[1].peakMps).toBeNear(30, 0.05)
    expect(result(slips[1], "0-60mph")).toBeTruthy()
    expect(result(slips[1], "quarter")).toBeNil()
  end)

  it("ends when the car stops again before the lift rule triggers", function()
    -- Tiny peak (2.5 m/s): stopping drops less than LIFT_DROP_MPS below it, so the
    -- standstill rule ends the run. A custom 0-5 mph target makes it reportable.
    local defs = { { id = "0-5mph", label = "0-5 mph", kind = "accel", from = 0, to = 5 * MPH, standing = true },
      { id = "quarter", label = "1/4 mile", kind = "distance", distM = MILE / 4, standing = true } }
    local m = Meter.new({ measurements = defs })
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 1.0, 2.5 }, { 2, -2.5 } }), { duration = 6 })
    expect(slips[1].endReason).toBe("stopped")
    expect(result(slips[1], "0-5mph").timeS).toBeNear(5 * MPH / 2.5, MS)
  end)

  it("times out a run that never ends", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 5, 6 }, { 100, 0 } }), { duration = 70, fps = 20 })
    expect(slips[1].endReason).toBe("timeout")
    expect(slips[1].durationS).toBeNear(Meter.RUN_TIMEOUT_S, 0.1)
    expect(result(slips[1], "quarter")).toBeTruthy()
  end)

  it("ends as complete when every target is done", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 60, 7 } }), { duration = 15 })
    expect(slips[1].endReason).toBe("complete")
    expect(#slips[1].results).toBe(7)
  end)
end)

describe("dragy meter: invalidation", function()
  it("marks a range invalid when speed dips inside it, and keeps earlier results valid", function()
    local m = Meter.new()
    -- 0-60 done at 4.47 s; at 7 s a 1.5 m/s dip, then accelerate on through 100 mph.
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 6, 6 }, { 0.75, -2 }, { 30, 6 } }), { duration = 20 })
    local slip = slips[1]
    expect(result(slip, "0-60mph").valid).toBe(true)
    local r = result(slip, "60-100mph")
    expect(r.valid).toBe(false)
    expect(r.invalidReason).toContain("dropped")
    expect(r.invalidMps).toBeNear(1.5, 0.05)
  end)

  it("tolerates a small shift dip", function()
    local m = Meter.new()
    local slips = drive(m, piecewise(0, { { 1.0, 0 }, { 6, 6 }, { 0.25, -2 }, { 30, 6 } }), { duration = 20 })
    expect(result(slips[1], "60-100mph").valid).toBe(true)
  end)
end)

describe("dragy meter: slope", function()
  local profile = piecewise(0, { { 1.0, 0 }, { 60, 6 } })
  it("records elevation change and grade, and flags steep runs", function()
    local m = Meter.new()
    local slips = drive(m, profile, { duration = 15, grade = 0.02, z0 = 100 })
    local q = result(slips[1], "quarter")
    expect(q.gradePct).toBeNear(2.0, 0.01)
    expect(q.elevM).toBeNear(0.02 * MILE / 4, 0.01)
    expect(q.slopeFlag).toBe(true)
    expect(slips[1].slopeLimitPct).toBe(Meter.DEFAULT_SLOPE_LIMIT_PCT)
  end)

  it("does not flag a gentle grade, flags a steep downhill, and honours the limit", function()
    local m = Meter.new()
    local slips = drive(m, profile, { duration = 15, grade = 0.005 })
    expect(result(slips[1], "quarter").slopeFlag).toBe(false)
    m = Meter.new()
    slips = drive(m, profile, { duration = 15, grade = -0.03 })
    expect(result(slips[1], "quarter").gradePct).toBeNear(-3.0, 0.01)
    expect(result(slips[1], "quarter").slopeFlag).toBe(true)
    m = Meter.new({ slopeLimitPct = 5 })
    slips = drive(m, profile, { duration = 15, grade = -0.03 })
    expect(result(slips[1], "quarter").slopeFlag).toBe(false)
  end)
end)

describe("dragy meter: bad samples", function()
  local a = 6.0
  local profile = piecewise(0, { { 1.0, 0 }, { 60, a } })

  it("rejects malformed samples without disturbing a run", function()
    local m = Meter.new()
    local bad = {
      [200] = { t = 0 / 0, speed = 1, dist = 1, z = 0 },
      [210] = { t = 1, speed = math.huge, dist = 1, z = 0 },
      [220] = "nope",
      [230] = { t = 1, speed = 98633, dist = 1, z = 0 }, -- M0's garbage first velocity
      [240] = { t = 1, speed = -1, dist = 1, z = 0 },
      [250] = { t = 1, speed = 1, z = 0 },
    }
    local slips = drive(m, profile, {
      duration = 15,
      mutate = function(s, i)
        if bad[i] then
          expect(m:update(bad[i]).accepted).toBe(false)
        end
        return s
      end,
    })
    expect(result(slips[1], "0-60mph").timeS).toBeNear(tToSpeed(a, 60 * MPH), MS)
    expect(result(slips[1], "quarter").timeS).toBeNear(tToDist(a, MILE / 4), MS)
    expect(m:stats().rejected >= 6).toBe(true)
  end)

  it("rejects a single speed spike, time going backwards and distance going backwards", function()
    local m = Meter.new()
    m:update({ t = 0, speed = 10, dist = 0, z = 0 })
    m:update({ t = 0.1, speed = 10, dist = 1, z = 0 })
    expect(m:update({ t = 0.1, speed = 10, dist = 1, z = 0 }).reason).toBe("duplicate")
    expect(m:update({ t = 0.2, speed = 40, dist = 2, z = 0 }).reason).toBe("speed jump")
    expect(m:update({ t = 0.05, speed = 10, dist = 3, z = 0 }).reason).toBe("time went backwards")
    local ok = m:update({ t = 0.3, speed = 10, dist = 3, z = 0 })
    expect(ok.accepted).toBe(true)
    expect(ok.reset).toBeNil()
    expect(m:update({ t = 0.4, speed = 10, dist = 0.5, z = 0 }).reason).toBe("distance decreased")
  end)

  it("resynchronises after repeated rejections (a crash is real)", function()
    local m = Meter.new()
    m:update({ t = 0, speed = 30, dist = 0, z = 0 })
    m:update({ t = 0.02, speed = 30, dist = 0.6, z = 0 })
    expect(m:update({ t = 0.04, speed = 0, dist = 1.0, z = 0 }).accepted).toBe(false)
    expect(m:update({ t = 0.06, speed = 0, dist = 1.0, z = 0 }).accepted).toBe(false)
    local out = m:update({ t = 0.08, speed = 0, dist = 1.0, z = 0 })
    expect(out.accepted).toBe(true)
    expect(out.reset).toBe("resync")
  end)

  it("resets on a teleport and on a long gap, dropping the run", function()
    local m = Meter.new()
    local slips, outs = drive(m, profile, {
      duration = 15,
      mutate = function(s) if s.t >= 4 then s.dist = s.dist + 500 end end,
    })
    local resets = {}
    for _, o in ipairs(outs) do if o.reset then resets[#resets + 1] = o.reset end end
    expect(resets).toEqual({ "teleport" })
    -- The run was dropped: no 1/4 mile from the aborted launch.
    for _, s in ipairs(slips) do expect(result(s, "quarter")).toBeNil() end
    expect(m:live().state).toBe("idle")

    m = Meter.new()
    m:update({ t = 0, speed = 10, dist = 0, z = 0 })
    expect(m:update({ t = 2.5, speed = 10, dist = 25, z = 0 }).reset).toBe("gap")
    m = Meter.new()
    m:update({ t = 0, speed = 10, dist = 0, z = 0 })
    expect(m:update({ t = 0.02, speed = 10, dist = 0.2, z = 30 }).reset).toBe("teleport")
  end)

  it("copies samples instead of keeping the caller's table", function()
    local m = Meter.new()
    local s = { t = 0, speed = 0, dist = 0, z = 0 }
    m:update(s)
    s.t, s.dist = 99, 999
    expect(m:update({ t = 0.1, speed = 0, dist = 0, z = 0 }).accepted).toBe(true)
  end)

  it("reset() forgets the run but keeps the last timeslip", function()
    local m = Meter.new()
    drive(m, profile, { duration = 15 })
    expect(m.lastTimeslip).toBeTruthy()
    m:reset("test")
    expect(m:live().state).toBe("idle")
    expect(m.lastTimeslip).toBeTruthy()
  end)
end)

describe("dragy meter: display helpers", function()
  it("formats times, speeds, distances and grades in both units", function()
    expect(Meter.formatTime(4.4704)).toBe("4.47 s")
    expect(Meter.formatTime(11.5812, 3)).toBe("11.581 s")
    expect(Meter.formatTime(nil)).toBe("--")
    expect(Meter.formatSpeed(60 * MPH, "mph")).toBe("60.0 mph")
    expect(Meter.formatSpeed(100 * KMH, "kmh")).toBe("100.0 km/h")
    expect(Meter.formatSpeed(0 / 0, "kmh")).toBe("--")
    expect(Meter.formatDistance(36.0, "kmh")).toBe("36.0 m")
    expect(Meter.formatDistance(FOOT * 118, "mph")).toBe("118 ft")
    expect(Meter.formatDistance(10, "bogus")).toBe("33 ft")
    expect(Meter.formatGrade(1.23)).toBe("+1.2%")
    expect(Meter.formatGrade(-0.4)).toBe("-0.4%")
    expect(Meter.formatGrade(-0.01)).toBe("+0.0%")
    expect(Meter.otherUnit("mph")).toBe("kmh")
    expect(Meter.otherUnit("kmh")).toBe("mph")
    expect(Meter.stateLabel("running")).toBe("RUN")
    expect(Meter.stateLabel(nil)).toBe("IDLE")
  end)

  it("builds a timeslip row with mph first and km/h second", function()
    local row = Meter.displayRow({
      id = "quarter", label = "1/4 mile", timeS = 11.5812, distM = MILE / 4, trapMps = 69.49, gradePct = 1.4,
      slopeFlag = true, valid = true, rankBy = "timeS", decimals = 3,
    }, "mph", { timeS = 11.402, decimals = 3, rankBy = "timeS" }, true)
    expect(row.time).toBe("11.581 s")
    expect(row.trap).toBe("155.4 mph")
    expect(row.trapAlt).toBe("250.2 km/h")
    expect(row.grade).toBe("+1.4%")
    expect(row.slopeFlag).toBe(true)
    expect(row.pb).toBe(true)
    expect(row.best).toBe("11.402 s")
    local brake = Meter.displayRow({ id = "60-0mph", label = "60-0 mph", timeS = 2.98, distM = 39.9,
      rankBy = "distM", valid = false, invalidReason = "speed rose inside the range", invalidMps = 1.2 }, "kmh",
      { distM = 38.0, rankBy = "distM" })
    expect(brake.dist).toBe("39.9 m")
    expect(brake.distAlt).toBe("131 ft")
    expect(brake.best).toBe("38.0 m")
    expect(brake.headline).toBe("dist")
    expect(brake.invalid).toContain("4.3 km/h")
    expect(brake.trap).toBeNil()
  end)

  it("never fails on partial data", function()
    local row = Meter.displayRow(nil, nil)
    expect(row.time).toBe("--")
    local live = Meter.displayLive(nil, "kmh")
    expect(live.speed).toBe("--")
    expect(live.speedUnit).toBe("km/h")
    live = Meter.displayLive({ speedMps = 26.8224, state = "running", elapsedS = 3.456,
      lastSplit = { label = "0-60 mph", timeS = 4.4704 } }, "mph")
    expect(live.speed).toBe("60")
    expect(live.speedAlt).toBe("97 km/h")
    expect(live.elapsed).toBe("3.46")
    expect(live.stateLabel).toBe("RUN")
    expect(live.split).toBe("0-60 mph  4.47 s")
  end)
end)

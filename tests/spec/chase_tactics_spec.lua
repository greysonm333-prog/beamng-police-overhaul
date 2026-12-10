-- pog_chase_tactics: picking intercept, follow, trail or PIT.
local T = require("modfile")("lua/ge/extensions/pog/chase/tactics.lua")

-- A serious chase with the unit right behind, lined up, on a straight road: PIT-ready once settled.
local function inp(over)
  local base = {
    t = 0, seen = true, dist = 15, suspectSpeed = 15, suspectRoadDist = 0, unitRoadDist = 0,
    intercept = nil, along = -12, lateral = 0.5, relHeading = 0.05, straightAhead = true,
    heatLevel = 3, pursuitAge = 90, pitEnabled = true,
  }
  for k, v in pairs(over or {}) do base[k] = v end
  return base
end

-- Run decide() every 0.1 s from t0 to t1 with inputs from fn(t) (or a fixed table).
local function run(tac, t0, t1, fn)
  local d
  for i = 0, math.floor((t1 - t0) / 0.1 + 0.5) do
    local t = t0 + i * 0.1
    local x = type(fn) == "function" and fn(t) or inp(fn)
    x.t = t
    d = T.decide(tac, x)
  end
  return d
end

describe("pog_chase_tactics", function()
  describe("intercept and follow", function()
    it("goes for the intercept point when far, follows when close, with hysteresis", function()
      local tac = T.new()
      local ic = { node = "n7", reachable = true }
      local d = T.decide(tac, inp({ t = 0, dist = 150, intercept = ic, pitEnabled = false }))
      expect(d.mode).toBe("intercept")
      expect(d.node).toBe("n7")
      expect(d.changed).toBe(true)
      -- 60 m: still intercept (exit threshold is 45 m)
      d = run(tac, 0.1, 3, { dist = 60, intercept = ic, pitEnabled = false })
      expect(d.mode).toBe("intercept")
      d = run(tac, 3.1, 4, { dist = 40, intercept = ic, pitEnabled = false })
      expect(d.mode).toBe("follow")
      -- 60 m again: follow (enter threshold is 80 m)
      d = run(tac, 4.1, 8, { dist = 60, intercept = ic, pitEnabled = false })
      expect(d.mode).toBe("follow")
    end)

    it("follows when no reachable intercept point exists", function()
      local tac = T.new()
      expect(T.decide(tac, inp({ dist = 200, pitEnabled = false })).mode).toBe("follow")
      local tac2 = T.new()
      expect(T.decide(tac2, inp({ dist = 200, intercept = { node = "a", reachable = false }, pitEnabled = false }))
        .mode).toBe("follow")
    end)

    it("keeps a choice for the hold time, but updates the intercept node", function()
      local tac = T.new()
      T.decide(tac, inp({ t = 0, dist = 150, intercept = { node = "a", reachable = true }, pitEnabled = false }))
      local d = T.decide(tac, inp({ t = 0.5, dist = 20, intercept = { node = "b", reachable = true },
        pitEnabled = false }))
      expect(d.mode).toBe("intercept")
      expect(d.node).toBe("b")
      d = T.decide(tac, inp({ t = 2.5, dist = 20, pitEnabled = false }))
      expect(d.mode).toBe("follow")
    end)
  end)

  describe("off-road", function()
    it("switches to trail at once when the suspect leaves the road, back with hysteresis", function()
      local tac = T.new()
      T.decide(tac, inp({ t = 0, dist = 150, intercept = { node = "a", reachable = true } }))
      local d = T.decide(tac, inp({ t = 0.2, suspectRoadDist = 20 }))
      expect(d.mode).toBe("trail")
      expect(d.reason).toBe("suspect off-road")
      expect(T.decide(tac, inp({ t = 0.4, suspectRoadDist = 4, pitEnabled = false })).mode).toBe("trail")
      expect(T.decide(tac, inp({ t = 0.6, suspectRoadDist = 1, pitEnabled = false })).mode).toBe("follow")
    end)

    it("trails when the unit itself is off the road", function()
      local d = T.decide(T.new(), inp({ unitRoadDist = 30 }))
      expect(d.mode).toBe("trail")
      expect(d.reason).toBe("unit off-road")
    end)

    it("treats an unknown road distance as on the road", function()
      expect(T.decide(T.new(), inp({ suspectRoadDist = nil, unitRoadDist = nil, pitEnabled = false })).mode)
        .toBe("follow")
    end)
  end)

  describe("PIT", function()
    it("starts only after steady following, on the side the unit is on", function()
      local tac = T.new()
      local d = T.decide(tac, inp({ t = 0 }))
      expect(d.mode).toBe("follow")
      d = run(tac, 0.1, 2.9, {})
      expect(d.mode).toBe("follow")
      d = run(tac, 3.0, 3.2, {})
      expect(d.mode).toBe("pit")
      expect(d.side).toBe("left")
      expect(tac.pit.attempts).toBe(1)
      local tac2 = T.new()
      d = run(tac2, 0, 3.5, { lateral = -1 })
      expect(d.side).toBe("right")
    end)

    it("is blocked when it would not be realistic", function()
      local blocked = {
        { pitEnabled = false }, { seen = false }, { heatLevel = 1, pursuitAge = 10 },
        { suspectSpeed = 5 }, { suspectSpeed = 45 }, { along = -40 }, { along = 6 }, { lateral = 6 },
        { relHeading = 0.6 }, { straightAhead = false },
      }
      for _, over in ipairs(blocked) do
        local d = run(T.new(), 0, 5, over)
        expect(d.mode).toBe("follow")
      end
      -- a pursuit that has run for 20 s is serious enough even at low heat
      expect(run(T.new(), 0, 5, { heatLevel = 1, pursuitAge = 25 }).mode).toBe("pit")
    end)

    it("ends on the driver's result, then cools down and caps attempts", function()
      local tac = T.new()
      run(tac, 0, 3.5, {})
      expect(tac.mode).toBe("pit")
      -- telemetry: still aligning, then cleared with a spin
      expect(T.decide(tac, inp({ t = 4, pitPhase = "align" })).mode).toBe("pit")
      local d = T.decide(tac, inp({ t = 5, pitPhase = "clear", pitResult = "spun" }))
      expect(d.mode).toBe("follow")
      expect(d.pitEnded).toBe("spun")
      expect(T.status(tac).pitLastResult).toBe("spun")
      -- cooldown: no new attempt for 8 s
      d = run(tac, 5.1, 12.5, {})
      expect(d.mode).toBe("follow")
      d = run(tac, 12.6, 14, {})
      expect(d.mode).toBe("pit")
      expect(tac.pit.attempts).toBe(2)
      -- a unit keeps trying: eight attempts per pursuit, not three
      local t = 14
      for n = 3, 8 do
        T.decide(tac, inp({ t = t + 1, pitPhase = "clear", pitResult = "pushed" }))
        d = run(tac, t + 1.1, t + 12, {})
        t = t + 12
        expect(d.mode).toBe("pit")
        expect(tac.pit.attempts).toBe(n)
      end
      T.decide(tac, inp({ t = t + 1, pitPhase = "clear", pitResult = "alignTimeout" }))
      d = run(tac, t + 1.1, t + 60, {})
      expect(d.mode).toBe("follow")
      expect(T.status(tac).pitAttempts).toBe(8)
    end)

    it("is called off when it turns unsafe", function()
      local cases = {
        { over = { suspectSpeed = 45 }, why = "too fast" },
        { over = { seen = false }, why = "lost sight" },
        { over = { pitEnabled = false }, why = "disabled" },
        { over = { suspectRoadDist = 20 }, why = "off-road", mode = "trail" },
      }
      for _, case in ipairs(cases) do
        local tac = T.new()
        run(tac, 0, 3.5, {})
        expect(tac.mode).toBe("pit")
        local x = inp(case.over)
        x.t = 4
        local d = T.decide(tac, x)
        expect(d.mode).toBe(case.mode or "follow")
        expect(tac.pit.lastResult).toBe(case.why)
      end
    end)

    it("pushes from the side the PIT rules picked, whatever side the unit is on", function()
      local d = run(T.new(), 0, 3.5, { lateral = 0.5, pitSide = "right" })
      expect(d.mode).toBe("pit")
      expect(d.side).toBe("right")
    end)

    it("takes its speed limit from the PIT rules", function()
      expect(run(T.new(), 0, 3.5, { suspectSpeed = 21, pitMaxSpeed = 20 }).mode).toBe("follow")
      local tac = T.new()
      expect(run(tac, 0, 3.5, { suspectSpeed = 28, pitMaxSpeed = 31 }).mode).toBe("pit")
      expect(run(tac, 3.6, 4, { suspectSpeed = 33, pitMaxSpeed = 31 }).mode).toBe("pit")
      expect(run(tac, 4.1, 4.2, { suspectSpeed = 35, pitMaxSpeed = 31 }).mode).toBe("follow")
      expect(tac.pit.lastResult).toBe("too fast")
    end)

    it("reports why the rules called a running PIT off", function()
      local tac = T.new()
      run(tac, 0, 3.5, {})
      local d = run(tac, 3.6, 3.7, { pitEnabled = false, pitWhy = "bystanders" })
      expect(d.mode).toBe("follow")
      expect(tac.pit.lastResult).toBe("bystanders")
    end)

    it("is called off when the suspect slows to a crawl before the push (it gets boxed in instead)", function()
      local tac = T.new()
      run(tac, 0, 3.5, {})
      expect(run(tac, 3.6, 3.8, { suspectSpeed = 7, pitPhase = "align" }).mode).toBe("pit")
      local d = run(tac, 3.9, 4.0, { suspectSpeed = 5, pitPhase = "align" })
      expect(d.mode).toBe("follow")
      expect(tac.pit.lastResult).toBe("too slow")
      -- during the push the car slows because it is being turned: carry on
      tac = T.new()
      run(tac, 0, 3.5, {})
      expect(run(tac, 3.6, 4.0, { suspectSpeed = 5, pitPhase = "contact" }).mode).toBe("pit")
    end)

    it("times out when the driver never reports an end", function()
      local tac = T.new()
      run(tac, 0, 3.5, {})
      local d = run(tac, 3.6, 18.8, { pitPhase = "contact" })
      expect(d.mode).toBe("pit")
      d = run(tac, 18.9, 20, { pitPhase = "contact" })
      expect(d.mode).toBe("follow")
      expect(tac.pit.lastResult).toBe("timeout")
    end)
  end)

  describe("controller fallback", function()
    it("hands an off-road chase to vanilla AI for a while when our controller gives up", function()
      local tac = T.new()
      expect(T.decide(tac, inp({ t = 0, suspectRoadDist = 30 })).mode).toBe("trail")
      local d = T.decide(tac, inp({ t = 1, suspectRoadDist = 30, controllerFailed = true }))
      expect(d.mode).toBe("follow")
      expect(d.reason).toBe("follow (driver backoff)")
      expect(run(tac, 1.1, 8.9, { suspectRoadDist = 30 }).mode).toBe("follow")
      expect(run(tac, 9.0, 9.2, { suspectRoadDist = 30 }).mode).toBe("trail")
    end)

    it("ends a PIT whose driver aborted, and starts no new one during the backoff", function()
      local tac = T.new()
      run(tac, 0, 3.5, {})
      expect(tac.mode).toBe("pit")
      local d = T.decide(tac, inp({ t = 4, controllerFailed = true }))
      expect(d.mode).toBe("follow")
      expect(tac.pit.lastResult).toBe("driver abort")
    end)
  end)

  describe("geometry helpers", function()
    it("puts the unit in the suspect's frame", function()
      local along, lateral = T.frame({ x = 0, y = 0 }, { x = 0, y = 2 }, { x = -1, y = -10 })
      expect(along).toBeNear(-10, 1e-9)
      expect(lateral).toBeNear(1, 1e-9) -- west of a northbound car is its left
      expect(T.frame({ x = 0, y = 0 }, { x = 0, y = 0 }, { x = 1, y = 1 })).toBeNil()
    end)

    it("wraps heading differences", function()
      expect(T.headingDiff({ x = 1, y = 0 }, { x = 0, y = 1 })).toBeNear(-math.pi / 2, 1e-9)
      expect(math.abs(T.headingDiff({ x = -1, y = 0.001 }, { x = -1, y = -0.001 })) < 0.01).toBe(true)
    end)

    it("reset forgets the pursuit but keeps overrides", function()
      local tac = T.new({ pitCooldownS = 5 })
      run(tac, 0, 3.5, {})
      T.reset(tac)
      expect(tac.mode).toBeNil()
      expect(tac.pit.attempts).toBe(0)
      expect(tac.cfg.pitCooldownS).toBe(5)
    end)
  end)
end)

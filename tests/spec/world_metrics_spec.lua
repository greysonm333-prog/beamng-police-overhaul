local metrics = require("modfile")("lua/ge/extensions/pog/spike/world/metrics.lua")

local function p(x, y, z)
  return { x = x, y = y, z = z or 0 }
end

describe("vectors", function()
  it("measures 3D distance", function()
    expect(metrics.distance(p(0, 0, 0), p(3, 4, 12))).toBeNear(13, 1e-12)
  end)

  it("normalizes and reports length", function()
    local u, len = metrics.normalize(p(0, 3, 4))
    expect(len).toBeNear(5, 1e-12)
    expect(u.y).toBeNear(0.6, 1e-12)
    expect(u.z).toBeNear(0.8, 1e-12)
  end)

  it("returns nil for a zero vector", function()
    local u, len = metrics.normalize(p(0, 0, 0))
    expect(u).toBeNil()
    expect(len).toBe(0)
    expect(metrics.direction(p(1, 1, 1), p(1, 1, 1))).toBeNil()
  end)

  it("gives direction and distance between points", function()
    local dir, dist = metrics.direction(p(1, 1, 0), p(1, 11, 0))
    expect(dist).toBeNear(10, 1e-12)
    expect(dir).toEqual({ x = 0, y = 1, z = 0 })
  end)

  it("measures angles in degrees", function()
    expect(metrics.angleBetweenDeg(p(1, 0, 0), p(0, 1, 0))).toBeNear(90, 1e-9)
    expect(metrics.angleBetweenDeg(p(1, 0, 0), p(2, 0, 0))).toBeNear(0, 1e-6)
    expect(metrics.angleBetweenDeg(p(1, 0, 0), p(-1, 0, 0))).toBeNear(180, 1e-6)
    expect(metrics.angleBetweenDeg(p(1, 0, 0), p(0, 0, 0))).toBeNil()
  end)

  it("tests the view cone with half the FOV", function()
    local inside, angle = metrics.inViewCone(p(0, 0, 0), p(0, 1, 0), 60, p(1, 10, 0))
    expect(inside).toBe(true)
    expect(angle).toBeNear(math.deg(math.atan(0.1)), 1e-9)
    expect((metrics.inViewCone(p(0, 0, 0), p(0, 1, 0), 60, p(10, 10, 0)))).toBe(false) -- 45 deg > 30
    expect((metrics.inViewCone(p(0, 0, 0), p(0, 1, 0), 60, p(0, -10, 0)))).toBe(false)
    expect((metrics.inViewCone(p(0, 0, 0), p(0, 1, 0), 60, p(0, 0, 0)))).toBe(false)
  end)
end)

describe("paths", function()
  it("sums polyline length", function()
    expect(metrics.pathLength({ p(0, 0), p(3, 4), p(3, 10) })).toBeNear(11, 1e-12)
    expect(metrics.pathLength({ p(1, 1) })).toBe(0)
    expect(metrics.pathLength({})).toBe(0)
    expect(metrics.pathLength(nil)).toBe(0)
  end)

  it("sums path length from node ids and counts missing nodes", function()
    local nodes = { a = { pos = p(0, 0) }, b = { pos = p(0, 5) }, c = { pos = p(0, 7) } }
    local len, missing = metrics.pathLengthFromIds({ "a", "b", "c" }, nodes)
    expect(len).toBeNear(7, 1e-12)
    expect(missing).toBe(0)
    len, missing = metrics.pathLengthFromIds({ "a", "zz", "c" }, nodes)
    expect(len).toBe(0)
    expect(missing).toBe(1)
  end)

  it("makes order-independent edge keys", function()
    expect(metrics.edgeKey("a", "b")).toBe(metrics.edgeKey("b", "a"))
    expect(metrics.edgeKey("a", "b") == metrics.edgeKey("a", "c")).toBe(false)
    -- ids containing the separator-free concatenation must not collide
    expect(metrics.edgeKey("ab", "c") == metrics.edgeKey("a", "bc")).toBe(false)
  end)
end)

describe("road accumulator", function()
  -- Square a-b-c-d with a diagonal a-c. Edges stored single-sided like BeamNG,
  -- except a-b which is stored on both nodes to test de-duplication.
  local function graph()
    return {
      a = { pos = p(0, 0), radius = 4, links = {
        b = { drivability = 1, oneWay = false, lanes = "-+", speedLimit = 20 },
        c = { drivability = 0.5, oneWay = true, lanes = "+", speedLimit = 10, type = "private" },
      } },
      b = { pos = p(10, 0), radius = 4, links = { a = { drivability = 1, oneWay = false, lanes = "-+" },
        c = { drivability = 1, oneWay = false, lanes = "--++" } } },
      c = { pos = p(10, 10), radius = 6, links = { d = { drivability = 1 } } },
      d = { pos = p(0, 10), radius = 2, links = { ghost = { drivability = 1 } } },
    }
  end

  local function walk(nodes)
    local acc = metrics.newRoadAccumulator()
    local ids = {}
    for id in pairs(nodes) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      acc:addNode(id, nodes[id], nodes)
    end
    return acc:result()
  end

  it("counts nodes and unique edges", function()
    local r = walk(graph())
    expect(r.nodeCount).toBe(4)
    expect(r.edgeCount).toBe(5) -- a-b, a-c, b-c, c-d, d-ghost
    expect(r.duplicateEdges).toBe(1)
    expect(r.danglingEdges).toBe(1)
  end)

  it("sums total road length over resolvable edges", function()
    local r = walk(graph())
    expect(r.totalLengthMeters).toBeNear(10 + math.sqrt(200) + 10 + 10, 1e-9)
    expect(r.edgeLengthMeters.count).toBe(4)
  end)

  it("inventories node and edge fields with their types", function()
    local r = walk(graph())
    expect(r.nodeFields.pos.count).toBe(4)
    expect(r.nodeFields.pos.types.table).toBe(4)
    expect(r.nodeFields.radius.types.number).toBe(4)
    expect(r.edgeFields.drivability.count).toBe(5)
    expect(r.edgeFields.speedLimit.count).toBe(2)
    expect(r.edgeFields.type.types.string).toBe(1)
  end)

  it("summarizes lanes, one-way, types, drivability and speed limits", function()
    local r = walk(graph())
    expect(r.oneWayEdges).toBe(1)
    expect(r.laneCounts).toEqual({ ["2"] = 1, ["1"] = 1, ["4"] = 1 })
    expect(r.edgeTypes).toEqual({ ["(none)"] = 4, private = 1 })
    expect(r.drivability.min).toBe(0.5)
    expect(r.speedLimitMps.max).toBe(20)
    expect(r.radius.mean).toBeNear(4, 1e-12)
  end)

  it("tracks diagonal extremes for far-apart node pairs", function()
    local r = walk(graph())
    expect(r.extremes.minSum.id).toBe("a")
    expect(r.extremes.maxSum.id).toBe("c")
    expect(r.extremes.minDiff.id).toBe("d")
    expect(r.extremes.maxDiff.id).toBe("b")
  end)

  it("tolerates nodes without position or links", function()
    local r = walk({ x = { radius = 1 }, y = { pos = p(1, 1), links = "bad" } })
    expect(r.nodeCount).toBe(2)
    expect(r.nodesWithoutPos).toBe(1)
    expect(r.edgeCount).toBe(0)
    expect(r.totalLengthMeters).toBe(0)
  end)
end)

describe("statistics", function()
  it("computes nearest-rank percentiles", function()
    local sorted = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }
    expect(metrics.percentile(sorted, 50)).toBe(5)
    expect(metrics.percentile(sorted, 95)).toBe(10)
    expect(metrics.percentile(sorted, 0)).toBe(1)
    expect(metrics.percentile(sorted, 100)).toBe(10)
    expect(metrics.percentile({}, 50)).toBeNil()
  end)

  it("summarizes without mutating the input", function()
    local values = { 5, 1, 3 }
    local s = metrics.summarize(values)
    expect(s).toEqual({ count = 3, sum = 9, mean = 3, min = 1, max = 5, p50 = 3, p95 = 5 })
    expect(values).toEqual({ 5, 1, 3 })
  end)

  it("summarizes empty input as count 0", function()
    expect(metrics.summarize({})).toEqual({ count = 0 })
    expect(metrics.summarize(nil)).toEqual({ count = 0 })
  end)

  it("rounds numbers and passes others through", function()
    expect(metrics.round(1.23456, 2)).toBe(1.23)
    expect(metrics.round(2.5, 0)).toBe(3)
    expect(metrics.round(1.0004)).toBe(1)
    expect(metrics.round(nil)).toBeNil()
    expect(metrics.round("x")).toBe("x")
    expect(metrics.roundSummary({ count = 2, mean = 1.23456 }, 1)).toEqual({ count = 2, mean = 1.2 })
  end)
end)

describe("sampling", function()
  it("is deterministic per seed and stays in [0, 1)", function()
    local a, b, c = metrics.newLcg(7), metrics.newLcg(7), metrics.newLcg(8)
    local same, differs = true, false
    for _ = 1, 1000 do
      local x, y, z = a(), b(), c()
      if x ~= y then same = false end
      if x ~= z then differs = true end
      expect(x >= 0 and x < 1).toBe(true)
    end
    expect(same).toBe(true)
    expect(differs).toBe(true)
  end)

  it("places ring points within the annulus at the centre height", function()
    local centre = p(100, -50, 12)
    local points = metrics.ringPoints(centre, 200, 30, 250, 1337)
    expect(#points).toBe(200)
    for _, q in ipairs(points) do
      local r = math.sqrt((q.x - centre.x) ^ 2 + (q.y - centre.y) ^ 2)
      expect(r >= 30 - 1e-9 and r <= 250 + 1e-9).toBe(true)
      expect(q.z).toBe(12)
    end
    expect(metrics.ringPoints(centre, 5, 30, 250, 1)).toEqual(metrics.ringPoints(centre, 5, 30, 250, 1))
  end)
end)

describe("raycast interpretation", function()
  it("treats hits near the target as clear", function()
    expect(metrics.isBlocked(100, 100, 3)).toBe(false)
    expect(metrics.isBlocked(150, 100, 3)).toBe(false)  -- miss returns >= length
    expect(metrics.isBlocked(98, 100, 3)).toBe(false)   -- the target car itself
    expect(metrics.isBlocked(40, 100, 3)).toBe(true)
    expect(metrics.isBlocked(nil, 100, 3)).toBe(false)
  end)

  it("classifies a ray crossing a car", function()
    expect(metrics.classifyCrossRay(20, 20, 3)).toBe("clear")
    expect(metrics.classifyCrossRay(25, 20, 3)).toBe("clear")
    expect(metrics.classifyCrossRay(9, 20, 3)).toBe("vehicle")
    expect(metrics.classifyCrossRay(7, 20, 3)).toBe("vehicle")
    expect(metrics.classifyCrossRay(10, 20, 3)).toBe("vehicle")
    expect(metrics.classifyCrossRay(2, 20, 3)).toBe("early")
    expect(metrics.classifyCrossRay(15, 20, 3)).toBe("late")
    expect(metrics.classifyCrossRay(nil, 20, 3)).toBe("clear")
  end)
end)

describe("frame budget", function()
  it("computes staggered and worst-case cost", function()
    local b = metrics.losBudget({ units = 6, raysPerCheck = 3, hz = 10, fps = 60, msPerRay = 0.01 })
    expect(b.raysPerSecond).toBe(180)
    expect(b.raysPerFrame).toBeNear(3, 1e-12)
    expect(b.msPerFrameAvg).toBeNear(0.03, 1e-12)
    expect(b.msWorstFrame).toBeNear(0.18, 1e-12)
    expect(b.msPerSecond).toBeNear(1.8, 1e-12)
  end)

  it("staggers jobs across the period", function()
    local s = metrics.newStaggeredScheduler(4, 0.1, 0)
    expect(s:due(0)).toEqual({ 1 })
    expect(s:due(0.024)).toEqual({})
    expect(s:due(0.026)).toEqual({ 2 })
    expect(s:due(0.076)).toEqual({ 3, 4 })
    expect(s:due(0.1)).toEqual({ 1 })
  end)

  it("runs each job once per period at most, even after a stall", function()
    local s = metrics.newStaggeredScheduler(2, 0.1, 0)
    expect(s:due(1.0)).toEqual({ 1, 2 })
    expect(s:due(1.0)).toEqual({})
    expect(s:due(1.1)).toEqual({ 1, 2 })
  end)

  it("fires every job hz times per second over a long run", function()
    local s = metrics.newStaggeredScheduler(7, 0.1, 0)
    local counts = {}
    for frame = 0, 599 do -- 10 s at 60 fps
      for _, i in ipairs(s:due(frame / 60)) do
        counts[i] = (counts[i] or 0) + 1
      end
    end
    for i = 1, 7 do
      expect(counts[i] >= 99 and counts[i] <= 101).toBe(true)
    end
  end)
end)

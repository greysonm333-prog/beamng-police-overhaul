local geometry = require("modfile")("lua/ge/extensions/pog/spike/spawn/geometry.lua")

local function v(x, y, z)
  return { x = x, y = y, z = z or 0 }
end

describe("spawn geometry: vectors", function()
  it("normalizes and flattens", function()
    local n = geometry.normalize(v(3, 4, 0))
    expect(n.x).toBeNear(0.6, 1e-9)
    expect(n.y).toBeNear(0.8, 1e-9)
    expect(geometry.normalize(v(0, 0, 0))).toBeNil()
    local f = geometry.flatten(v(0, 2, 5))
    expect(f).toEqual(v(0, 1, 0))
    expect(geometry.flatten(v(0, 0, 3))).toBeNil()
  end)

  it("measures horizontal distance ignoring height", function()
    expect(geometry.horizontalDistance(v(0, 0, 0), v(3, 4, 100))).toBeNear(5, 1e-9)
  end)

  it("gives the right-hand vector of a heading (z up)", function()
    expect(geometry.rightOf(v(0, 1, 0))).toEqual(v(1, 0, 0))
    expect(geometry.rightOf(v(1, 0, 0))).toEqual(v(0, -1, 0))
  end)
end)

describe("spawn geometry: view cone", function()
  it("uses the frustum diagonal for the cone half-angle", function()
    -- 90 degree vertical FOV, square screen: tan(half) = 1 * sqrt(2)
    expect(geometry.frustumHalfAngleDeg(90, 1)).toBeNear(math.deg(math.atan(math.sqrt(2))), 1e-9)
    -- wider screens need a wider cone
    expect(geometry.frustumHalfAngleDeg(60, 2.4) > geometry.frustumHalfAngleDeg(60, 16 / 9)).toBe(true)
  end)

  it("measures the angle from the camera forward to a point", function()
    local cam, fwd = v(0, 0, 0), v(0, 1, 0)
    expect(geometry.angleToPointDeg(cam, fwd, v(0, 10, 0))).toBeNear(0, 1e-6)
    expect(geometry.angleToPointDeg(cam, fwd, v(10, 0, 0))).toBeNear(90, 1e-6)
    expect(geometry.angleToPointDeg(cam, fwd, v(0, -10, 0))).toBeNear(180, 1e-6)
    expect(geometry.angleToPointDeg(cam, fwd, cam)).toBe(0)
  end)

  it("treats points inside half-angle plus margin as in view", function()
    local cam, fwd = v(0, 0, 0), v(0, 1, 0)
    local p = v(10, 10, 0) -- 45 degrees
    expect(geometry.isInViewCone(cam, fwd, 40, 0, p)).toBe(false)
    expect(geometry.isInViewCone(cam, fwd, 40, 10, p)).toBe(true)
    expect(geometry.isInViewCone(cam, fwd, 50, nil, p)).toBe(true)
  end)
end)

describe("spawn geometry: candidate scoring", function()
  local opts = { minDist = 150, maxDist = 400, targetDist = 250, halfAngleDeg = 50, marginDeg = 10 }

  it("rejects out of range, in view, and known visible points", function()
    expect(geometry.scoreCandidate({ distance = 100, angleDeg = 120 }, opts)).toBeNil()
    expect(geometry.scoreCandidate({ distance = 450, angleDeg = 120 }, opts)).toBeNil()
    expect(geometry.scoreCandidate({ distance = 250, angleDeg = 59 }, opts)).toBeNil()
    expect(geometry.scoreCandidate({ distance = 250, angleDeg = 120, occluded = false }, opts)).toBeNil()
  end)

  it("prefers the target distance and points further behind the camera", function()
    local atTarget = geometry.scoreCandidate({ distance = 250, angleDeg = 120 }, opts)
    local farOff = geometry.scoreCandidate({ distance = 390, angleDeg = 120 }, opts)
    local behind = geometry.scoreCandidate({ distance = 250, angleDeg = 180 }, opts)
    expect(atTarget > farOff).toBe(true)
    expect(behind > atTarget).toBe(true)
    expect(behind).toBeNear(geometry.DISTANCE_WEIGHT + geometry.ANGLE_WEIGHT, 1e-9)
  end)

  it("ranks any occluded point above any merely out-of-cone point", function()
    local ranked = geometry.rankCandidates({
      { name = "a", distance = 250, angleDeg = 180 },
      { name = "b", distance = 399, angleDeg = 61, occluded = true },
      { name = "c", distance = 100, angleDeg = 180 },
    }, opts)
    expect(#ranked).toBe(2)
    expect(ranked[1].name).toBe("b")
    expect(ranked[2].name).toBe("a")
  end)

  it("breaks score ties by name for deterministic results", function()
    local ranked = geometry.rankCandidates({
      { name = "z", distance = 250, angleDeg = 120 },
      { name = "m", distance = 250, angleDeg = 120 },
    }, opts)
    expect(ranked[1].name).toBe("m")
  end)

  it("picks spread-out points", function()
    local ranked = {
      { name = "a", pos = v(0, 0) },
      { name = "b", pos = v(10, 0) },
      { name = "c", pos = v(100, 0) },
      { name = "d", pos = v(200, 0) },
    }
    local picked = geometry.pickSpread(ranked, 2, 60)
    expect(#picked).toBe(2)
    expect(picked[1].name).toBe("a")
    expect(picked[2].name).toBe("c")
    expect(#geometry.pickSpread(ranked, 10, 60)).toBe(3)
  end)
end)

describe("spawn geometry: road graph", function()
  it("builds an undirected adjacency from edges stored on one node", function()
    local adj = {}
    geometry.addTwoWayLinks(adj, "a", { b = { drivability = 1 }, c = { drivability = 1, oneWay = true } }, 0.3)
    geometry.addTwoWayLinks(adj, "b", {}, 0.3)
    geometry.addTwoWayLinks(adj, "d", { b = { drivability = 0.1 }, e = {} }, 0.3)
    expect(geometry.neighborNames(adj, "a")).toEqual({ "b" })
    expect(geometry.neighborNames(adj, "b")).toEqual({ "a" })
    expect(geometry.neighborNames(adj, "c")).toEqual({})
    expect(geometry.neighborNames(adj, "e")).toEqual({ "d" })
  end)

  it("tolerates missing links tables, self links and duplicate edges", function()
    local adj = {}
    expect(geometry.addTwoWayLinks(adj, "a", nil, 0)).toBe(0)
    expect(geometry.addTwoWayLinks(adj, "a", { a = {} }, 0)).toBe(0)
    geometry.addTwoWayLinks(adj, "a", { b = {} }, 0)
    geometry.addTwoWayLinks(adj, "b", { a = {} }, 0)
    expect(geometry.neighborNames(adj, "a")).toEqual({ "b" })
  end)

  it("chooses the link heading that points most toward the target", function()
    local dir, index = geometry.chooseHeading(v(0, 0), { v(10, 0), v(-10, 0), v(0, 10) }, v(100, 5))
    expect(index).toBe(1)
    expect(dir).toEqual(v(1, 0, 0))
    expect(geometry.chooseHeading(v(0, 0), {}, v(1, 1))).toBeNil()
    expect(geometry.chooseHeading(v(0, 0), { v(0, 0, 5) }, v(1, 1))).toBeNil()
  end)

  it("offsets into the right-hand lane, capped", function()
    local p = geometry.laneOffsetPoint(v(0, 0, 7), v(0, 1, 0), 4, true, 10)
    expect(p).toEqual(v(2, 0, 7))
    local left = geometry.laneOffsetPoint(v(0, 0, 0), v(0, 1, 0), 4, false, 10)
    expect(left.x).toBe(-2)
    local capped = geometry.laneOffsetPoint(v(0, 0, 0), v(0, 1, 0), 20, true, 2.5)
    expect(capped.x).toBe(2.5)
  end)

  it("measures heading agreement", function()
    expect(geometry.headingAgreement(v(0, 1), v(0, 5, 3))).toBeNear(1, 1e-9)
    expect(geometry.headingAgreement(v(0, 1), v(0, -1))).toBeNear(-1, 1e-9)
    expect(geometry.headingAgreement(v(0, 0), v(0, 1))).toBeNil()
  end)
end)

describe("spawn geometry: raycast visibility", function()
  it("plans one ray per height and skips degenerate rays", function()
    local plan = geometry.rayPlan(v(0, 0, 1.6), v(0, 100, 0), { 0.5, 1.6 })
    expect(#plan).toBe(2)
    expect(plan[2].length).toBeNear(100, 1e-9)
    expect(plan[2].dir).toEqual(v(0, 1, 0))
    expect(#geometry.rayPlan(v(0, 0, 1), v(0, 0, 0), { 1 })).toBe(0)
  end)

  it("calls a point occluded only if every ray is blocked", function()
    local plan = { { length = 100 }, { length = 100 } }
    expect(geometry.isOccluded(plan, { 40, 60 }, 0.5)).toBe(true)
    expect(geometry.isOccluded(plan, { 40, 100 }, 0.5)).toBe(false)
    expect(geometry.isOccluded(plan, { 40, 99.6 }, 0.5)).toBe(false)
    expect(geometry.isOccluded(plan, { 40 }, 0.5)).toBe(false) -- missing result counts as clear
    expect(geometry.isOccluded({}, {}, 0.5)).toBe(false)
  end)
end)

local G = require("modfile")("lua/ge/extensions/pog/spike/props/geometry.lua")

local NORTH, EAST = G.vec(0, 1, 0), G.vec(1, 0, 0)

describe("headings", function()
  it("measures heading clockwise from +Y", function()
    expect(G.headingDeg(NORTH)).toBeNear(0, 1e-9)
    expect(G.headingDeg(EAST)).toBeNear(90, 1e-9)
    expect(G.headingDeg(G.vec(0, -1))).toBeNear(180, 1e-9)
    expect(G.headingDeg(G.vec(-1, 0))).toBeNear(270, 1e-9)
  end)

  it("round-trips heading and direction", function()
    for _, h in ipairs({ 0, 33, 90, 181, 359 }) do
      expect(G.headingDeg(G.dirFromHeading(h))).toBeNear(h, 1e-9)
    end
  end)

  it("rotates clockwise", function()
    local r = G.rotate2(NORTH, 90)
    expect(r.x).toBeNear(1, 1e-12)
    expect(r.y).toBeNear(0, 1e-12)
  end)

  it("gives the right-hand side of a tangent", function()
    local r = G.rightOf(NORTH)
    expect(r.x).toBeNear(1, 1e-12)
    expect(r.y).toBeNear(0, 1e-12)
    expect(G.rightOf(G.vec(0, 0, 5))).toBeNil()
  end)

  it("computes signed and axis angles", function()
    expect(G.signedAngleDeg(NORTH, EAST)).toBeNear(90, 1e-9)
    expect(G.signedAngleDeg(EAST, NORTH)).toBeNear(-90, 1e-9)
    expect(G.signedAngleDeg(G.dirFromHeading(350), G.dirFromHeading(10))).toBeNear(20, 1e-9)
    expect(G.axisAngleDeg(NORTH, G.vec(0, -3))).toBeNear(0, 1e-6)
    expect(G.axisAngleDeg(NORTH, EAST)).toBeNear(90, 1e-6)
    expect(G.axisAngleDeg(NORTH, G.vec(1, 1))).toBeNear(45, 1e-6)
    expect(G.axisAngleDeg(NORTH, G.vec(0, 0))).toBeNil()
  end)
end)

describe("principalAxis2", function()
  it("finds the long axis of a strip lying east-west", function()
    local pts = {}
    for i = -20, 20 do
      pts[#pts + 1] = G.vec(i * 0.1, 0.15)
      pts[#pts + 1] = G.vec(i * 0.1, -0.15)
    end
    local a = G.principalAxis2(pts)
    expect(G.axisAngleDeg(a.axis, EAST)).toBeNear(0, 1e-6)
    expect(a.length).toBeNear(4, 1e-9)
    expect(a.width).toBeNear(0.3, 1e-9)
  end)

  it("handles a diagonal strip", function()
    local pts = {}
    for i = 0, 10 do
      pts[#pts + 1] = G.vec(i, i)
    end
    local a = G.principalAxis2(pts)
    expect(G.axisAngleDeg(a.axis, G.vec(1, 1))).toBeNear(0, 1e-6)
  end)

  it("returns nil for degenerate input", function()
    expect(G.principalAxis2({})).toBeNil()
    expect(G.principalAxis2({ G.vec(1, 1), G.vec(1, 1) })).toBeNil()
  end)
end)

-- A small road graph: straight north from A to C, junction at C with a
-- straight continuation D and a right turn E.
local function graph()
  local nodes = {
    A = { pos = G.vec(0, 0, 0), radius = 4, links = { "B" } },
    B = { pos = G.vec(0, 20, 0), radius = 4, links = { "A", "C" } },
    C = { pos = G.vec(0, 50, 1), radius = 6, links = { "B", "D", "E" } },
    D = { pos = G.vec(1, 100, 1), radius = 6, links = { "C" } },
    E = { pos = G.vec(40, 55, 1), radius = 6, links = { "C" } },
  }
  return function(name)
    return nodes[name]
  end
end

describe("walkRoad", function()
  it("walks forward along the edge matching the player direction", function()
    local w = G.walkRoad(graph(), "A", "B", G.vec(0.5, 5), NORTH, 10)
    expect(w.complete).toBe(true)
    expect(w.pos.x).toBeNear(0, 1e-9)
    expect(w.pos.y).toBeNear(15, 1e-9)
    expect(w.covered).toBeNear(10, 1e-9)
    expect(w.radius).toBeNear(4, 1e-9)
    expect(G.headingDeg(w.tangent)).toBeNear(0, 1e-9)
  end)

  it("flips the edge when the player faces the other way", function()
    local w = G.walkRoad(graph(), "A", "B", G.vec(0, 15), G.vec(0, -1), 10)
    expect(w.pos.y).toBeNear(5, 1e-9)
    expect(G.headingDeg(w.tangent)).toBeNear(180, 1e-9)
  end)

  it("crosses nodes, interpolates radius and takes the straightest branch", function()
    local w = G.walkRoad(graph(), "A", "B", G.vec(0, 0), NORTH, 60)
    expect(w.complete).toBe(true)
    expect(w.path).toEqual({ "B", "C", "D" })
    expect(w.pos.y).toBeNear(60, 0.05)
    expect(w.radius).toBeNear(6, 1e-9)
    local w2 = G.walkRoad(graph(), "A", "B", G.vec(0, 0), NORTH, 35)
    expect(w2.radius).toBeNear(5, 1e-9) -- halfway between B (4) and C (6)
    expect(w2.pos.z).toBeNear(0.5, 1e-9)
  end)

  it("stops at a dead end", function()
    local w = G.walkRoad(graph(), "A", "B", G.vec(0, 0), NORTH, 500)
    expect(w.complete).toBe(false)
    expect(w.pos.y).toBeNear(100, 1e-9)
  end)

  it("reports unusable start edges", function()
    local w, err = G.walkRoad(graph(), "A", "Z", G.vec(0, 0), NORTH, 10)
    expect(w).toBeNil()
    expect(err).toContain("not found")
  end)

  it("survives a cyclic graph", function()
    local nodes = {
      A = { pos = G.vec(0, 0), links = { "B", "C" } },
      B = { pos = G.vec(10, 0), links = { "A", "C" } },
      C = { pos = G.vec(5, 8), links = { "A", "B" } },
    }
    local w = G.walkRoad(function(n) return nodes[n] end, "A", "B", G.vec(0, 0), EAST, 100)
    expect(w.complete).toBe(true)
    expect(w.covered).toBeNear(100, 1e-9)
  end)
end)

describe("placement", function()
  it("offsets to the right lane", function()
    local p = G.lanePoint(G.vec(10, 10, 2), NORTH, 4, 0.5)
    expect(p.x).toBeNear(12, 1e-9)
    expect(p.y).toBeNear(10, 1e-9)
    expect(p.z).toBeNear(2, 1e-9)
    local left = G.lanePoint(G.vec(0, 0), EAST, 4, -0.5)
    expect(left.y).toBeNear(2, 1e-9) -- left of east is north
  end)

  it("splits position error into along and across", function()
    local e = G.positionError(G.vec(0, 0, 0), G.vec(1, 2, -0.5), NORTH)
    expect(e.horizontal).toBeNear(math.sqrt(5), 1e-9)
    expect(e.along).toBeNear(2, 1e-9)
    expect(e.across).toBeNear(1, 1e-9)
    expect(e.vertical).toBeNear(-0.5, 1e-9)
  end)

  it("measures signed distance along the road", function()
    expect(G.alongDistance(G.vec(0, -5), G.vec(0, 0), NORTH)).toBeNear(-5, 1e-9)
    expect(G.alongDistance(G.vec(3, 7), G.vec(0, 0), NORTH)).toBeNear(7, 1e-9)
  end)
end)

describe("quaternions", function()
  it("rotates +X to +Y for a 90 degree turn about Z", function()
    local v = G.quatRotate(G.quatAboutZ(90), EAST)
    expect(v.x).toBeNear(0, 1e-12)
    expect(v.y).toBeNear(1, 1e-12)
  end)

  it("points a -Y forward model along the requested heading", function()
    for _, h in ipairs({ 0, 45, 90, 200, 300 }) do
      local f = G.quatRotate(G.yawQuatForHeading(h, "-y"), G.vec(0, -1, 0))
      expect(G.headingDeg(f)).toBeNear(h, 1e-6)
    end
  end)

  it("points a +Y forward model along the requested heading", function()
    for _, h in ipairs({ 0, 90, 271 }) do
      local f = G.quatRotate(G.yawQuatForHeading(h, "+y"), NORTH)
      expect(G.headingDeg(f)).toBeNear(h, 1e-6)
    end
  end)
end)

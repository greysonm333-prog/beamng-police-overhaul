local S = require("modfile")("lua/ge/extensions/pog/spike/driver/straight.lua")

-- Build a road-graph table shaped like map.getMap().nodes. `roads` is a list of
-- { ids = {...}, points = {{x, y, z}...}, radius, edge = {...} } polylines.
local function graph(roads)
  local nodes = {}
  for _, road in ipairs(roads) do
    for i, id in ipairs(road.ids) do
      local p = road.points[i]
      nodes[id] = nodes[id] or { pos = { x = p[1], y = p[2], z = p[3] or 0 }, radius = road.radius or 7.2, links = {} }
    end
    for i = 1, #road.ids - 1 do
      local a, b = road.ids[i], road.ids[i + 1]
      local edge = {}
      for k, v in pairs(road.edge or { drivability = 1 }) do edge[k] = v end
      if edge.oneWay then edge.inNode, edge.outNode = a, b end
      -- BeamNG may store the edge on one or both nodes; store on both here to
      -- check that each edge is only counted once.
      nodes[a].links[b] = edge
      nodes[b].links[a] = edge
    end
  end
  return nodes
end

local function line(prefix, n, step, dx, dy, x0, y0)
  local ids, points = {}, {}
  for i = 0, n - 1 do
    ids[#ids + 1] = prefix .. i
    points[#points + 1] = { (x0 or 0) + dx * step * i, (y0 or 0) + dy * step * i, 0 }
  end
  return ids, points
end

local function run(nodes, opts)
  local search = S.newSearch(nodes, opts)
  local steps = 0
  repeat
    steps = steps + 1
  until S.step(search, 7) or steps > 10000
  return search
end

describe("geometry helpers", function()
  it("measures heading change", function()
    expect(S.turnDeg({ x = 0, y = 0 }, { x = 1, y = 0 }, { x = 2, y = 0 })).toBeNear(0, 1e-9)
    expect(S.turnDeg({ x = 0, y = 0 }, { x = 1, y = 0 }, { x = 1, y = 1 })).toBeNear(90, 1e-9)
  end)

  it("measures chord deviation", function()
    expect(S.chordDeviation({ { x = 0, y = 0 }, { x = 5, y = 3 }, { x = 10, y = 0 } })).toBeNear(3, 1e-9)
    expect(S.chordDeviation({ { x = 0, y = 0 }, { x = 10, y = 0 } })).toBe(0)
  end)

  it("counts lanes from the lanes string or the road width", function()
    local edge = { lanes = "--+++", inNode = "a" }
    expect(S.lanesFrom(edge, "a", 0, 0, 3.61)).toBe(3)
    expect(S.lanesFrom(edge, "b", 0, 0, 3.61)).toBe(2)
    -- 14.4 m wide two-way road: 4 lanes, 2 per direction.
    expect(S.lanesFrom({}, "a", 7.2, 7.2, 3.61)).toBe(2)
    expect(S.lanesFrom({ oneWay = true }, "a", 3.6, 3.6, 3.61)).toBe(2)
  end)

  it("respects one-way roads", function()
    expect(S.isLegal({ oneWay = true, inNode = "a" }, "a")).toBe(true)
    expect(S.isLegal({ oneWay = true, inNode = "a" }, "b")).toBe(false)
    expect(S.isLegal({}, "b")).toBe(true)
  end)

  it("puts the rightmost lane centre right of the centre line", function()
    expect(S.rightLaneOffset(7.2, 3.6)).toBeNear(-5.4, 1e-9)
    expect(S.rightLaneOffset(1.0, 3.6)).toBeNear(-0.5, 1e-9)
  end)

  it("computes the road length a run needs", function()
    expect(S.requiredLength(13.4, 40, 100, 60)).toBeNear(756, 1e-9)
  end)
end)

describe("polyline helpers", function()
  local pts = { { x = 0, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }, { x = 10, y = 10, z = 2 } }

  it("interpolates along the polyline and clamps", function()
    local x, y, z, fx, fy = S.pointAtDistance(pts, 15)
    expect(x).toBeNear(10, 1e-9)
    expect(y).toBeNear(5, 1e-9)
    expect(z).toBeNear(1, 1e-9)
    expect(fx).toBeNear(0, 1e-9)
    expect(fy).toBeNear(1, 1e-9)
    x = S.pointAtDistance(pts, -5)
    expect(x).toBeNear(0, 1e-9)
    local _, yEnd = S.pointAtDistance(pts, 100)
    expect(yEnd).toBeNear(10, 1e-9)
  end)

  it("projects points with a signed lateral offset (+ = left)", function()
    local along, lat = S.project(pts, 4, 1)
    expect(along).toBeNear(4, 1e-9)
    expect(lat).toBeNear(1, 1e-9)
    along, lat = S.project(pts, 11, 6)
    expect(along).toBeNear(16, 1e-9)
    expect(lat).toBeNear(-1, 1e-9)
  end)

  it("lists the chain nodes beyond a distance", function()
    local chain = { nodes = { "a", "b", "c" }, points = pts }
    expect(S.nodesAfter(chain, 5)).toEqual({ "b", "c" })
  end)
end)

describe("longest straight search", function()
  it("finds the long straight and ignores a short bendy road", function()
    local ids, points = line("s", 21, 50, 1, 0)                 -- 1000 m straight
    local bendIds = { "s5", "b1", "b2", "b3" }                    -- 90 degree branch off node s5
    local bendPts = { { 250, 0 }, { 250, 40 }, { 290, 80 }, { 290, 200 } }
    local search = run(graph({
      { ids = ids, points = points },
      { ids = bendIds, points = bendPts },
    }))
    expect(search.stage).toBe("done")
    expect(search.best.length).toBeNear(1000, 1e-6)
    expect(#search.best.nodes).toBe(21)
    expect(search.best.minLanes).toBe(2)
  end)

  it("splits a straight at a sharp bend", function()
    local ids, points = line("a", 7, 50, 1, 0)                   -- 300 m east
    local ids2, points2 = line("n", 5, 50, 0, 1, 300, 50)        -- 200 m north after a corner
    table.insert(ids2, 1, "a6")
    table.insert(points2, 1, { 300, 0 })
    local search = run(graph({ { ids = ids, points = points }, { ids = ids2, points = points2 } }))
    expect(search.best.length).toBeNear(300, 1e-6)
  end)

  it("drops roads with too few lanes, low drivability or steep grade", function()
    local ids, points = line("x", 11, 50, 1, 0)
    expect(run(graph({ { ids = ids, points = points, radius = 3 } })).best).toBeNil()
    expect(run(graph({ { ids = ids, points = points, edge = { drivability = 0.1 } } })).best).toBeNil()
    for i, p in ipairs(points) do p[3] = i * 10 end -- 20 % grade
    expect(run(graph({ { ids = ids, points = points } })).best).toBeNil()
  end)

  it("drives one-way roads only in their legal direction", function()
    local ids, points = line("o", 11, 50, 1, 0)
    local oneWay = { drivability = 1, oneWay = true }
    local search = run(graph({ { ids = ids, points = points, radius = 3.6, edge = oneWay } }))
    expect(search.best.length).toBeNear(500, 1e-6)
    expect(search.best.nodes[1]).toBe("o0")
  end)

  it("stops a gentle curve once it drifts from the chord", function()
    local ids, points = {}, {}
    for i = 0, 40 do
      local a = math.rad(i * 1.0) -- 1 degree per 30 m node: a 1.7 km radius curve
      ids[#ids + 1] = "c" .. i
      points[#points + 1] = { 1719 * math.sin(a), 1719 * (1 - math.cos(a)), 0 }
    end
    local search = run(graph({ { ids = ids, points = points } }), { maxChordDeviation = 4 })
    expect(search.best.length < 1000).toBe(true)
    expect(S.chordDeviation(search.best.points) <= 4).toBe(true)
  end)

  it("survives an empty or malformed graph", function()
    expect(run({}).best).toBeNil()
    expect(run({ a = { pos = { x = 0, y = 0 }, links = { b = {} } } }).best).toBeNil()
  end)
end)

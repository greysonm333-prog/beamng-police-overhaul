-- pog_chase_predict on small road graphs.
local R = require("modfile")("lua/ge/extensions/pog/chase/roads.lua")
local P = require("modfile")("lua/ge/extensions/pog/chase/predict.lua")

-- Build an index from { name = {x, y, links = {...}} } with two-way links.
local function index(spec)
  local nodes = {}
  for name, n in pairs(spec) do
    local links = {}
    for _, to in ipairs(n.links) do links[to] = { drivability = 1 } end
    nodes[name] = { pos = { x = n[1], y = n[2], z = 0 }, links = links }
  end
  local idx = R.newIndex()
  while not R.indexStep(idx, nodes) do end
  return idx
end

-- East-west road along y = 0 (w2 .. e4, 100 m apart) with a side road going north at x = 200.
local function tee()
  return index({
    w2 = { -200, 0, links = { "w1" } }, w1 = { -100, 0, links = { "w2", "o" } }, o = { 0, 0, links = { "w1", "e1" } },
    e1 = { 100, 0, links = { "o", "e2" } }, e2 = { 200, 0, links = { "e1", "e3", "n1" } },
    e3 = { 300, 0, links = { "e2", "e4" } }, e4 = { 400, 0, links = { "e3" } },
    n1 = { 200, 100, links = { "e2", "n2" } }, n2 = { 200, 200, links = { "n1" } },
  })
end

local function nodes(path)
  local out = {}
  for i = 2, #path.points do out[#out + 1] = path.points[i].node end
  return table.concat(out, ",")
end

describe("path prediction", function()
  it("follows the road ahead in the direction of travel, straight through a junction", function()
    local path = P.path(tee(), { x = 50, y = 0 }, { x = 30, y = 0 }, "o", "e1", { horizonS = 10 })
    expect(nodes(path)).toBe("e1,e2,e3,e4")
    expect(path.points[2].d).toBe(50)
  end)

  it("starts from the node ahead when the reported edge is the one behind the suspect", function()
    -- just past o heading east, but the engine reports the edge o - w1 (behind)
    local path = P.path(tee(), { x = 10, y = 0, z = 0 }, { x = 20, y = 0, z = 0 }, "o", "w1", { horizonS = 10 })
    expect(path.points[2].node).toBe("e1")
    expect(path.length > 150).toBe(true)
    expect(P.maxCurvature(path, 0, 80)).toBe(0)
  end)

  it("goes the other way when driving west", function()
    local path = P.path(tee(), { x = 50, y = 0 }, { x = -30, y = 0 }, "o", "e1", { horizonS = 5 })
    expect(path.points[2].node).toBe("o")
    expect(path.points[3].node).toBe("w1")
  end)

  it("takes the side road when the driver is already turning that way", function()
    local path = P.path(tee(), { x = 180, y = 0 }, { x = 20, y = 0 }, "e1", "e2", { horizonS = 10, yawRate = 0.4 })
    expect(path.points[3].node).toBe("n1")
  end)

  it("stops at the horizon and treats a standing car as standing", function()
    local path = P.path(tee(), { x = 50, y = 0 }, { x = 10, y = 0 }, "o", "e1", { horizonS = 6 })
    expect(path.length >= 60 and path.length < 200).toBe(true)
    expect(P.path(tee(), { x = 50, y = 0 }, { x = 0.2, y = 0 }, "o", "e1").standing).toBe(true)
  end)

  it("interpolates positions along the path", function()
    local path = P.path(tee(), { x = 50, y = 0 }, { x = 30, y = 0 }, "o", "e1", { horizonS = 10 })
    local p = P.pointAt(path, 100)
    expect(p.x).toBe(150)
    expect(p.node).toBe("e2")
  end)
end)

describe("intercept and curvature", function()
  it("aims a unit beside the road at the first node it can reach first", function()
    local path = P.path(tee(), { x = 0, y = 0 }, { x = 20, y = 0 }, "o", "e1", { horizonS = 20 })
    -- Unit 50 m north of e2, as fast as the suspect: e1 needs 5 s for the suspect, the unit ~7 s; e2: 10 s vs 1.9 s.
    local hit = P.intercept(path, 20, { x = 200, y = 50 }, 20)
    expect(hit.node).toBe("e2")
    expect(hit.reachable).toBe(true)
  end)

  it("returns the far end, unreachable, when the unit is too far behind", function()
    local path = P.path(tee(), { x = 0, y = 0 }, { x = 20, y = 0 }, "o", "e1", { horizonS = 20 })
    local hit = P.intercept(path, 20, { x = -500, y = 0 }, 20)
    expect(hit.reachable).toBe(false)
  end)

  it("measures bends: 0 on the straight, about 90 deg over 100 m on the corner", function()
    local idx = tee()
    local straight = P.path(idx, { x = 50, y = 0 }, { x = 30, y = 0 }, "o", "e1", { horizonS = 12 })
    expect(P.maxCurvature(straight, 0, 300)).toBe(0)
    local corner = P.path(idx, { x = 150, y = 0 }, { x = 30, y = 0 }, "e1", "e2", { horizonS = 12, yawRate = 0.4 })
    local k = P.maxCurvature(corner, 0, 300)
    expect(math.abs(k - (math.pi / 2) / 75) < 1e-6).toBe(true)
  end)
end)

describe("alternative routes", function()
  it("lists the main route first, then the side road at the junction ahead", function()
    local routes = P.routes(tee(), { x = 50, y = 0 }, { x = 20, y = 0 }, "o", "e1", { horizonS = 18 })
    expect(#routes).toBe(2)
    expect(nodes(routes[1])).toBe("e1,e2,e3,e4")
    expect(nodes(routes[2])).toBe("e1,e2,n1,n2")
    expect(routes[2].branchNode).toBe("e2")
    expect(routes[2].branchD).toBe(150)
    expect(routes[2].length).toBe(350)
  end)

  it("gives only the main route when nothing branches or the suspect stands still", function()
    expect(#P.routes(tee(), { x = 250, y = 0 }, { x = 20, y = 0 }, "e2", "e3", { horizonS = 10 })).toBe(1)
    local standing = P.routes(tee(), { x = 50, y = 0 }, { x = 0, y = 0 }, "o", "e1")
    expect(#standing).toBe(1)
    expect(standing[1].standing).toBe(true)
  end)

  it("respects the route cap", function()
    expect(#P.routes(tee(), { x = 50, y = 0 }, { x = 20, y = 0 }, "o", "e1", { maxRoutes = 1 })).toBe(1)
  end)
end)

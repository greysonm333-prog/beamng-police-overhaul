-- pog_chase_corridor: the road ahead of a police car as the race driver wants it (centre points with the
-- room left and right), from the road graph, the predicted road beyond the suspect and its trail.
local R = require("modfile")("lua/ge/extensions/pog/chase/roads.lua")
local P = require("modfile")("lua/ge/extensions/pog/chase/predict.lua")
local C = require("modfile")("lua/ge/extensions/pog/chase/corridor.lua")
local RL = require("pog_lib/raceline")

-- Index from { name = { x, y, radius = r, links = { ... }, oneWayTo = name } } with two-way links.
local function index(spec)
  local nodes = {}
  for name, n in pairs(spec) do
    local links = {}
    for _, to in ipairs(n.links) do
      links[to] = { drivability = 1 }
    end
    nodes[name] = { pos = { x = n[1], y = n[2], z = n.z or 0 }, radius = n.radius or 4, links = links }
  end
  for name, n in pairs(spec) do
    if n.oneWayTo then
      nodes[name].links[n.oneWayTo].oneWay, nodes[name].links[n.oneWayTo].inNode = true, name
      nodes[n.oneWayTo].links[name].oneWay, nodes[n.oneWayTo].links[name].inNode = true, name
    end
  end
  local idx = R.newIndex()
  while not R.indexStep(idx, nodes) do end
  return idx
end

-- East-west road along y = 0 (w2 .. e4, 100 m apart) with a side road north at x = 200 and a
-- parallel road along y = 100 that joins it (n1 - m1 - m0, m0 above and a little west of o).
local function town()
  return index({
    w2 = { -200, 0, links = { "w1" } }, w1 = { -100, 0, links = { "w2", "o" } },
    o = { 0, 0, links = { "w1", "e1", "m0" } },
    e1 = { 100, 0, links = { "o", "e2" } }, e2 = { 200, 0, links = { "e1", "e3", "n1" } },
    e3 = { 300, 0, links = { "e2", "e4" } }, e4 = { 400, 0, links = { "e3" } },
    n1 = { 200, 100, links = { "e2", "n2", "m1" } }, n2 = { 200, 200, links = { "n1" } },
    m1 = { 100, 100, links = { "n1", "m0" } }, m0 = { -20, 100, links = { "m1", "o" } },
  })
end

local function unit(x, y, dx, dy, speed, n1, n2)
  return { pos = { x = x, y = y, z = 0 }, dir = { x = dx, y = dy }, speed = speed, n1 = n1, n2 = n2 }
end

local function suspect(x, y, vx, vy, n1, n2, idx)
  local speed = math.sqrt(vx * vx + vy * vy)
  local s = { pos = { x = x, y = y, z = 0 }, vel = { x = vx, y = vy }, speed = speed, n1 = n1, n2 = n2,
    dir = speed > 0 and { x = vx / speed, y = vy / speed } or { x = 1, y = 0 } }
  if idx then
    s.ahead = P.path(idx, s.pos, s.vel, n1, n2, { horizonS = 10 })
  end
  return s
end

local function points(flat)
  local out = {}
  for i = 1, #flat, 6 do
    out[#out + 1] = { x = flat[i], y = flat[i + 1], z = flat[i + 2], wl = flat[i + 3], wr = flat[i + 4],
      cap = flat[i + 5] }
  end
  return out
end

local function xy(flat)
  local out = {}
  for _, p in ipairs(points(flat)) do
    out[#out + 1] = string.format("%d,%d", math.floor(p.x + 0.5), math.floor(p.y + 0.5))
  end
  return table.concat(out, " ")
end

describe("route over the road graph", function()
  it("finds the shortest way from the unit's road to the suspect's road", function()
    local idx = town()
    local r = C.route(idx, unit(-150, 0, 1, 0, 20, "w2", "w1"), { pos = { x = 200, y = 150 }, n1 = "n1", n2 = "n2" })
    expect(r.names).toEqual({ "w1", "o", "e1", "e2", "n1" })
    expect(r.length).toBeNear(50 + 300 + 100 + 50, 1e-6)
    expect(r.uTurn).toBe(false)
    expect(r.headOn).toBe(false)
  end)

  it("needs no nodes when both are on the same stretch, suspect ahead", function()
    local r = C.route(town(), unit(10, 0, 1, 0, 20, "o", "e1"), { pos = { x = 70, y = 0 }, n1 = "o", n2 = "e1" })
    expect(r.names).toEqual({})
    expect(r.length).toBeNear(60, 1e-6)
    expect(r.uTurn).toBe(false)
  end)

  it("says so when the way to the suspect starts behind the unit", function()
    local r = C.route(town(), unit(50, 0, 1, 0, 20, "o", "e1"), { pos = { x = -150, y = 0 }, n1 = "w2", n2 = "w1" })
    expect(r.uTurn).toBe(true)
    r = C.route(town(), unit(70, 0, 1, 0, 20, "o", "e1"), { pos = { x = 20, y = 0 }, n1 = "o", n2 = "e1" })
    expect(r.uTurn).toBe(true)
  end)

  it("prefers going on around the block to turning round, within reason", function()
    -- heading east at x = 150; the suspect is north-west on the parallel road: on via e2, n1, m1
    local r = C.route(town(), unit(150, 0, 1, 0, 25, "e1", "e2"), { pos = { x = 60, y = 100 }, n1 = "m0", n2 = "m1" })
    expect(r.names).toEqual({ "e2", "n1", "m1" })
    expect(r.uTurn).toBe(false)
  end)

  it("arrives head-on when the suspect comes towards the unit", function()
    local r = C.route(town(), unit(-150, 0, 1, 0, 20, "w2", "w1"),
      { pos = { x = 150, y = 0 }, vel = { x = -20, y = 0 }, n1 = "e1", n2 = "e2" })
    expect(r.names).toEqual({ "w1", "o", "e1" })
    expect(r.headOn).toBe(true)
  end)

  it("goes against a one-way road only when the legal way round is longer still", function()
    local function graph(detourY)
      return index({
        s = { -100, 0, links = { "a" } }, a = { 0, 0, links = { "s", "b", "d" } },
        b = { 100, 0, links = { "a", "c" }, oneWayTo = "a" }, c = { 200, 0, links = { "b", "e", "t" } },
        d = { 0, detourY, links = { "a", "e" } }, e = { 200, detourY, links = { "d", "c" } },
        t = { 300, 0, links = { "c" } },
      })
    end
    local from, to = unit(-50, 0, 1, 0, 10, "s", "a"), { pos = { x = 250, y = 0 }, n1 = "c", n2 = "t" }
    -- a -> b is against the one-way and counts double: 400 m against 420 m round by d and e
    local r = C.route(graph(60), from, to)
    expect(r.names).toEqual({ "a", "b", "c" })
    expect(r.length).toBeNear(300, 1e-6) -- the real distance, not the weighted one
    -- with the legal way only 360 m, take that
    r = C.route(graph(30), from, to)
    expect(r.names).toEqual({ "a", "d", "e", "c" })
  end)

  it("gives up beyond its search limits", function()
    local r, why = C.route(town(), unit(-150, 0, 1, 0, 20, "w2", "w1"),
      { pos = { x = 200, y = 150 }, n1 = "n1", n2 = "n2" }, { maxLength = 300 })
    expect(r).toBeNil()
    expect(why).toBe("noRoute")
    r, why = C.route(town(), unit(-150, 0, 1, 0, 20, "x1", "x2"), { pos = { x = 200, y = 150 }, n1 = "n1" })
    expect(r).toBeNil()
    expect(why).toBe("noRoad")
  end)
end)

describe("route in a dense street grid", function()
  -- 30 x 30 junctions, 40 m blocks: many equal ways round, the hard case for a road search.
  local function grid()
    local spec = {}
    for i = 0, 29 do
      for j = 0, 29 do
        local links = {}
        if i > 0 then links[#links + 1] = "g" .. (i - 1) .. "_" .. j end
        if i < 29 then links[#links + 1] = "g" .. (i + 1) .. "_" .. j end
        if j > 0 then links[#links + 1] = "g" .. i .. "_" .. (j - 1) end
        if j < 29 then links[#links + 1] = "g" .. i .. "_" .. (j + 1) end
        spec["g" .. i .. "_" .. j] = { i * 40, j * 40, links = links }
      end
    end
    return index(spec)
  end

  it("finds a suspect ten blocks over and ten up within its search limit", function()
    local idx = grid()
    local r = C.route(idx, unit(410, 400, 1, 0, 30, "g10_10", "g11_10"),
      suspect(800, 810, 0, 30, "g20_20", "g20_21"))
    expect(r).toBeTruthy()
    expect(r.length).toBeNear(30 + 9 * 40 + 10 * 40 + 10, 0.5) -- to g11_10, nine east, ten north, 10 m on
    expect(r.uTurn).toBe(false)
  end)

  it("still takes the shortest way when the straight line points down a longer one", function()
    -- A river: the suspect is 80 m north as the crow flies, the only bridge is 200 m east.
    local idx = index({
      a0 = { 0, 0, links = { "a1" } }, a1 = { 100, 0, links = { "a0", "a2" } },
      a2 = { 200, 0, links = { "a1", "b2" } }, b2 = { 200, 80, links = { "a2", "b1" } },
      b1 = { 100, 80, links = { "b2", "b0" } }, b0 = { 0, 80, links = { "b1" } },
    })
    local r = C.route(idx, unit(10, 0, 1, 0, 30, "a0", "a1"), suspect(20, 80, -20, 0, "b0", "b1"))
    expect(table.concat(r.names, " ")).toBe("a1 a2 b2 b1")
    expect(r.length).toBeNear(90 + 100 + 80 + 100 + 80, 0.5)
  end)
end)

describe("road corridor", function()
  it("runs from behind the unit along the route, through the suspect and on along its predicted road", function()
    local idx = town()
    local flat, meta = C.build(idx, { unit = unit(-150, 0.5, 1, 0, 20, "w2", "w1"),
      suspect = suspect(50, 0, 25, 0, "o", "e1", idx), horizon = 420, back = 8 })
    expect(meta.kind).toBe("road")
    expect(xy(flat)).toBe("-158,0 -100,0 0,0 100,0 200,0 270,0")
    expect(meta.toSuspect).toBeNear(200, 1e-6)
    expect(meta.length).toBeNear(428, 1e-6) -- 8 m behind the unit and 420 m ahead of it
    local p = points(flat)
    expect(p[2].wl).toBe(4)
    expect(p[2].wr).toBe(4)
    expect(p[2].cap).toBe(0)
  end)

  it("is a corridor the race line planner accepts", function()
    local idx = town()
    local flat = C.build(idx, { unit = unit(-150, 0.5, 1, 0, 20, "w2", "w1"),
      suspect = suspect(200, 50, 0, 25, "e2", "n1", idx), horizon = 600, back = 8 })
    -- (200,90) and (200,110) fence in the speed cap at n1, where the suspect could still turn off
    expect(xy(flat)).toBe("-158,0 -100,0 0,0 100,0 200,0 200,90 200,100 200,110 200,200")
    local corridor = RL.corridorFromFlat(flat)
    local st = RL.plan(corridor, 8, {})
    expect(st.n > 50).toBe(true)
  end)

  it("takes its widths from the road, narrowed where the probe found a wall", function()
    local idx = index({ a = { 0, 0, radius = 5, links = { "b" } }, b = { 100, 0, radius = 3, links = { "a", "c" } },
      c = { 200, 0, radius = 5, links = { "b" } } })
    local flat = C.build(idx, { unit = unit(20, 0, 1, 0, 10, "a", "b"), suspect = suspect(150, 0, 20, 0, "b", "c", idx),
      horizon = 300, back = 8,
      room = function(node, tx, ty)
        expect(tx).toBeNear(1, 1e-9)
        expect(ty).toBeNear(0, 1e-9)
        if node.name == "b" then return 3, 1.5 end
      end })
    local p = points(flat)
    expect(p[1].wl).toBeNear(4.76, 0.01) -- between a (5) and b (3), 12 m along
    expect(p[2].x).toBe(100)
    expect(p[2].wl).toBe(3)
    expect(p[2].wr).toBe(1.5)
    expect(p[3].wl).toBe(5)
  end)

  it("ends at a suspect that stands still", function()
    local idx = town()
    local flat, meta = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(50, 1, 0, 0, "o", "e1", idx), horizon = 420, back = 8 })
    expect(xy(flat)).toBe("-158,0 -100,0 0,0 50,0 100,0")
    expect(meta.toSuspect).toBeNear(200, 1e-6)
  end)

  it("ends at a suspect that comes head-on", function()
    local idx = town()
    local flat, meta = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(150, 0, -25, 0, "e1", "e2", idx), horizon = 420, back = 8 })
    expect(xy(flat)).toBe("-158,0 -100,0 0,0 100,0 150,0")
    expect(meta.headOn).toBe(true)
  end)

  it("joins the road from a car park beside it", function()
    local idx = town()
    local flat, meta = C.build(idx, { unit = unit(-150, -20, 1, 0, 5, "w2", "w1"),
      suspect = suspect(250, 0, 25, 0, "e2", "e3", idx), horizon = 200, back = 8 })
    expect(meta.kind).toBe("road")
    expect(meta.approach).toBe(true)
    local p = points(flat)
    expect(p[1].x).toBeNear(-158, 1e-6)
    expect(p[1].y).toBeNear(-20, 1e-6)
    expect(p[2].x).toBeNear(-150, 1e-6)
    expect(p[2].y).toBeNear(-20, 1e-6)
    expect(p[2].wl).toBe(C.OFFROAD_ROOM_M)
    expect(p[2].cap).toBe(C.APPROACH_SPEED)
    -- onto the road at a shallow angle, twice as far along as the car park is from the road
    expect(p[3].x).toBeNear(-110, 1e-6)
    expect(p[3].y).toBeNear(0, 1e-6)
    expect(p[3].cap).toBe(0)
    expect(p[4].x).toBe(-100)
  end)

  it("refuses when the suspect is behind (the caller falls back to the game's AI to turn round)", function()
    local idx = town()
    local flat, why = C.build(idx, { unit = unit(50, 0, 1, 0, 20, "o", "e1"),
      suspect = suspect(-150, 0, -20, 0, "w2", "w1", idx), horizon = 300, back = 8 })
    expect(flat).toBeNil()
    expect(why).toBe("uTurn")
  end)

  it("drives to a road node when there is no suspect to follow", function()
    local idx = town()
    local flat, meta = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"), goalNode = "n2", horizon = 900,
      back = 8 })
    expect(xy(flat)).toBe("-158,0 -100,0 0,0 100,0 200,0 200,100 200,200")
    expect(meta.kind).toBe("road")
    expect(meta.length).toBeNear(8 + 50 + 300 + 200, 1e-6)
  end)
end)

describe("road corridor at junctions", function()
  it("follows the way the unit is going when the closest road is a side road", function()
    local idx = town()
    -- turning left at e2 towards n1; the game reports the road straight on (e2 - e3) as the closest
    local flat, meta = C.build(idx, { unit = unit(203, 1, 0.5, 0.87, 9, "e2", "e3"),
      suspect = suspect(200, 150, 0, 20, "n1", "n2", idx), horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
    expect(xy(flat)).toBe("193,0 200,0 200,100 200,200")
  end)

  it("starts on the stretch the unit is on once it is through the junction", function()
    local idx = town()
    local flat = C.build(idx, { unit = unit(200, 30, 0, 1, 15, "e2", "n1"),
      suspect = suspect(200, 150, 0, 20, "n1", "n2", idx), horizon = 300, back = 8 })
    expect(xy(flat)).toBe("200,22 200,100 200,200")
  end)

  it("keeps the true shape of the corner while the unit drives through it", function()
    local idx = town()
    -- 5 m past e2 on the way north, still pointing north-east
    local flat = C.build(idx, { unit = unit(201, 5, 0.3, 0.95, 9, "e2", "n1"),
      suspect = suspect(200, 150, 0, 20, "n1", "n2", idx), horizon = 300, back = 8 })
    expect(xy(flat)).toBe("197,0 200,0 200,100 200,200") -- 3 m before the corner, round it, on north
  end)
end)

describe("ready for a turn the suspect could still make", function()
  local function capAt(flat, x, y)
    for _, p in ipairs(points(flat)) do
      if math.abs(p.x - x) < 0.01 and math.abs(p.y - y) < 0.01 then return p.cap end
    end
    return nil
  end

  it("caps the speed at the junction ahead of a suspect slow enough to turn off there", function()
    local idx = town()
    -- the suspect is 50 m before e2 (side road north) at 12 m/s; the prediction says straight on
    local flat = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(150, 0, 12, 0, "e1", "e2", idx), horizon = 420, back = 8 })
    local cap = capAt(flat, 200, 0)
    expect(cap).toBeNear(C.junctionSpeed(math.rad(90), 4), 1e-9)
    expect(cap > 7 and cap < 11).toBe(true)
    -- only around the junction itself
    expect(capAt(flat, 200 - C.JUNCTION_ZONE_M, 0)).toBe(0)
    expect(capAt(flat, 200 + C.JUNCTION_ZONE_M, 0)).toBe(0)
    expect(capAt(flat, 100, 0)).toBe(0)
  end)

  it("does not when the suspect is far too fast to make the turn", function()
    local idx = town()
    local flat = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(150, 0, 45, 0, "e1", "e2", idx), horizon = 420, back = 8 })
    expect(capAt(flat, 200, 0)).toBe(0)
  end)

  it("does not for a junction the suspect will not reach for a while", function()
    local idx = town()
    -- 150 m before the junction at o, at 12 m/s
    local flat = C.build(idx, { unit = unit(-190, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(-150, 0, 12, 0, "w2", "w1", idx), horizon = 420, back = 8 })
    expect(capAt(flat, 0, 0)).toBe(0)
  end)

  it("gives the speed for a turn from its angle and the road's width", function()
    local slow, fast = C.junctionSpeed(math.rad(90), 4), C.junctionSpeed(math.rad(45), 4)
    expect(fast > slow * 1.5).toBe(true)
    expect(C.junctionSpeed(math.rad(90), 7) > slow * 1.3).toBe(true)
    expect(C.junctionSpeed(math.rad(10), 4)).toBe(math.huge) -- hardly a turn
  end)
end)

describe("trail corridor (off-road)", function()
  local function trail()
    local t = {}
    for i = 0, 20 do
      t[#t + 1] = { x = i * 6, y = 40 + i * 2, z = 1, v = 12 }
    end
    return t -- from (0, 40) to (120, 80)
  end

  it("follows the suspect's tracks when the suspect has left the road", function()
    local idx = town()
    local s = suspect(126, 82, 11.4, 3.8, "m1", "n1", idx)
    s.roadDist = 14
    local flat, meta = C.build(idx, { unit = unit(20, 46, 0.95, 0.32, 10, "o", "m0"), suspect = s, trail = trail(),
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
    local p = points(flat)
    expect(p[1].x).toBeNear(20 - 8 * 0.95, 0.05)
    expect(p[2].x).toBe(24) -- the first crumb ahead of the unit
    expect(p[2].y).toBe(48)
    expect(p[2].wl).toBe(C.TRAIL_ROOM_M)
    -- no faster than the suspect managed there, plus a little to catch up
    expect(p[2].cap).toBeNear(12 * C.TRAIL_SPEED_SHARE + C.TRAIL_SPEED_EXTRA, 1e-9)
    local last = p[#p]
    expect(last.x > 126 + 30).toBe(true) -- on beyond the suspect, the way it is going
    expect(meta.toSuspect > 100).toBe(true)
  end)

  it("uses the tracks too when the unit itself is far off the road", function()
    local idx = town()
    local s = suspect(126, 82, 11.4, 3.8, "m1", "n1", idx)
    s.roadDist = 0
    local u = unit(20, 46, 0.95, 0.32, 10, "o", "m0")
    u.roadDist = 25
    local _, meta = C.build(idx, { unit = u, suspect = s, trail = trail(), horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
  end)

  it("has no corridor when the tracks are nowhere near", function()
    local idx = town()
    local s = suspect(126, 82, 11.4, 3.8, "m1", "n1", idx)
    s.roadDist = 14
    local flat, why = C.build(idx, { unit = unit(-190, -150, 1, 0, 10, "w2", "w1"), suspect = s, trail = trail(),
      horizon = 300, back = 8 })
    expect(flat).toBeNil()
    expect(why).toBe("noTrail")
  end)
end)

describe("obstacles", function()
  it("keeps the nearest cars on or beside the corridor ahead, with their size", function()
    local idx = town()
    local flat = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(250, 0, 25, 0, "e2", "e3", idx), horizon = 400, back = 8 })
    local cars = {
      { id = 1, x = -60, y = 2, vx = 10, vy = 0, length = 4.5, width = 1.8 },   -- on the road ahead
      { id = 2, x = -170, y = 0, vx = 10, vy = 0 },                            -- behind the unit
      { id = 3, x = 50, y = 30, vx = 0, vy = 0 },                              -- parked well off the road
      { id = 4, x = 90, y = -5.5, vx = 0, vy = 0 },                            -- on the verge: counts
      { id = 5, x = 380, y = 0, vx = -15, vy = 0 },                            -- beyond the reach
    }
    local obs = C.obstacles(flat, cars, { x = -150, y = 0 }, { reach = 300 })
    expect(#obs).toBe(2)
    expect(obs[1]).toEqual({ x = -60, y = 2, vx = 10, vy = 0, length = 4.5, width = 1.8 })
    expect(obs[2].x).toBe(90)
    expect(obs[2].length).toBe(C.DEFAULT_CAR.length)
  end)

  it("keeps at most eight, nearest first", function()
    local idx = town()
    local flat = C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(250, 0, 25, 0, "e2", "e3", idx), horizon = 400, back = 8 })
    local cars = {}
    for i = 12, 1, -1 do cars[#cars + 1] = { x = -140 + i * 20, y = 0, vx = 0, vy = 0 } end
    local obs = C.obstacles(flat, cars, { x = -150, y = 0 }, { reach = 400 })
    expect(#obs).toBe(8)
    expect(obs[1].x).toBe(-120)
    expect(obs[8].x).toBe(20)
  end)
end)

describe("wall probe", function()
  it("measures the room on each side of a road point with two rays", function()
    local rays = {}
    local function cast(from, to)
      rays[#rays + 1] = { from = from, to = to }
      if to.y > from.y then return 2.5, 5 end -- a wall 2.5 m to the left
      return nil, 5
    end
    local wl, wr = C.probeRoom(cast, { x = 10, y = 0, z = 3, radius = 5 }, 1, 0)
    expect(#rays).toBe(2)
    expect(rays[1].from.z).toBeNear(3 + C.PROBE_HEIGHT_M, 1e-9)
    expect(rays[1].to.y).toBeNear(5, 1e-9)
    expect(wl).toBeNear(2.5 - C.PROBE_MARGIN_M, 1e-9)
    expect(wr).toBe(5)
  end)

  it("never reports less room than a car needs to exist", function()
    local wl, wr = C.probeRoom(function() return 0.2, 5 end, { x = 0, y = 0, z = 0, radius = 5 }, 1, 0)
    expect(wl).toBe(C.PROBE_MIN_ROOM_M)
    expect(wr).toBe(C.PROBE_MIN_ROOM_M)
  end)
end)

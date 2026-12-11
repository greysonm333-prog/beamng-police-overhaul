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

  it("lets a unit that arrives fast slow down over a distance, not all at once", function()
    local idx = town()
    local s = suspect(126, 82, 11.4, 3.8, "m1", "n1", idx)
    s.roadDist = 14
    -- on the tracks at 30 m/s; the suspect drove them at 12 (cap 15.8)
    local flat = C.build(idx, { unit = unit(20, 46.67, 0.95, 0.32, 30, "o", "m0"), suspect = s, trail = trail(),
      horizon = 300, back = 8 })
    local cap = 12 * C.TRAIL_SPEED_SHARE + C.TRAIL_SPEED_EXTRA
    local eased, normal = 0, 0
    for _, p in ipairs(points(flat)) do
      local d = math.sqrt((p.x - 20) ^ 2 + (p.y - 46.67) ^ 2)
      if p.cap > 0 and p.x > 20 then
        -- never a cap that would take more than 5 m/s2 of braking from the unit's speed to meet
        local reachable = math.sqrt(math.max(0, 30 * 30 - 2 * C.TRAIL_EASE_DECEL * d))
        expect(p.cap >= math.min(reachable, cap) - 0.6).toBe(true)
        expect(p.cap >= cap - 1e-9).toBe(true)
        if p.cap > cap + 1 then eased = eased + 1 else normal = normal + 1 end
      end
    end
    expect(eased >= 3).toBe(true)
    expect(normal >= 3).toBe(true) -- further on the tracks' own limit holds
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

  -- Tracks along the road y = 0 from x = -60, leaving it at x = 30 to the south-east.
  local function leaving()
    local t = {}
    for x = -60, 30, 6 do t[#t + 1] = { x = x, y = 0, z = 0, v = 15 } end
    for i = 1, 4 do t[#t + 1] = { x = 30 + i * 5.4, y = -i * 2.6, z = 0, v = 15 } end
    return t -- ends at (51.6, -10.4)
  end

  it("takes the tracks as soon as the suspect is clearly driving off the road, not 8 m later", function()
    local idx = town()
    -- 6.4 m beyond the road's edge would be on the old rule's road side; it is heading out at 6.5 m/s
    local s = suspect(51.6, -10.4, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 6.4
    local _, meta = C.build(idx, { unit = unit(-20, 0, 1, 0, 25, "w1", "o"), suspect = s, trail = leaving(),
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
  end)

  it("stays with the road for a car on the verge that drives along it", function()
    local idx = town()
    local s = suspect(51.6, -10.4, 15, 0, "o", "e1", idx)
    s.roadDist = 6.4
    local _, meta = C.build(idx, { unit = unit(-20, 0, 1, 0, 25, "w1", "o"), suspect = s, trail = leaving(),
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
    -- ... or that is coming back to it
    s = suspect(51.6, -10.4, 13.5, 6.5, "o", "e1", idx)
    s.roadDist = 6.4
    _, meta = C.build(idx, { unit = unit(-20, 0, 1, 0, 25, "w1", "o"), suspect = s, trail = leaving(),
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
  end)

  -- (A unit close behind is told late otherwise: it is past the place where the tracks turn off and swings
  -- wide over ground nobody has driven.)
  it("takes the tracks right at the road's edge when the suspect darts off the road at a steep angle", function()
    local idx = town()
    local t = leaving()
    t[#t], t[#t - 1] = nil, nil -- the tracks end at (40.8, -5.2)
    local s = suspect(40.8, -5.2, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 0.7
    local _, meta = C.build(idx, { unit = unit(20, 0, 1, 0, 17, "o", "e1"), suspect = s, trail = t,
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
  end)

  it("stays with the road for a car that runs wide over the edge at a shallow angle or slowly", function()
    -- (For a unit that is not right behind it: that one stays in its wheel tracks, see below.)
    local idx = town()
    local t = leaving()
    t[#t], t[#t - 1] = nil, nil
    local s = suspect(40.8, -5.2, 30, -4.5, "o", "e1", idx) -- 8.5 degrees off the road's direction
    s.roadDist = 0.7
    local _, meta = C.build(idx, { unit = unit(-10, 0, 1, 0, 17, "w1", "o"), suspect = s, trail = t,
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
    s = suspect(40.8, -5.2, 8, -3, "o", "e1", idx) -- steep, but creeping out
    s.roadDist = 0.7
    _, meta = C.build(idx, { unit = unit(-10, 0, 1, 0, 17, "w1", "o"), suspect = s, trail = t,
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
  end)

  it("does not double back to a crumb it has passed when it is close behind a suspect that turned off", function()
    -- Seen in the simulated chase with a unit 11 m behind: it was past the place where the tracks leave
    -- the road, too fast to turn there, and the tracks' last crumb lay behind the end of its run-out. The
    -- corridor turned back to that crumb (a hairpin); the unit braked hard and swung wide.
    local idx = town()
    local t = leaving()
    t[#t], t[#t - 1] = nil, nil -- the tracks end at (40.8, -5.2); the suspect is 6 m further on
    local s = suspect(46.2, -7.8, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 3.8
    local flat, meta = C.build(idx, { unit = unit(38.6, -0.4, 1, 0, 13.5, "o", "e1"), suspect = s, trail = t,
      horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
    local p = points(flat)
    for i = 2, #p do
      if p[i].x <= p[i - 1].x then
        error(string.format("the corridor turns back at point %d: %s", i, xy(flat)))
      end
    end
  end)

  -- A unit close behind is told of the turn-off when it is past it and too fast to turn on the spot. The
  -- careful way (straight on until it has slowed to walking pace, then the turn) loses a suspect it was
  -- right behind. It sweeps across instead, to where the suspect is going.
  local function wrongFooted(clear, sx, sy)
    local idx = town()
    local t = leaving()
    t[#t], t[#t - 1] = nil, nil -- the tracks end at (40.8, -5.2)
    local s = suspect(sx or 46.2, sy or -7.8, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 3.8
    return C.build(idx, { unit = unit(38.6, -0.4, 1, 0, 13.5, "o", "e1"), suspect = s, trail = t,
      horizon = 300, back = 8, clear = clear })
  end

  it("sweeps across to where the suspect is going when it is close behind and past the turn-off", function()
    local asked
    local flat, meta = wrongFooted(function(from, to)
      asked = { from = from, to = to }
      return true
    end)
    expect(meta.kind).toBe("trail")
    expect(meta.sweep).toBe(true)
    expect(asked.from.x).toBeNear(38.6, 0.01) -- the way across is checked for walls, short of the suspect's car
    expect(asked.to.x < 46.2 and asked.to.x > 40).toBe(true)
    local p = points(flat)
    for i = 2, #p do
      expect(p[i].x > p[i - 1].x).toBe(true) -- never back
      -- from where it is straight to the suspect's line, no nearer than 1.5 s of its speed ahead: no
      -- crumb beside it, not the suspect 10 m away
      local away = math.sqrt((p[i].x - 38.6) ^ 2 + (p[i].y + 0.4) ^ 2)
      expect(away >= 13.5 * C.TRAIL_SWEEP_AHEAD_S - 0.01).toBe(true)
    end
    expect(p[1].x).toBeNear(38.6 - 8, 0.01)
    expect(p[#p].y < -20).toBe(true) -- out along the suspect's heading
    expect(meta.toSuspect).toBeNear(10.6, 0.5)
  end)

  it("takes the careful way when a wall stands between it and the suspect", function()
    local _, meta = wrongFooted(function() return false end)
    expect(meta.kind).toBe("trail")
    expect(meta.sweep).toBeNil()
  end)

  it("takes the careful way when the suspect is a long way ahead", function()
    local _, meta = wrongFooted(function() return true end, 46.2 + 54, -7.8 - 26)
    expect(meta.sweep).toBeNil()
  end)

  it("tells the glue whether the suspect has left the road (so that it need not wait to say so)", function()
    local idx = town()
    local s = suspect(40.8, -5.2, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 0.7
    expect(C.leftRoad(idx, s)).toBe(true) -- darting off
    s.roadDist = 0.2
    expect(C.leftRoad(idx, s)).toBe(false)
    s = suspect(40.8, -13, 15, 0, "o", "e1", idx)
    s.roadDist = 9
    expect(C.leftRoad(idx, s)).toBe(true) -- far outside, whatever its heading
    s.roadDist = 6
    expect(C.leftRoad(idx, s)).toBe(false) -- on the verge, along the road
    expect(C.leftRoad(idx, nil)).toBe(false)
  end)

  it("merges onto the tracks at a shallow angle when the unit is beside them", function()
    local idx = town()
    local s = suspect(126, 82, 11.4, 3.8, "m1", "n1", idx)
    s.roadDist = 14
    -- 10 m to the right of the tracks, level with the crumb at (24, 48), driving the same way
    local u = unit(27.2, 38.5, 0.95, 0.32, 10, "o", "m0")
    local flat = C.build(idx, { unit = u, suspect = s, trail = trail(), horizon = 300, back = 8 })
    local p = points(flat)
    -- the first point after the unit's own is on the tracks, well ahead: 2 m along for every metre beside
    local dx, dy = p[2].x - u.pos.x, p[2].y - u.pos.y
    local along = dx * 0.95 + dy * 0.32
    expect(along >= 19).toBe(true)
    expect(math.abs(-dx * 0.32 + dy * 0.95) / along <= 0.55).toBe(true) -- under 30 degrees
    expect((p[2].y - 40) * 3).toBeNear(p[2].x, 1e-6) -- a crumb
  end)

  -- The closest road stretch to a point, the brute-force way (the game has map.findClosestRoad).
  local function closestRoad(idx)
    return function(pos)
      local best, n1, n2
      for _, a in ipairs(idx.list) do
        for _, l in ipairs(a.links) do
          local b = idx.byName[l.to]
          local ex, ey = b.x - a.x, b.y - a.y
          local t = math.max(0, math.min(1, ((pos.x - a.x) * ex + (pos.y - a.y) * ey) / (ex * ex + ey * ey)))
          local d = math.sqrt((pos.x - a.x - ex * t) ^ 2 + (pos.y - a.y - ey * t) ^ 2)
          if not best or d < best then best, n1, n2 = d, a.name, b.name end
        end
      end
      return n1, n2, best
    end
  end

  it("a unit far from the tracks drives the road to where they are nearest", function()
    local idx = town()
    local s = suspect(51.6, -40, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 36
    local flat, meta = C.build(idx, { unit = unit(-190, 0, 1, 0, 25, "w2", "w1"), suspect = s, trail = leaving(),
      horizon = 300, back = 8, closestRoad = closestRoad(idx) })
    expect(meta.kind).toBe("road")
    expect(meta.toTrail).toBe(true)
    local line = xy(flat)
    expect(line).toContain("-100,0")
    expect(line).toContain("-60,0") -- the first crumb: where its tracks begin
    for _, p in ipairs(points(flat)) do expect(math.abs(p.y) < 0.01).toBe(true) end -- on the road all the way
  end)

  -- Tracks that lie in a field south of the road y = 0, from (40, -120) to the south-east.
  local function inField()
    local t = {}
    for i = 0, 10 do t[#t + 1] = { x = 40 + i * 5.4, y = -120 - i * 2.6, z = 0, v = 14 } end
    return t
  end

  it("a unit as near as the road gets crosses to the tracks, slowly", function()
    local idx = town()
    local s = suspect(100, -149, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 145
    local flat, meta = C.build(idx, { unit = unit(45, 0, 1, 0, 9, "o", "e1"), suspect = s, trail = inField(),
      horizon = 300, back = 8, closestRoad = closestRoad(idx) })
    expect(meta.kind).toBe("trail")
    expect(meta.cross).toBe(true)
    local p = points(flat)
    expect(p[1].x).toBeNear(45 - 8, 0.05)
    local sawCrumb
    for i, q in ipairs(p) do
      if math.abs(q.x - 45.4) < 0.01 and math.abs(q.y + 122.6) < 0.01 then sawCrumb = i end
    end
    expect(sawCrumb ~= nil).toBe(true) -- straight to the nearest of the tracks (the newer of two as near)
    for i = 1, sawCrumb do
      expect(p[i].cap).toBeNear(C.TRAIL_CROSS_SPEED, 1e-9)
      expect(p[i].wl).toBe(C.TRAIL_ROOM_M)
    end
    expect(p[#p].y < -150).toBe(true) -- and on along them
  end)

  it("does not cross ground with a wall in the way, nor further than it can see to be worth it", function()
    local idx = town()
    local s = suspect(100, -149, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 145
    local seen
    local flat, why = C.build(idx, { unit = unit(45, 0, 1, 0, 12, "o", "e1"), suspect = s, trail = inField(),
      horizon = 300, back = 8, closestRoad = closestRoad(idx),
      clear = function(from, to) seen = { from, to } return false end })
    expect(flat).toBeNil()
    expect(why).toBe("noTrail")
    expect(seen[1].x).toBe(45)
    expect(seen[2].y).toBeNear(-122.6, 1e-9)
    -- tracks 300 m into the field: too far to cross blind
    local far = {}
    for i = 0, 3 do far[#far + 1] = { x = 40 + i * 6, y = -300, z = 0, v = 14 } end
    s = suspect(64, -300, 14, 0, "o", "e1", idx)
    s.roadDist = 296
    flat, why = C.build(idx, { unit = unit(45, 0, 1, 0, 12, "o", "e1"), suspect = s, trail = far,
      horizon = 300, back = 8, closestRoad = closestRoad(idx) })
    expect(flat).toBeNil()
    expect(why).toBe("noTrail")
  end)

  -- Tracks that begin on the verge south of the road y = 0 and run away from it to the south-east.
  local function fromVerge()
    local t = {}
    for i = 0, 12 do t[#t + 1] = { x = 40 + i * 5.4, y = -8 - i * 2.6, z = 0, v = 14 } end
    return t
  end

  it("a fast unit on the road stays with the road until it is slow enough to turn onto the tracks", function()
    local idx = town()
    local s = suspect(110, -42, 13.5, -6.5, "o", "e1", idx)
    s.roadDist = 38
    local function at(speed)
      local _, meta = C.build(idx, { unit = unit(0, 0, 1, 0, speed, "o", "e1"), suspect = s, trail = fromVerge(),
        horizon = 300, back = 8, closestRoad = closestRoad(idx) })
      return meta
    end
    local meta = at(30) -- the tracks veer off 26 degrees to the right, 40 m ahead: not at 30 m/s
    expect(meta.kind).toBe("road")
    expect(meta.toTrail).toBe(true)
    expect(at(5).kind).toBe("trail")
  end)

  it("a fast unit in open country runs straight on while it brakes, then turns to the tracks", function()
    local idx = town()
    local tracks = {}
    for i = 0, 30 do tracks[#tracks + 1] = { x = i * 6, y = -80, z = 0, v = 14 } end
    local s = suspect(186, -80, 14, 0, "o", "e1", idx)
    s.roadDist = 76
    -- 20 m beside the tracks, driving the same way at 25 m/s, far from any road
    local u = unit(0, -60, 1, 0, 25, "o", "e1")
    u.roadDist = 56
    local flat, meta = C.build(idx, { unit = u, suspect = s, trail = tracks, horizon = 300, back = 8,
      closestRoad = closestRoad(idx) })
    expect(meta.kind).toBe("trail")
    local turn -- the first point that is off the unit's own line
    local p = points(flat)
    for i, q in ipairs(p) do
      if not turn and math.abs(q.y + 60) > 0.5 then turn = i end
    end
    local runOut = (25 * 25 - C.TRAIL_KINK_FREE_SPEED ^ 2) / (2 * C.TRAIL_RUNOUT_DECEL)
    expect(p[turn - 1].x).toBeNear(runOut, 0.5) -- straight on for the distance it takes to slow down
    expect(p[turn - 1].y).toBeNear(-60, 1e-6)
    -- and from there onto the tracks at a shallow angle
    local last
    for _, q in ipairs(p) do
      if not last and math.abs(q.y + 80) < 0.01 then last = q end
    end
    expect((last.x - runOut) >= 2 * 20 - 6).toBe(true)
  end)

  it("a slow unit beside the tracks just merges onto them", function()
    local idx = town()
    local tracks = {}
    for i = 0, 30 do tracks[#tracks + 1] = { x = i * 6, y = -80, z = 0, v = 14 } end
    local s = suspect(186, -80, 14, 0, "o", "e1", idx)
    s.roadDist = 76
    local u = unit(0, -60, 1, 0, 9, "o", "e1")
    u.roadDist = 56
    local flat = C.build(idx, { unit = u, suspect = s, trail = tracks, horizon = 300, back = 8 })
    local p = points(flat)
    expect(p[2].y).toBe(-80) -- straight to a crumb: no run-out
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

-- Seen in game 2026-12-10: "no race corridor (noRoute)" 35 times in two sessions, also for a unit 8 m
-- behind the suspect in line; each time the game's AI drove for 3 s. The game's road graph has gaps, and
-- two cars in line can have different closest roads. The suspect's tracks are a way too.
-- Greyson, 2026-12-10, in game: a cop placed right behind him on the highway "always swerve[s] right into
-- the wall". His lane was outside the road as the map knows it; the cop was sent to the map's road.
describe("in its wheel tracks", function()
  local function crumbs(y)
    return { { x = 30, y = y, z = 0, v = 13 }, { x = 36, y = y, z = 0, v = 13 } }
  end

  it("follows the tracks of a suspect right ahead that drives beside the map's road", function()
    local idx = town()
    local s = suspect(40, 7, 13, 0, "o", "e1", idx)
    s.roadDist = 3
    local u = unit(32, 7, 1, 0, 13, "o", "e1")
    u.roadDist = 3
    local flat, meta = C.build(idx, { unit = u, suspect = s, trail = crumbs(7), horizon = 200, back = 8 })
    expect(meta.kind).toBe("trail")
    for _, p in ipairs(points(flat)) do expect(p.y).toBeNear(7, 1e-6) end
  end)

  it("does so before there are any tracks (the chase has just begun)", function()
    local idx = town()
    local s = suspect(40, 7, 13, 0, "o", "e1", idx)
    s.roadDist = 3
    local flat, meta = C.build(idx, { unit = unit(32, 7, 1, 0, 13, "o", "e1"), suspect = s, trail = {},
      horizon = 200, back = 8 })
    expect(meta.kind).toBe("trail")
    for _, p in ipairs(points(flat)) do expect(p.y).toBeNear(7, 1e-6) end
  end)

  it("stays with the road when the suspect is on it, or far ahead, or not in line", function()
    local idx = town()
    local s = suspect(40, 2, 13, 0, "o", "e1", idx)
    s.roadDist = 0
    local _, meta = C.build(idx, { unit = unit(32, 2, 1, 0, 13, "o", "e1"), suspect = s, trail = crumbs(2),
      horizon = 200, back = 8 })
    expect(meta.kind).toBe("road")
    s = suspect(95, 7, 13, 0, "o", "e1", idx)
    s.roadDist = 3
    _, meta = C.build(idx, { unit = unit(20, 7, 1, 0, 13, "o", "e1"), suspect = s, trail = crumbs(7),
      horizon = 200, back = 8 })
    expect(meta.kind).toBe("road")
    s = suspect(40, 7, 13, 0, "o", "e1", idx)
    s.roadDist = 3
    _, meta = C.build(idx, { unit = unit(20, 0, 1, 0, 13, "o", "e1"), suspect = s, trail = crumbs(7),
      horizon = 200, back = 8 })
    expect(meta.kind).toBe("road")
  end)

  -- Greyson, 2026-12-10: in the same car as the cop "and then just accelerate. The cop always falls super
  -- far behind." Simulated on his highway lane (beside the map's road): past 45 m behind, the unit was
  -- taken off the tracks and sent across to the map's road, braking to walking pace on the way.
  it("stays on unbroken tracks however far the suspect has pulled away", function()
    local idx = town()
    local t = {}
    for x = -150, 36, 6 do t[#t + 1] = { x = x, y = 7, z = 0, v = 30 } end
    local s = suspect(40, 7, 40, 0, "o", "e1", idx)
    s.roadDist = 3
    local u = unit(-120, 7.5, 1, 0, 35, "w1", "o")
    u.roadDist = 3.5
    local flat, meta = C.build(idx, { unit = u, suspect = s, trail = t, horizon = 300, back = 8 })
    expect(meta.kind).toBe("trail")
    expect(meta.inLine).toBe(true)
    for _, p in ipairs(points(flat)) do
      if p.x > -110 then expect(p.y).toBeNear(7, 0.01) end
    end
    -- not when the tracks have a hole in them (it was out of sight there): the road is all that is known
    t = {}
    for x = -150, 36, 6 do
      if x < -60 or x > 0 then t[#t + 1] = { x = x, y = 7, z = 0, v = 30 } end
    end
    local _, holed = C.build(idx, { unit = u, suspect = s, trail = t, horizon = 300, back = 8 })
    expect(holed.inLine).toBeNil()
  end)

  it("may arrive at the end of that corridor at the suspect's speed (the suspect is driving there)", function()
    local idx = town()
    local s = suspect(40, 7, 40, 0, "o", "e1", idx)
    s.roadDist = 3
    local u = unit(32, 7, 1, 0, 40, "o", "e1")
    u.roadDist = 3
    local _, meta = C.build(idx, { unit = u, suspect = s, trail = crumbs(7), horizon = 200, back = 8 })
    expect(meta.inLine).toBe(true)
    expect(meta.vEnd).toBeNear(40, 1e-9)
  end)
end)

describe("no way over the road graph", function()
  -- Two roads side by side that the graph does not connect: the unit's closest road is the other one.
  local function split()
    return index({
      a1 = { -200, 0, links = { "a2" } }, a2 = { 0, 0, links = { "a1", "a3" } }, a3 = { 200, 0, links = { "a2" } },
      b1 = { -200, 6, links = { "b2" } }, b2 = { 0, 6, links = { "b1", "b3" } }, b3 = { 200, 6, links = { "b2" } },
    })
  end
  local function tracks(y)
    local t = {}
    for x = -60, 36, 6 do t[#t + 1] = { x = x, y = y, z = 0, v = 20 } end
    return t
  end

  it("follows the suspect's tracks when it is near them", function()
    local idx = split()
    local s = suspect(40, 0, 20, 0, "a2", "a3", idx)
    local flat, meta = C.build(idx, { unit = unit(28, 2.5, 1, 0, 20, "b2", "b3"), suspect = s, trail = tracks(0),
      horizon = 200, back = 8 })
    expect(meta.kind).toBe("trail")
    expect(meta.fallback).toBe("noRoute")
    local p = points(flat)
    expect(p[#p].x > 60).toBe(true)
  end)

  it("says so when the tracks are out of reach, or there are none", function()
    local idx = split()
    local s = suspect(40, 0, 20, 0, "a2", "a3", idx)
    local flat, why = C.build(idx, { unit = unit(28, 2.5, 1, 0, 20, "b2", "b3"), suspect = s, horizon = 200,
      back = 8 })
    expect(flat).toBeNil()
    expect(why).toBe("noRoute")
    flat, why = C.build(idx, { unit = unit(-150, 6, 1, 0, 20, "b1", "b2"), suspect = s, trail = tracks(0),
      horizon = 200, back = 8 })
    expect(flat).toBeNil()
    expect(why).toBe("noRoute")
  end)

  it("does not use the tracks to turn round in the road", function()
    local idx = town()
    local t = {}
    for x = 60, 6, -6 do t[#t + 1] = { x = x, y = 0, z = 0, v = 20 } end -- the suspect came past, westbound
    local s = suspect(0, 0, -20, 0, "o", "e1", idx)
    local flat, why = C.build(idx, { unit = unit(40, 0, 1, 0, 20, "o", "e1"), suspect = s, trail = t,
      horizon = 200, back = 8 })
    expect(flat).toBeNil()
    expect(why).toBe("uTurn")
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

-- Greyson's 2026-12-11 evening run: a cop racing at 80 mph clipped a teammate that was turning round across the
-- road, twice. It saw that car as 1.9 m wide and standing still: it was 5 m across and moving into its path.
describe("obstacles: a car turned across the road", function()
  local function straightFlat()
    local idx = town()
    return C.build(idx, { unit = unit(-150, 0, 1, 0, 20, "w2", "w1"),
      suspect = suspect(250, 0, 25, 0, "e2", "e3", idx), horizon = 400, back = 8 })
  end

  it("takes up its length across the road when it stands sideways, and its width when it is in line", function()
    local flat = straightFlat()
    local cars = {
      { id = 1, x = -60, y = 0, vx = 0, vy = 0, hx = 0, hy = 1, length = 5, width = 2 },  -- across the road
      { id = 2, x = 0, y = 0, vx = 0, vy = 0, hx = 1, hy = 0, length = 5, width = 2 },    -- in line
      { id = 3, x = 60, y = 0, vx = 0, vy = 0, hx = 0.707, hy = 0.707, length = 5, width = 2 }, -- half round
    }
    local obs = C.obstacles(flat, cars, { x = -150, y = 0 }, { reach = 300 })
    expect(obs[1].width).toBeNear(5, 1e-6)
    expect(obs[1].length).toBeNear(2, 1e-6)
    expect(obs[2].width).toBeNear(2, 1e-6)
    expect(obs[2].length).toBeNear(5, 1e-6)
    expect(obs[3].width).toBeNear(0.707 * 7, 0.01)
  end)

  it("covers the ground a car crossing the road sweeps in the next second", function()
    local flat = straightFlat()
    local cars = { { id = 1, x = -60, y = -3, vx = 0, vy = 3, hx = 1, hy = 0, length = 5, width = 2 } }
    local ob = C.obstacles(flat, cars, { x = -150, y = 0 }, { reach = 300 })[1]
    expect(ob.width).toBeNear(2 + 3 * C.OBSTACLE_SWEEP_S, 1e-6)
    expect(ob.y).toBeNear(-3 + 3 * C.OBSTACLE_SWEEP_S / 2, 1e-6) -- the middle of what it sweeps
    expect(ob.x).toBe(-60)
  end)

  it("still sizes a car without a heading by its width", function()
    local flat = straightFlat()
    local ob = C.obstacles(flat, { { x = -60, y = 0, vx = 0, vy = 0 } }, { x = -150, y = 0 }, { reach = 300 })[1]
    expect(ob.width).toBe(C.DEFAULT_CAR.width)
  end)
end)

describe("turnTraffic: looking before turning round", function()
  local me = { pos = { x = 0, y = 0 }, dir = { x = 1, y = 0 } }

  it("waits for a car coming up behind it fast", function()
    local car, eta = C.turnTraffic(me, { { id = 7, x = -100, y = 1, vx = 34, vy = 0 } })
    expect(car.id).toBe(7)
    expect(eta < 3).toBe(true)
  end)

  it("waits for a car coming the other way in the far lane", function()
    expect(C.turnTraffic(me, { { id = 8, x = 80, y = 3.5, vx = -25, vy = 0 } }).id).toBe(8)
  end)

  it("turns when the cars around are parked, going away, far off or slow enough to stop", function()
    expect(C.turnTraffic(me, {
      { id = 1, x = -30, y = 4, vx = 0, vy = 0 },        -- parked
      { id = 2, x = 40, y = 0, vx = 30, vy = 0 },         -- going away
      { id = 3, x = -400, y = 0, vx = 40, vy = 0 },       -- far off
      { id = 4, x = -60, y = 0, vx = 6, vy = 0 },         -- 10 s away
    })).toBeNil()
  end)

  it("waits for a moving car right beside it", function()
    expect(C.turnTraffic(me, { { id = 5, x = -3, y = 3, vx = 2.5, vy = 0 } }).id).toBe(5)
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

-- The road graph as the game hands it over: every link on one side only (map.lua convertToSingleSided,
-- 0.40.6). In game a unit right behind the suspect on the same road got "no race corridor (noRoute)" in
-- one direction of every road, and the game's AI drove (Greyson's logs of 2026-12-10: 25 times in two
-- sessions, e.g. unit on DR293_13-DR293_12, suspect on DR293_11-DR293_10).
describe("on the game's one-sided road graph", function()
  local function highway(oneWay)
    local nodes = {}
    for i = 1, 8 do
      local links = {}
      if i > 1 then -- kept at the outNode, under the name of the inNode
        links["h" .. (i - 1)] = { inNode = "h" .. (i - 1), outNode = "h" .. i, oneWay = oneWay, drivability = 1 }
      end
      nodes["h" .. i] = { pos = { x = (i - 1) * 70, y = 0, z = 0 }, radius = 5, links = links }
    end
    local idx = R.newIndex()
    while not R.indexStep(idx, nodes) do end
    return idx
  end

  for _, case in ipairs({ { "eastbound", 1 }, { "westbound", -1 } }) do
    local name, dir = case[1], case[2]
    it("finds the way along a two-way road " .. name, function()
      local idx = highway(false)
      local ux, sx = dir > 0 and 80 or 400, dir > 0 and 230 or 250
      local function edge(x)
        local i = math.floor(x / 70) + 1
        return "h" .. i, "h" .. (i + 1)
      end
      local u1, u2 = edge(ux)
      local s1, s2 = edge(sx)
      local _, meta = C.build(idx, { unit = unit(ux, 0, dir, 0, 30, u1, u2),
        suspect = suspect(sx, 0, 30 * dir, 0, s1, s2, idx), horizon = 300, back = 8 })
      expect(meta.kind).toBe("road")
    end)
  end

  it("finds the way along a one-way road in its direction", function()
    local idx = highway(true)
    local _, meta = C.build(idx, { unit = unit(80, 0, 1, 0, 30, "h2", "h3"),
      suspect = suspect(230, 0, 30, 0, "h4", "h5", idx), horizon = 300, back = 8 })
    expect(meta.kind).toBe("road")
  end)
end)

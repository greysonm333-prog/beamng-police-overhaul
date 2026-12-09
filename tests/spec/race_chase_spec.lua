-- End to end, as far as it goes without the game: a suspect drives through a small town; the chase side
-- builds corridors from the road graph (pog_chase_corridor) twice a second; the race driver drives them
-- on the simulated tyre-limited car. Proves that the pieces fit: corridor format, widths from node
-- radius, corners at road junctions, the gap to the suspect.

local R = require("modfile")("lua/ge/extensions/pog/chase/roads.lua")
local P = require("modfile")("lua/ge/extensions/pog/chase/predict.lua")
local C = require("modfile")("lua/ge/extensions/pog/chase/corridor.lua")
local RD = require("pog_lib/race_driver")
local Sim = require("sim_car")

local DT = 1 / 60
local HALF = 4.5 -- m, road half-width (node radius)

local function below(value, limit, what)
  if not (value <= limit) then -- luacheck: ignore 581
    error(string.format("%s: %.3f is not below %.3f", what, value, limit), 2)
  end
end

local function above(value, limit, what)
  if not (value >= limit) then -- luacheck: ignore 581
    error(string.format("%s: %.3f is not above %.3f", what, value, limit), 2)
  end
end

-- A road as a chain of nodes through `pts` ({x, y}), plus side roads; returns the index and the chain.
local function town()
  local main = {
    { 0, 0 }, { 60, 0 }, { 120, 0 }, { 180, 0 }, { 240, 0 },           -- east
    { 240, 60 }, { 240, 120 }, { 240, 180 },                           -- 90 left: north
    { 280, 215 }, { 330, 235 }, { 390, 235 },                          -- bends right, east again
    { 450, 235 }, { 500, 200 }, { 520, 150 }, { 520, 90 }, { 520, 30 }, -- sweeps right: south
    { 520, -30 }, { 520, -90 },
  }
  local nodes = {}
  for i, p in ipairs(main) do
    local links = {}
    if i > 1 then links["m" .. (i - 1)] = { drivability = 1 } end
    if i < #main then links["m" .. (i + 1)] = { drivability = 1 } end
    nodes["m" .. i] = { pos = { x = p[1], y = p[2], z = 0 }, radius = HALF, links = links }
  end
  -- side roads at the first corner (straight on) and half-way (a T to the north)
  nodes.s1 = { pos = { x = 300, y = 0, z = 0 }, radius = HALF, links = { m5 = { drivability = 1 } } }
  nodes.m5.links.s1 = { drivability = 1 }
  nodes.s2 = { pos = { x = 390, y = 300, z = 0 }, radius = HALF, links = { m11 = { drivability = 1 } } }
  nodes.m11.links.s2 = { drivability = 1 }
  local idx = R.newIndex()
  while not R.indexStep(idx, nodes) do end
  return idx, main
end

-- The closest road edge to a point, the brute-force way (the game has map.findClosestRoad).
local function closestEdge(idx, x, y)
  local best, n1, n2
  for _, a in ipairs(idx.list) do
    for _, l in ipairs(a.links) do
      local b = idx.byName[l.to]
      local ex, ey = b.x - a.x, b.y - a.y
      local len2 = ex * ex + ey * ey
      local t = math.max(0, math.min(1, ((x - a.x) * ex + (y - a.y) * ey) / len2))
      local d = math.sqrt((x - a.x - ex * t) ^ 2 + (y - a.y - ey * t) ^ 2)
      if not best or d < best then best, n1, n2 = d, a.name, b.name end
    end
  end
  return n1, n2, best
end

-- A suspect that drives the main road's centre line: fast on the straights, slower into the corners.
local function newSuspect(main, s0, vFast, vCorner)
  local arc = { 0 }
  for i = 2, #main do
    arc[i] = arc[i - 1] + math.sqrt((main[i][1] - main[i - 1][1]) ^ 2 + (main[i][2] - main[i - 1][2]) ^ 2)
  end
  local sus = { s = s0, v = vFast }
  local function at(s)
    local i = 1
    while i < #main - 1 and arc[i + 1] < s do i = i + 1 end
    local u = math.max(0, math.min(1, (s - arc[i]) / (arc[i + 1] - arc[i])))
    local ex, ey = main[i + 1][1] - main[i][1], main[i + 1][2] - main[i][2]
    local len = math.sqrt(ex * ex + ey * ey)
    return main[i][1] + ex * u, main[i][2] + ey * u, ex / len, ey / len, i
  end
  -- corner ahead within 35 m (heading change at the next node above 20 degrees): slow down
  function sus.step(dt)
    local _, _, tx, ty, i = at(sus.s)
    local want = vFast
    for k = i + 1, math.min(#main - 1, i + 2) do
      if arc[k] - sus.s < 35 and arc[k] - sus.s > -8 then
        local ex, ey = main[k + 1][1] - main[k][1], main[k + 1][2] - main[k][2]
        local len = math.sqrt(ex * ex + ey * ey)
        if (ex * tx + ey * ty) / len < math.cos(math.rad(20)) then want = vCorner end
      end
    end
    if arc[#main] - 1 - sus.s < sus.v * sus.v / (2 * 6) + 2 then want = 0 end -- the road ends: brake to a stop
    local rate = want < sus.v and 7 or 3.5
    sus.v = sus.v + math.max(-rate * dt, math.min(rate * dt, want - sus.v))
    sus.s = math.min(arc[#main] - 1, sus.s + sus.v * dt)
  end
  function sus.pose()
    local x, y, tx, ty = at(sus.s)
    local v = sus.v
    return { pos = { x = x, y = y, z = 0 }, dir = { x = tx, y = ty }, vel = { x = tx * v, y = ty * v }, speed = v }
  end
  sus.length = arc[#main]
  return sus
end

-- Run the chase. Returns a log of what the cop did.
local function run(opts)
  local idx, main = town()
  local sus = newSuspect(main, opts.suspectStart or 70, opts.vFast or 24, opts.vCorner or 9)
  local car = Sim.new({ x = opts.copX or 5, y = opts.copY or 0, heading = 0, speed = opts.copSpeed or 18 })
  local d = RD.new()
  RD.command(d, { gap = opts.gap or 7, aggression = opts.aggression or 0.75 })
  local log = { outside = -math.huge, minGap = math.huge, faults = {}, kinds = {}, refused = {}, top = 0 }
  local t, nextFeed = 0, 0
  for _ = 1, math.floor((opts.seconds or 60) / DT) do
    sus.step(DT)
    local sp = sus.pose()
    local inp = Sim.pose(car)
    if t >= nextFeed then
      nextFeed = nextFeed + 0.5
      local n1, n2, off = closestEdge(idx, inp.x, inp.y)
      local s1, s2, soff = closestEdge(idx, sp.pos.x, sp.pos.y)
      local horizon = math.max(120, math.min(400, car.speed ^ 2 / 16 * 1.2 + 80))
      local flat, meta = C.build(idx, {
        unit = { pos = { x = inp.x, y = inp.y, z = 0 }, dir = { x = inp.fx, y = inp.fy }, speed = car.speed,
          n1 = n1, n2 = n2, roadDist = math.max(0, off - HALF) },
        suspect = { pos = sp.pos, dir = sp.dir, vel = sp.vel, speed = sp.speed, n1 = s1, n2 = s2,
          roadDist = math.max(0, soff - HALF),
          ahead = P.path(idx, sp.pos, sp.vel, s1, s2, { horizonS = 8 }) },
        horizon = horizon, back = 8 })
      if flat then
        log.kinds[meta.kind] = (log.kinds[meta.kind] or 0) + 1
        RD.setCorridor(d, flat, { vEnd = meta.vEnd })
      else
        log.refused[meta] = (log.refused[meta] or 0) + 1
      end
    end
    inp.grip = 1.0
    -- the suspect's rear bumper, 2.3 m behind its centre
    inp.target = { x = sp.pos.x - sp.dir.x * 2.3, y = sp.pos.y - sp.dir.y * 2.3, vx = sp.vel.x, vy = sp.vel.y }
    inp.targetAge = 0
    local out = RD.update(d, inp, DT)
    if out.fault then log.faults[#log.faults + 1] = out.fault end
    local _, _, off = closestEdge(idx, car.x, car.y)
    log.outside = math.max(log.outside, off + car.width / 2 - HALF)
    local gap = math.sqrt((inp.target.x - inp.x) ^ 2 + (inp.target.y - inp.y) ^ 2)
    log.minGap = math.min(log.minGap, gap)
    log.top = math.max(log.top, car.speed)
    log.gap, log.t = gap, t
    if opts.each then opts.each(t, car, sp, gap, out) end
    Sim.step(car, out.steer, out.throttle, out.brake, DT)
    t = t + DT
  end
  log.car, log.suspect = car, sus
  return log
end

describe("race driver on corridors built from the road graph", function()
  it("chases a suspect through a town without leaving the road or hitting it", function()
    local log = run({ seconds = 55 })
    expect(#log.faults).toBe(0)
    expect(next(log.refused)).toBeNil()
    -- the body may hang over the inside corner of a junction by less than half a metre (clipping the apex)
    below(log.outside, 0.45, "car outside the road")
    above(log.minGap, 2.5, "closest to the suspect")
    above(log.top, 22, "top speed")
  end)

  it("catches up with a suspect that starts far ahead and then sits at its gap", function()
    local gaps = {}
    local log = run({ seconds = 55, suspectStart = 160, vFast = 20, vCorner = 9,
      each = function(t, _, _, gap) gaps[#gaps + 1] = { t = t, gap = gap } end })
    expect(#log.faults).toBe(0)
    below(log.outside, 0.6, "car outside the road")
    -- within 25 s the 150 m lead is gone ...
    local closed
    for _, g in ipairs(gaps) do
      if g.gap < 20 then closed = g.t break end
    end
    above(closed and 1 or 0, 1, "closed up at all")
    below(closed, 25, "seconds to close up")
    above(log.minGap, 2.5, "closest to the suspect")
  end)

  it("stops behind the suspect when it stops at the end of the road", function()
    local log = run({ seconds = 75 })
    below(log.car.speed, 0.3, "final speed")
    above(log.gap, 2.5, "final gap") -- it stops closer than its 7 m while the suspect brakes hard; no contact
    below(log.gap, 12.0, "final gap")
    above(log.minGap, 2.5, "closest to the suspect")
    expect(#log.faults).toBe(0)
  end)

  it("joins the chase from the verge beside the road", function()
    local log = run({ seconds = 30, copY = -9, copSpeed = 6 })
    expect(#log.faults).toBe(0)
    below(log.outside, 5.5, "car outside the road (it starts 5.5 m outside)")
    above(log.top, 20, "top speed")
    below(log.gap, 40, "gap after 30 s")
  end)
end)

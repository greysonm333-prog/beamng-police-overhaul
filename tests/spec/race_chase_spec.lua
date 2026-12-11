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
-- `accel` (optional): function(v) -> m/s2 it speeds up with (default 3.5).
local function newSuspect(main, s0, vFast, vCorner, accel)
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
    local rate = want < sus.v and 7 or (accel and accel(sus.v) or 3.5)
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
  local idx, main = (opts.town or town)()
  local way = opts.path or main -- the suspect's way: the main road, or its own line across country
  local sus = newSuspect(way, opts.suspectStart or 70, opts.vFast or 24, opts.vCorner or 9, opts.accel)
  if opts.suspectSpeed then sus.v = opts.suspectSpeed end
  local car = Sim.new({ x = opts.copX or 5, y = opts.copY or 0, heading = 0, speed = opts.copSpeed or 18 })
  local d = RD.new()
  RD.command(d, { gap = opts.gap or 7, aggression = opts.aggression or 0.75 })
  local log = { outside = -math.huge, minGap = math.huge, faults = {}, kinds = {}, refused = {}, top = 0,
    astray = 0, astrayLate = 0, unknown = 0, topOff = 0 }
  local t, nextFeed, nextTick, lastKind = 0, 0, 0, nil
  local trail = {} -- the suspect's tracks, as pog_chase_racing.recordTrail keeps them (a crumb every 6 m)
  for _ = 1, math.floor((opts.seconds or 60) / DT) do
    sus.step(DT)
    local sp = sus.pose()
    local inp = Sim.pose(car)
    local crumb = trail[#trail]
    if opts.path and (not crumb or (crumb.x - sp.pos.x) ^ 2 + (crumb.y - sp.pos.y) ^ 2 >= 36) then
      trail[#trail + 1] = { x = sp.pos.x, y = sp.pos.y, z = 0, v = sp.speed }
    end
    -- Like pog_chase_racing.drive: a corridor every half second, and one at once (with the chase's next
    -- tick, 10 a second) when the suspect leaves the road while the unit still has the road as its corridor.
    local s1, s2, soff
    local due = t >= nextFeed
    if not due and opts.path and lastKind == "road" and t >= nextTick then
      s1, s2, soff = closestEdge(idx, sp.pos.x, sp.pos.y)
      due = C.leftRoad(idx, { pos = sp.pos, vel = sp.vel, n1 = s1, n2 = s2, roadDist = math.max(0, soff - HALF) })
    end
    if t >= nextTick then nextTick = nextTick + 0.1 end
    if due then
      nextFeed = t + 0.5
      local n1, n2, off = closestEdge(idx, inp.x, inp.y)
      s1, s2, soff = closestEdge(idx, sp.pos.x, sp.pos.y)
      local horizon = math.max(120, math.min(400, car.speed ^ 2 / 16 * 1.2 + 80))
      local flat, meta = C.build(idx, {
        unit = { pos = { x = inp.x, y = inp.y, z = 0 }, dir = { x = inp.fx, y = inp.fy }, speed = car.speed,
          n1 = n1, n2 = n2, roadDist = math.max(0, off - HALF) },
        suspect = { pos = sp.pos, dir = sp.dir, vel = sp.vel, speed = sp.speed, n1 = s1, n2 = s2,
          roadDist = math.max(0, soff - HALF),
          ahead = P.path(idx, sp.pos, sp.vel, s1, s2, { horizonS = 8 }) },
        trail = opts.path and trail or nil, horizon = horizon, back = 8,
        closestRoad = function(pos) return closestEdge(idx, pos.x, pos.y) end })
      if flat then
        log.kinds[meta.kind] = (log.kinds[meta.kind] or 0) + 1
        lastKind = meta.kind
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
    if opts.path and off > HALF then
      -- off the road: how far from the suspect's tracks (the only ground known to be drivable)?
      local away = math.huge
      for i = 2, #trail do
        local a, b = trail[i - 1], trail[i]
        local ex, ey = b.x - a.x, b.y - a.y
        local u = math.max(0, math.min(1, ((car.x - a.x) * ex + (car.y - a.y) * ey) / (ex * ex + ey * ey)))
        away = math.min(away, math.sqrt((car.x - a.x - ex * u) ^ 2 + (car.y - a.y - ey * u) ^ 2))
      end
      log.astray = math.max(log.astray, away)
      if t >= (opts.settled or 0) then log.astrayLate = math.max(log.astrayLate, away) end
      -- ... and from any ground somebody has driven: the tracks or the road
      log.unknown = math.max(log.unknown, math.min(away, off - HALF))
      log.topOff = math.max(log.topOff, car.speed)
    end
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

-- Greyson, 2026-12-10, in game: "cops spawned using 1 cop behind me ... on highway while moving tested from
-- 10-60 mph they always swerve right into the wall". His lane lay outside the road as the map knows it.
describe("a cop placed right behind a suspect that drives beside the map's road", function()
  for _, case in ipairs({ { 9, 6 }, { 9, 13 }, { 9, 27 }, { 14, 13 }, { 6.5, 13 }, { 5.3, 13 }, { 4.4, 13 },
      { 3.6, 27 }, { 3.6, 6 } }) do
    local y, v = case[1], case[2]
    it(string.format("stays in its wheel tracks (%.1f m from the road's middle, %d m/s)", y, v), function()
      local side = 0
      local log = run({ seconds = 6, path = { { 0, y }, { 120, y }, { 238, y } }, suspectStart = 40, vFast = v,
        vCorner = v, copX = 32, copY = y, copSpeed = v, gap = 4.5, aggression = 1,
        each = function(_, car) side = math.max(side, math.abs(car.y - y)) end })
      expect(#log.faults).toBe(0)
      below(side, 1.0, "furthest from the suspect's line (m)")
      above(log.minGap, 1.5, "closest to the suspect")
    end)
  end
end)

-- Greyson, 2026-12-10: "if I switched to the same exact car as the cop like same speed and everything and then
-- just accelerate. The cop always falls super far behind." Simulated: on the road it lost 2 m/s to the same
-- car all the way and stopped at 60 m/s; in a lane beside the map's road (his highway) the end of its
-- corridor held it under about 45 m/s, and 45 m behind it was sent across to the map's road at walking pace.
describe("a suspect that floors it in the same car on a highway", function()
  local function highway()
    local nodes, main = {}, {}
    for i = 1, 100 do
      main[i] = { (i - 1) * 60, 0 }
      local links = {}
      if i > 1 then links["m" .. (i - 1)] = { drivability = 1 } end
      if i < 100 then links["m" .. (i + 1)] = { drivability = 1 } end
      nodes["m" .. i] = { pos = { x = main[i][1], y = 0, z = 0 }, radius = HALF, links = links }
    end
    local idx = R.newIndex()
    while not R.indexStep(idx, nodes) do end
    return idx, main
  end
  -- What the simulated car does with the pedal on the floor (sim_car's engine, drag and rolling resistance).
  local function flatOut(v)
    local c = Sim.DEFAULTS
    return math.min(c.maxDriveAccel * 0.68, c.power / c.mass / math.max(v, 5)) - c.dragCoef * v * v / c.mass
      - c.rolling
  end

  for _, case in ipairs({ { 0, 1 }, { 9, 1 }, { 4, 0.75 }, { 14, 0.75 } }) do
    local y, aggression = case[1], case[2]
    it(string.format("keeps up to 65 m/s (%d m from the road's middle, aggression %.2f)", y, aggression),
        function()
      local worst, side = 0, 0
      local log = run({ seconds = 24, town = highway, path = { { 0, y }, { 3000, y }, { 5900, y } },
        suspectStart = 40, vFast = 80, vCorner = 80, accel = flatOut, suspectSpeed = 24, copX = 30, copY = y,
        copSpeed = 24,
        gap = 4.5, aggression = aggression,
        each = function(_, car, _, gap)
          worst = math.max(worst, gap - (4.5 + 0.2 * car.speed))
          side = math.max(side, math.abs(car.y - y))
        end })
      expect(#log.faults).toBe(0)
      above(log.suspect.v, 65, "the suspect's speed at the end")
      below(worst, 6.0, "m further back than the gap it keeps")
      below(side, 1.0, "furthest from the suspect's line (m)")
      above(log.minGap, 1.5, "closest to the suspect")
    end)
  end
end)

describe("race driver off the road", function()
  -- The suspect leaves the road at x = 120 and cuts the first corner across a field, back onto the road north
  -- of the junction; then it follows the road.
  local function cornerCut()
    return {
      { 0, 0 }, { 60, 0 }, { 120, 0 }, { 160, 12 }, { 198, 45 }, { 224, 90 }, { 240, 130 }, { 240, 180 },
      { 280, 215 }, { 330, 235 }, { 390, 235 }, { 450, 235 }, { 500, 200 }, { 520, 150 }, { 520, 90 },
      { 520, 30 }, { 520, -30 }, { 520, -90 },
    }
  end
  -- Off at x = 120 into open country to the south-east, in a long bend, and it stops out there.
  local function field()
    return { { 0, 0 }, { 60, 0 }, { 120, 0 }, { 170, -25 }, { 220, -70 }, { 280, -100 }, { 350, -105 },
      { 420, -90 }, { 480, -60 }, { 530, -150 } }
  end

  it("follows the suspect's tracks across a field and takes the road again behind it", function()
    local log = run({ seconds = 45, path = cornerCut(), vFast = 20, vCorner = 12 })
    expect(#log.faults).toBe(0)
    expect(next(log.refused)).toBeNil()
    above(log.kinds.trail or 0, 3, "corridors along the tracks")
    above(log.kinds.road or 0, 10, "corridors along the road")
    below(log.astray, 3.5, "off the road and away from the tracks")
    above(log.minGap, 2.5, "closest to the suspect")
    below(log.gap, 30, "gap at the end")
  end)

  -- The lead unit is some 10 m behind when the suspect darts off the road. It is told with the chase's next
  -- tick, a little past the place and too fast to turn on the spot, and sweeps across to the suspect's line
  -- (pog_chase_corridor, "sweep"): for a moment it is wider of the tracks than their 3 m of room, in the
  -- wedge between them and the road. How wide depends on when between two ticks the suspect turned (starts
  -- 68, 73 and 80 are the worst of 60 .. 80: 3.5 - 3.8 m; told only with the next regular corridor it was
  -- up to 7.5 m, and the careful way cost it the suspect). From then on it is on the tracks.
  for _, start in ipairs({ 68, 70, 73, 80 }) do
    it("stays on the tracks in open country, at a speed near the suspect's, and stops behind it (start "
        .. start .. ")", function()
      local log = run({ seconds = 60, path = field(), vFast = 17, vCorner = 11, suspectStart = start,
        settled = 10 })
      expect(#log.faults).toBe(0)
      expect(next(log.refused)).toBeNil()
      below(log.astray, 4.5, "away from the tracks where the suspect darted off the road")
      below(log.unknown, 4.0, "away from the tracks and the road")
      below(log.astrayLate, 3.5, "away from the tracks after that")
      below(log.topOff, 17 * 1.15 + 2 + 0.5, "top speed off the road")
      above(log.minGap, 2.5, "closest to the suspect")
      below(log.car.speed, 0.3, "final speed")
      below(log.gap, 14, "final gap")
    end)
  end

  it("catches up across the field with a suspect that has a lead", function()
    -- Its tracks begin where it was first seen: on the verge, 9 m outside the road's edge. The cop comes
    -- along the road at 70 mph, brakes on the road, and turns off where the road passes the tracks.
    local slowest = math.huge
    local log = run({ seconds = 40, path = field(), suspectStart = 150, vFast = 15, vCorner = 11,
      each = function(t, car) if t > 2 and t < 12 then slowest = math.min(slowest, car.speed) end end })
    expect(#log.faults).toBe(0)
    expect(next(log.refused)).toBeNil()
    below(log.astray, 10, "away from the tracks (the verge between the road and where they begin)")
    above(slowest, 5, "slowest while joining the tracks (a spin shows as a sudden stop)")
    above(log.minGap, 2.5, "closest to the suspect")
    below(log.gap, 20, "gap after 40 s")
  end)
end)

-- In-game run 2026-12-11: far-off units on the game's aiGoto crashed, ended in ditches or got lost. Responders,
-- cutoffs and posts now drive to their road node with the race driver (pog_chase_racing.driveTo).
describe("race driver on a corridor to a road node (responding, cutting off)", function()
  local function respond(goal, seconds)
    local idx = town()
    local car = Sim.new({ x = 5, y = 0, heading = 0, speed = 0 })
    local d = RD.new()
    RD.command(d, { aggression = 1 }) -- no gap: there is no suspect to keep one to (pog_chase_racing.driveTo)
    local node = idx.byName[goal]
    local log = { outside = -math.huge, refused = 0, top = 0 }
    local t, nextFeed = 0, 0
    for _ = 1, math.floor(seconds / DT) do
      local inp = Sim.pose(car)
      if t >= nextFeed then
        nextFeed = t + 0.5
        local n1, n2, off = closestEdge(idx, inp.x, inp.y)
        local flat, meta = C.build(idx, {
          unit = { pos = { x = inp.x, y = inp.y, z = 0 }, dir = { x = inp.fx, y = inp.fy }, speed = car.speed,
            n1 = n1, n2 = n2, roadDist = math.max(0, off - HALF) },
          goalNode = goal, horizon = math.max(120, math.min(400, car.speed ^ 2 / 16 * 1.2 + 80)), back = 8 })
        if flat then
          RD.setCorridor(d, flat, { vEnd = meta.vEnd or 0 })
        elseif (inp.x - node.x) ^ 2 + (inp.y - node.y) ^ 2 > 30 ^ 2 then
          log.refused = log.refused + 1 -- (at the node there is no way left to drive: nothing to refuse)
          log.why = meta
        end
      end
      inp.grip = 1.0
      local out = RD.update(d, inp, DT)
      local _, _, off = closestEdge(idx, car.x, car.y)
      log.outside = math.max(log.outside, off + car.width / 2 - HALF)
      log.top = math.max(log.top, car.speed)
      Sim.step(car, out.steer, out.throttle, out.brake, DT)
      t = t + DT
    end
    log.left = math.sqrt((car.x - node.x) ^ 2 + (car.y - node.y) ^ 2)
    log.car = car
    return log
  end

  it("drives across town through the corners to the node and stops there, on the road all the way", function()
    local log = respond("m16", 60)
    expect(log.refused).toBe(0)
    below(log.outside, 0.3, "outside the road")
    below(log.left, 15, "metres from the node at the end")
    below(log.car.speed, 1.0, "speed at the end")
    above(log.top, 20, "top speed on the way")
  end)
end)

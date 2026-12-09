-- pog_lib/raceline: racing line and speed envelope through corridors with known answers.
local RL = require("pog_lib/raceline")

-- A corridor from way points { x, y }, sampled every `step` m, with the same room on both sides.
local function road(way, half, step)
  local pts = {}
  for i = 1, #way - 1 do
    local ax, ay, bx, by = way[i][1], way[i][2], way[i + 1][1], way[i + 1][2]
    local len = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
    local n = math.max(1, math.floor(len / (step or 10) + 0.5))
    for k = 0, n - 1 do
      pts[#pts + 1] = { x = ax + (bx - ax) * k / n, y = ay + (by - ay) * k / n, z = 0, wl = half, wr = half }
    end
  end
  local last = way[#way]
  pts[#pts + 1] = { x = last[1], y = last[2], z = 0, wl = half, wr = half }
  return RL.corridor(pts)
end

-- Distance from a point to the corridor's centre polyline.
local function centreDistance(C, x, y)
  local best = math.huge
  for i = 1, C.n - 1 do
    local ex, ey = C.x[i + 1] - C.x[i], C.y[i + 1] - C.y[i]
    local len2 = ex * ex + ey * ey
    local t = math.max(0, math.min(1, ((x - C.x[i]) * ex + (y - C.y[i]) * ey) / len2))
    best = math.min(best, math.sqrt((x - C.x[i] - ex * t) ^ 2 + (y - C.y[i] - ey * t) ^ 2))
  end
  return best
end

local function minRadius(line)
  local worst, at = 0, 1
  for i = 1, line.n do
    if math.abs(line.k[i]) > worst then worst, at = math.abs(line.k[i]), i end
  end
  return worst > 0 and 1 / worst or math.huge, at
end

local function plan(C, opts)
  opts = opts or {}
  local st = RL.plan(C, opts.s0 or 0, { ds = opts.ds or 4, maxN = opts.maxN or 80, shrink = opts.shrink or 1.4,
    o1 = opts.o1 or 0, o2 = opts.o2 or opts.o1 or 0, refine = opts.refine, prepare = opts.prepare })
  return RL.line(st), st
end

local CORNER = { { 0, 0 }, { 100, 0 }, { 100, 100 } }  -- east, then a 90 degree left turn north

describe("corridor", function()
  it("keeps arc lengths, drops repeated points and needs two points", function()
    local C = RL.corridor({ { 0, 0, 0, 3, 3 }, { 0, 0, 0, 3, 3 }, { 3, 4, 0, 3, 3 } })
    expect(C.n).toBe(2)
    expect(C.arc[2]).toBe(5)
    expect(RL.corridor({ { 1, 1 } })).toBe(nil)
  end)

  it("reads the flat array the car receives, a cap of 0 meaning none", function()
    local C = RL.corridorFromFlat({ 0, 0, 1, 4, 5, 0, 10, 0, 2, 4, 5, 12 })
    expect(C.n).toBe(2)
    expect(C.wl[1]).toBe(4)
    expect(C.wr[2]).toBe(5)
    expect(C.z[2]).toBe(2)
    expect(C.cap[1]).toBe(math.huge)
    expect(C.cap[2]).toBe(12)
  end)

  it("locates a point: arc position, offset to the left, also before the start", function()
    local C = road({ { 0, 0 }, { 100, 0 } }, 5)
    local s, y = RL.locate(C, 42, 2)
    expect(s).toBeNear(42, 1e-9)
    expect(y).toBeNear(2, 1e-9)
    s, y = RL.locate(C, -6, -1)
    expect(s).toBeNear(-6, 1e-9)
    expect(y).toBeNear(-1, 1e-9)
  end)
end)

describe("racing line", function()
  it("stays in the middle of a straight road", function()
    local line, st = plan(road({ { 0, 0 }, { 300, 0 } }, 5))
    for i = 1, line.n do
      expect(math.abs(st.o[i]) < 0.01).toBe(true)
      expect(math.abs(line.k[i]) < 1e-5).toBe(true)
    end
  end)

  it("takes a 90 degree corner out, in and out", function()
    local C = road(CORNER, 5)
    local line = plan(C)
    local r, at = minRadius(line)
    -- the centre line with its vertex rounded turns in about 7 m; the line more than doubles that
    expect(r > 15).toBe(true)
    -- apex: close to the inside corner (96.4, 3.6) of the usable road
    expect(math.sqrt((line.x[at] - 96.4) ^ 2 + (line.y[at] - 3.6) ^ 2) < 2.5).toBe(true)
    -- entry on the outside (right of the road going east), exit on the outside (east of the road going north)
    local entry, exit = math.huge, -math.huge
    for i = 1, line.n do
      if line.x[i] > 50 and line.x[i] < 85 then entry = math.min(entry, line.y[i]) end
      if line.y[i] > 15 and line.y[i] < 50 then exit = math.max(exit, line.x[i]) end
    end
    expect(entry < -3).toBe(true)
    expect(exit > 103).toBe(true)
  end)

  it("mirrors for a right-hand corner", function()
    local line = plan(road({ { 0, 0 }, { 100, 0 }, { 100, -100 } }, 5))
    local left = plan(road(CORNER, 5))
    for i = 1, math.min(line.n, left.n) do
      expect(line.x[i]).toBeNear(left.x[i], 1e-6)
      expect(line.y[i]).toBeNear(-left.y[i], 1e-6)
      expect(line.k[i]).toBeNear(-left.k[i], 1e-6)
    end
  end)

  it("never leaves the usable road", function()
    for _, way in ipairs({ CORNER, { { 0, 0 }, { 80, 0 }, { 80, 60 }, { 160, 60 }, { 160, 0 }, { 260, 0 } },
      { { 0, 0 }, { 60, 0 }, { 110, 30 }, { 160, 0 }, { 210, 30 }, { 280, 30 } },
      { { 0, 0 }, { 90, 0 }, { 60, 70 }, { 150, 70 } } }) do
      for _, half in ipairs({ 3, 5, 8 }) do
        local C = road(way, half)
        local line = plan(C, { shrink = 1.4, maxN = 110 })
        for i = 1, line.n do
          expect(centreDistance(C, line.x[i], line.y[i]) <= half - 1.4 + 0.02).toBe(true)
        end
      end
    end
  end)

  it("straightens an S bend", function()
    local way = { { 0, 0 }, { 60, 0 }, { 100, 8 }, { 140, 0 }, { 200, 0 } }
    local C = road(way, 6)
    local line = plan(C)
    local centre = RL.line(RL.stations(C, 0, 4, 80, { shrink = 1.4 }))
    expect(minRadius(line) > 3 * minRadius(centre)).toBe(true)
  end)

  it("starts where the car is and where it points, and comes back from outside the road", function()
    local C = road({ { 0, 0 }, { 300, 0 } }, 5)
    local line = plan(C, { o1 = 2, o2 = 2.8, refine = 0 })
    local st
    expect(line.y[1]).toBeNear(2, 1e-9)
    expect(line.y[2]).toBeNear(2.8, 1e-9)
    expect(math.abs(line.y[line.n]) < 0.5).toBe(true)
    -- a car 7 m to the left of a road with 3.6 m of usable room each side
    line, st = plan(C, { o1 = 7, o2 = 7, refine = 0 })
    expect(line.y[1]).toBeNear(7, 1e-9)
    local back
    for i = 1, line.n do
      if line.y[i] <= 3.6 + 1e-6 then back = line.x[i] break end
    end
    expect(back ~= nil and back < 40).toBe(true)
    expect(st.hi[st.n]).toBeNear(3.6, 0.1)
  end)

  it("uses the room it is given: a wider road gives a faster corner", function()
    local narrow = minRadius((plan(road(CORNER, 4), { refine = 4 })))
    local wide = minRadius((plan(road(CORNER, 8), { refine = 4 })))
    expect(wide > narrow * 1.4).toBe(true)
  end)

  it("drives the centre of a road no wider than the car", function()
    local C = road(CORNER, 1.2)
    local line = plan(C, { shrink = 1.4 })
    for i = 1, line.n do
      expect(centreDistance(C, line.x[i], line.y[i]) < 0.9).toBe(true)
    end
  end)

  it("is cheap enough to plan in a car's own thread", function()
    local C = road({ { 0, 0 }, { 80, 0 }, { 80, 60 }, { 160, 60 }, { 160, 0 }, { 260, 0 } }, 5)
    local t0 = os.clock()
    for _ = 1, 20 do plan(C, { maxN = 80 }) end
    expect((os.clock() - t0) / 20 < 0.02).toBe(true) -- 20 ms is a very generous bound for CI machines
  end)
end)

describe("where a plan starts", function()
  it("lets prepare set the first two offsets from the stations themselves", function()
    local C = road({ { 0, 0 }, { 200, 0 } }, 5)
    local seen = {}
    local st = RL.plan(C, 0, { shrink = 1.4, refine = 2, prepare = function(_, round)
      seen[#seen + 1] = round
      if round == 0 then return 1.5, 1.5 end
    end })
    expect(seen).toEqual({ 0, 1, 2 })
    local line = RL.line(st)
    expect(line.y[1]).toBeNear(1.5, 1e-6)
    expect(line.y[2]).toBeNear(1.5, 1e-6)
  end)
end)

describe("planning again from the line driven so far", function()
  local function points(st)
    local out = {}
    for i = 1, st.n do
      out[i] = { st.x[i] + st.o[i] * st.nx[i], st.y[i] + st.o[i] * st.ny[i] }
    end
    return out
  end

  local function nearestGap(pts, x, y)
    local best = math.huge
    for _, p in ipairs(pts) do best = math.min(best, math.sqrt((p[1] - x) ^ 2 + (p[2] - y) ^ 2)) end
    return best
  end

  it("improves the corner call by call, then keeps the line where nothing changes", function()
    local C = road(CORNER, 8)
    local st = RL.plan(C, 0, { ds = 4, maxN = 80, shrink = 1.4, refine = 1 })
    local first = minRadius(RL.line(st))
    for _ = 1, 5 do
      local p = points(st)
      st = RL.replan(C, st, { x = p[1][1], y = p[1][2], maxN = 80 })
      expect(st ~= nil).toBe(true)
    end
    expect(minRadius(RL.line(st)) > first * 1.5).toBe(true)
    local before = points(st)
    local after = points(RL.replan(C, st, { x = before[1][1], y = before[1][2], maxN = 80 }))
    for i = 1, 40 do expect(nearestGap(before, after[i][1], after[i][2]) < 0.5).toBe(true) end
  end)

  it("starts at the car as it drives on, and at its offset from the old line", function()
    local C = road(CORNER, 5)
    local st = RL.plan(C, 0, { ds = 4, maxN = 60, shrink = 1.4 })
    local p = points(st)
    -- the car is at the 6th point of the old line, 0.4 m to its left
    local nx, ny = -(p[7][2] - p[5][2]), p[7][1] - p[5][1]
    local l = math.sqrt(nx * nx + ny * ny)
    local cx, cy = p[6][1] + nx / l * 0.4, p[6][2] + ny / l * 0.4
    local again = RL.replan(C, st, { x = cx, y = cy, maxN = 60, o1 = 0.4, o2 = 0.4 })
    local q = points(again)
    expect(math.sqrt((q[1][1] - cx) ^ 2 + (q[1][2] - cy) ^ 2) < 0.05).toBe(true)
    -- and it still reaches the end of the corridor
    expect(q[#q][2] > 80).toBe(true)
  end)

  it("drops the part of the old line that the new corridor no longer covers", function()
    local st = RL.plan(road(CORNER, 5), 0, { ds = 4, maxN = 60, shrink = 1.4 })
    -- the suspect went straight on instead of turning left
    local straight = road({ { 0, 0 }, { 100, 0 }, { 250, 0 } }, 5)
    local again = RL.replan(straight, st, { x = 20, y = st.o[6], maxN = 60 })
    expect(again ~= nil).toBe(true)
    local q = points(again)
    for _, pt in ipairs(q) do expect(math.abs(pt[2]) <= 3.6 + 0.05).toBe(true) end
    expect(q[#q][1] > 200).toBe(true)
  end)

  it("gives up when the car is past the old line or the old line is used up", function()
    local C = road({ { 0, 0 }, { 300, 0 } }, 5)
    local st = RL.plan(C, 0, { ds = 4, maxN = 20, shrink = 1.4 })
    expect(RL.replan(C, st, { x = 74, y = 0 })).toBe(nil)
    expect(RL.replan(C, st, { x = 150, y = 0 })).toBe(nil)
  end)
end)

describe("speed envelope", function()
  local OPTS = { aLat = 8, aBrake = 8, vMax = 60, vEnd = 60 }

  it("is the top speed on a straight", function()
    local line = plan(road({ { 0, 0 }, { 300, 0 } }, 5))
    RL.envelope(line, OPTS)
    for i = 1, line.n do expect(line.v[i]).toBeNear(60, 1e-6) end
  end)

  it("slows to what the tyres hold at the apex and brakes no harder than asked", function()
    local line = plan(road(CORNER, 5))
    RL.envelope(line, OPTS)
    local r, at = minRadius(line)
    expect(line.v[at]).toBeNear(math.sqrt(8 * r), 0.05)
    for i = 1, line.n - 1 do
      local ds = line.s[i + 1] - line.s[i]
      local decel = (line.v[i] ^ 2 - line.v[i + 1] ^ 2) / (2 * ds)
      expect(decel <= 8 + 1e-6).toBe(true)
      expect(line.v[i] ^ 2 * math.abs(line.k[i]) <= 8 + 1e-6).toBe(true)
    end
    -- well before the corner the car may still be fast; it must be slow by the time it turns in
    expect(line.v[1] > 30).toBe(true)
  end)

  it("brakes less while cornering (friction circle)", function()
    local line = plan(road(CORNER, 5))
    RL.envelope(line, OPTS)
    local _, at = minRadius(line)
    local i = at - 2
    local decel = (line.v[i] ^ 2 - line.v[i + 1] ^ 2) / (2 * (line.s[i + 1] - line.s[i]))
    expect(decel < 7).toBe(true)
  end)

  it("honours speed caps and the speed allowed at the end", function()
    local pts = {}
    for x = 0, 300, 10 do pts[#pts + 1] = { x = x, y = 0, z = 0, wl = 5, wr = 5, cap = x >= 200 and 10 or nil } end
    local line = RL.line(RL.plan(RL.corridor(pts), 0, { ds = 4, shrink = 1.4 }))
    RL.envelope(line, { aLat = 8, aBrake = 8, vMax = 60, vEnd = 5 })
    expect(line.v[line.n]).toBeNear(5, 1e-9)
    for i = 1, line.n do
      if line.x[i] >= 200 then expect(line.v[i] <= 10 + 1e-9).toBe(true) end
    end
    -- the cap holds from the corridor point before it (x = 190); 90 m before that: sqrt(10^2 + 2 * 8 * 90)
    local at
    for i = 1, line.n do if math.abs(line.x[i] - 100) < 1e-6 then at = i end end
    expect(line.v[at]).toBeNear(math.sqrt(100 + 1440), 0.6)
  end)

  it("slows for a crest and brakes earlier downhill", function()
    local function hill(zOf)
      local pts = {}
      for x = 0, 400, 5 do pts[#pts + 1] = { x = x, y = 0, z = zOf(x), wl = 5, wr = 5 } end
      local line = RL.line(RL.plan(RL.corridor(pts), 0, { ds = 4, maxN = 100, shrink = 1.4 }))
      RL.envelope(line, { aLat = 8, aBrake = 8, vMax = 60, vEnd = 10 })
      return line
    end
    -- a crest with a 100 m vertical radius at x = 200: v^2 / 100 <= 0.5 g  ->  about 22 m/s
    local crest = hill(function(x) return -((x - 200) ^ 2) / 200 end)
    local low = math.huge
    for i = 1, crest.n do
      if math.abs(crest.x[i] - 200) < 20 then low = math.min(low, crest.v[i]) end
    end
    expect(low > 19 and low < 24).toBe(true)
    local flat = hill(function() return 0 end)
    local down = hill(function(x) return -0.1 * x end)
    local up = hill(function(x) return 0.1 * x end)
    local i = flat.n - 10
    expect(down.v[i] < flat.v[i]).toBe(true)
    expect(up.v[i] > flat.v[i]).toBe(true)
  end)
end)

describe("projection", function()
  it("finds a car's place on the line and follows it with a hint", function()
    local line = plan(road({ { 0, 0 }, { 300, 0 } }, 5))
    local pr = RL.project(line, 42, 1.5)
    expect(pr.s).toBeNear(42, 1e-6)
    expect(pr.y).toBeNear(1.5, 1e-6)
    expect(pr.tx).toBeNear(1, 1e-9)
    local again = RL.project(line, 50, -1, pr.i)
    expect(again.s).toBeNear(50, 1e-6)
    expect(again.y).toBeNear(-1, 1e-6)
    expect(RL.project(line, 400, 0).past).toBe(true)
  end)

  it("interpolates speed and curvature along the line", function()
    local line = plan(road(CORNER, 5))
    RL.envelope(line, { aLat = 8, aBrake = 8, vMax = 60, vEnd = 20 })
    local mid = (line.s[10] + line.s[11]) / 2
    local at = RL.at(line, mid)
    expect(at.v).toBeNear((line.v[10] + line.v[11]) / 2, 1e-6)
    expect(at.k).toBeNear((line.k[10] + line.k[11]) / 2, 1e-9)
  end)
end)

describe("obstacles", function()
  local function straight()
    return RL.stations(road({ { 0, 0 }, { 300, 0 } }, 5), 0, 4, 70, { shrink = 1.4 })
  end
  local CAR = { v = 30, halfWidth = 1.0, front = 0 }

  it("passes a slower car on the side with more room", function()
    local st = straight()
    -- a car 60 m ahead, 1.5 m right of the centre, doing 15 m/s
    local what = RL.avoid(st, { s = 60, o = -1.5, u = 15, length = 4.6, width = 1.9 }, CAR)
    expect(what).toBe("pass")
    RL.fit(st, { o1 = 0, o2 = 0 })
    local line = RL.line(st)
    -- they meet about 60 / (30 - 15) = 4 s later, 120 m down the road: the line is clear of it there
    local at
    for i = 1, line.n do if math.abs(line.x[i] - 120) < 2.1 then at = i end end
    expect(line.y[at] >= -1.5 + 0.95 + 1.0 + 0.8 - 1e-6).toBe(true)
    expect(math.abs(line.y[2]) < 0.01).toBe(true)
  end)

  it("slots in behind a car it cannot pass", function()
    local st = RL.stations(road({ { 0, 0 }, { 300, 0 } }, 2.6), 0, 4, 70, { shrink = 1.4 })
    local what = RL.avoid(st, { s = 60, o = 0, u = 15, length = 4.6, width = 1.9 }, CAR)
    expect(what).toBe("follow")
    RL.fit(st, { o1 = 0, o2 = 0 })
    local line = RL.line(st)
    RL.envelope(line, { aLat = 8, aBrake = 8, vMax = 60, vEnd = 60 })
    expect(line.v[line.n]).toBeNear(15, 1e-9)
    expect(line.v[1] > 15).toBe(true)
    -- at its speed from 8 m behind it
    local at
    for i = 1, line.n do if line.x[i] >= 60 - 2.3 - 8 then at = i break end end
    expect(line.v[at]).toBeNear(15, 1e-9)
  end)

  it("stops short of an oncoming car that fills the road", function()
    local st = RL.stations(road({ { 0, 0 }, { 300, 0 } }, 2.6), 0, 4, 70, { shrink = 1.4 })
    expect(RL.avoid(st, { s = 200, o = 0, u = -20, length = 4.6, width = 1.9 }, CAR)).toBe("stop")
    expect(st.cap[st.n]).toBe(0)
  end)

  it("keeps following a car just ahead once it has matched its speed", function()
    local st = RL.stations(road({ { 0, 0 }, { 300, 0 } }, 2.6), 0, 4, 70, { shrink = 1.4 })
    -- 12 m ahead of the front bumper, same speed: not closing any more, but still in the way.
    local what = RL.avoid(st, { s = 14.3, o = 0, u = 15, length = 4.6, width = 1.9 },
      { v = 15, halfWidth = 1.0, front = 0 })
    expect(what).toBe("follow")
    expect(st.cap[st.n]).toBeNear(15, 1e-9)
  end)

  it("drops back when it is closer than the follow gap", function()
    local st = RL.stations(road({ { 0, 0 }, { 300, 0 } }, 2.6), 0, 4, 70, { shrink = 1.4 })
    -- 3 m behind it at its speed: 5 m inside the 8 m gap.
    RL.avoid(st, { s = 5.3, o = 0, u = 15, length = 4.6, width = 1.9 }, { v = 15, halfWidth = 1.0, front = 0 })
    expect(st.cap[1] < 14).toBe(true)
    expect(st.cap[1] > 10).toBe(true)
  end)

  it("ignores cars behind, pulling away or too far off in time", function()
    expect(RL.avoid(straight(), { s = -20, o = 0, u = 10 }, CAR)).toBe(nil)
    expect(RL.avoid(straight(), { s = 60, o = 0, u = 35 }, CAR)).toBe(nil)
    expect(RL.avoid(straight(), { s = 280, o = 0, u = 29 }, CAR)).toBe(nil)
  end)
end)

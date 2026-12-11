-- pog_lib/car_check: route search on a road graph, the full-throttle driver on a simple car model, verdicts.
local CC = require("pog_lib/car_check")
local load = require("modfile")
local R = load("lua/ge/extensions/pog/chase/roads.lua")

local function v(x, y, z) return { x = x, y = y, z = z or 0 } end

-- Graph helpers: map.getMap() shape, links stored on one side like the game does.
local function addRoad(nodes, prefix, pts, opts)
  opts = opts or {}
  for i, p in ipairs(pts) do
    local name = prefix .. i
    nodes[name] = nodes[name] or { pos = v(p.x, p.y, p.z), radius = opts.radius or 5, links = {} }
    if i > 1 then
      nodes[prefix .. (i - 1)].links[name] = { drivability = opts.drivability or 1, oneWay = opts.oneWay,
        inNode = opts.oneWay and (prefix .. (i - 1)) or nil }
    end
  end
end

local function straight(x0, y0, dx, dy, n, step)
  local pts = {}
  for i = 0, n - 1 do pts[#pts + 1] = v(x0 + dx * step * i, y0 + dy * step * i, 0) end
  return pts
end

local function arc(cx, cy, r, a0, a1, n)
  local pts = {}
  for i = 0, n - 1 do
    local a = a0 + (a1 - a0) * i / (n - 1)
    pts[#pts + 1] = v(cx + r * math.cos(a), cy + r * math.sin(a), 0)
  end
  return pts
end

local function indexOf(nodes)
  local index = R.newIndex()
  while not R.indexStep(index, nodes) do end
  return index
end

local function search(nodes, opts)
  local s = CC.newSearch(indexOf(nodes), opts)
  local steps = 0
  while not CC.searchStep(s) do steps = steps + 1 end
  return s.best, s, steps
end

describe("car check: route search", function()
  it("finds the long straight highway, not the short side streets", function()
    local nodes = {}
    addRoad(nodes, "hw", straight(0, 0, 1, 0, 121, 25))           -- 3000 m straight
    addRoad(nodes, "side", straight(1000, 0, 0, 1, 20, 25))      -- 475 m street off a junction
    nodes.side1 = nil
    addRoad(nodes, "side", { v(1000, 0, 0) })                   -- (keeps side1 for the link below)
    nodes.hw41.links.side2 = { drivability = 1 }
    local best = search(nodes, {})
    expect(best ~= nil).toBeTruthy()
    expect(best.length).toBeNear(3000, 1)
    expect(#best.points).toBe(121)
  end)

  it("cuts a road at ROUTE_MAX_M", function()
    local nodes = {}
    addRoad(nodes, "hw", straight(0, 0, 1, 0, 201, 25)) -- 5000 m
    local best = search(nodes, {})
    expect(best.length >= CC.ROUTE_MAX_M).toBeTruthy()
    expect(best.length < CC.ROUTE_MAX_M + 30).toBeTruthy()
  end)

  it("ends a route at a curve tighter than the radius asked for", function()
    local nodes = {}
    local pts = straight(0, 0, 1, 0, 41, 25)                     -- 1000 m straight, then a 300 m radius bend
    for _, p in ipairs(arc(1000, 300, 300, -math.pi / 2, 0, 20)) do pts[#pts + 1] = p end
    table.remove(pts, 42) -- the arc's first point is the straight's last
    addRoad(nodes, "r", pts)
    local strict = search(nodes, { minRadius = CC.MIN_RADIUS_STRICT_M })
    expect(strict.length).toBeNear(1000, 60)
    local loose = search(nodes, { minRadius = 250 })
    expect(loose.length > 1300).toBeTruthy()
    expect(loose.minRadius).toBeNear(300, 40)
  end)

  it("follows one-way roads only their way and skips dirt tracks and narrow lanes", function()
    local nodes = {}
    addRoad(nodes, "ow", straight(0, 0, 1, 0, 41, 25), { oneWay = true })
    addRoad(nodes, "dirt", straight(0, 500, 1, 0, 81, 25), { drivability = 0.25 })
    addRoad(nodes, "lane", straight(0, 900, 1, 0, 81, 25), { radius = 1.5 })
    local best = search(nodes, {})
    expect(best.length).toBeNear(1000, 1)
    expect(best.points[1].x < best.points[#best.points].x).toBeTruthy() -- in the one-way direction
  end)

  it("stops at a steep grade", function()
    local nodes = {}
    local pts = straight(0, 0, 1, 0, 61, 25)
    for i = 31, 61 do pts[i].z = (i - 30) * 25 * 0.12 end -- 12 % climb from node 30 (725 m) on
    addRoad(nodes, "g", pts)
    local best = search(nodes, {})
    expect(best.length).toBeNear(725, 1)
  end)

  it("works in steps", function()
    local nodes = {}
    for k = 1, 30 do addRoad(nodes, "s" .. k .. "_", straight(0, k * 100, 1, 0, 5, 25)) end
    local _, s, steps = search(nodes, {})
    expect(steps >= 1).toBeTruthy()
    expect(s.traced > CC.STARTS_PER_STEP).toBeTruthy()
  end)
end)

-- A simple car: bicycle model, throttle pulls with aMax * (1 - v / vTop), brakes at 9 m/s^2.
-- inputForLeft: the raw steering input that turns this car left.
local function newCar(opts)
  return { x = opts.x or 0, y = opts.y or 0, h = opts.h or 0, v = 0, aMax = opts.aMax or 8, vTop = opts.vTop or 70,
    inputForLeft = opts.inputForLeft or -1, wheelbase = 2.8 }
end

local function stepCar(car, out, dt)
  local left = out.steer * car.inputForLeft
  local delta = left * CC.MAX_WHEEL_ANGLE
  car.h = car.h + car.v * math.tan(delta) / car.wheelbase * dt
  local a = out.throttle * car.aMax * (1 - car.v / car.vTop) - out.brake * 9 - (out.parkingbrake > 0 and 9 or 0)
  car.v = math.max(0, car.v + a * dt)
  car.x, car.y = car.x + math.cos(car.h) * car.v * dt, car.y + math.sin(car.h) * car.v * dt
end

local function pose(car)
  return { pos = v(car.x, car.y, 0), dir = v(math.cos(car.h), math.sin(car.h), 0), speed = car.v }
end

local function drive(d, car, maxS)
  local dt, t, maxLat, maxV, fullFrames, frames = 1 / 60, 0, 0, 0, 0, 0
  while t < (maxS or 200) do
    local out = CC.drive(d, pose(car), dt)
    stepCar(car, out, dt)
    maxLat, maxV = math.max(maxLat, math.abs(out.lat)), math.max(maxV, car.v)
    frames = frames + 1
    if out.full then fullFrames = fullFrames + 1 end
    if out.state == "done" then
      return { t = t, maxLat = maxLat, maxV = maxV, full = fullFrames / frames, out = out }
    end
    t = t + dt
  end
  return { t = t, maxLat = maxLat, maxV = maxV, timedOut = true }
end

describe("car check: driver", function()
  local route = CC.flatten(straight(0, 0, 1, 0, 121, 25)) -- 3000 m

  it("drives a straight flat out and stops before the end", function()
    local d = CC.newDriver(route)
    local car = newCar({})
    local r = drive(d, car)
    expect(r.timedOut).toBeNil()
    expect(r.maxLat < 0.5).toBeTruthy()
    expect(r.full > 0.7).toBeTruthy()
    expect(car.x < 3000 - 20).toBeTruthy()
    expect(car.x > 3000 - CC.STOP_MARGIN_M - 120).toBeTruthy()
    expect(d.stopReason).toBe("routeEnd")
  end)

  it("starts off the line and gets back onto it", function()
    local d = CC.newDriver(route)
    local car = newCar({ y = 2.5, h = math.rad(8) })
    local r = drive(d, car)
    expect(r.timedOut).toBeNil()
    expect(math.abs(car.y) < 0.5).toBeTruthy()
  end)

  it("finds out that this car steers the other way, flips once and stays on the road", function()
    local d = CC.newDriver(route)
    local car = newCar({ y = 1.5, inputForLeft = 1 })
    local r = drive(d, car)
    expect(d.flipped).toBe(true)
    expect(d.sign).toBe(1)
    expect(r.maxLat < CC.MAX_LATERAL_M).toBeTruthy()
    expect(d.stopReason).toBe("routeEnd")
  end)

  it("lifts for a bend it cannot take flat out", function()
    local pts = straight(0, 0, 1, 0, 41, 25)
    for _, p in ipairs(arc(1000, 400, 400, -math.pi / 2, 0, 30)) do pts[#pts + 1] = p end
    table.remove(pts, 42)
    for _, p in ipairs(straight(1400, 425, 0, 1, 40, 25)) do pts[#pts + 1] = p end
    local d = CC.newDriver(CC.flatten(pts))
    local car = newCar({ aMax = 9, vTop = 80 })
    local r = drive(d, car)
    expect(r.timedOut).toBeNil()
    expect(r.maxLat < 2.5).toBeTruthy()
    expect(d.stopReason).toBe("routeEnd")
  end)

  it("gives up and stops when it ends up far off the route", function()
    local d = CC.newDriver(route)
    local car = newCar({ y = CC.MAX_LATERAL_M + 2 })
    drive(d, car, 20)
    expect(d.stopReason).toBe("offRoute")
  end)

  it("brakes to a stop when asked", function()
    local d = CC.newDriver(route)
    local car = newCar({})
    for _ = 1, 300 do stepCar(car, CC.drive(d, pose(car), 1 / 60), 1 / 60) end
    expect(car.v > 10).toBeTruthy()
    CC.stop(d, "asked")
    local r = drive(d, car, 30)
    expect(r.out.state).toBe("done")
    expect(d.stopReason).toBe("asked")
  end)

  it("refuses a route that is not a list of points", function()
    expect(CC.newDriver({ 1, 2 })).toBeNil()
    expect(CC.newDriver({ 1, 2, 0, 0 / 0, 1, 0 })).toBeNil()
  end)
end)

describe("car check: verdicts", function()
  local function samples(aMax, vTop, seconds, fullUntil)
    local out, vel, t = {}, 0, 0
    while t <= seconds do
      local full = t <= (fullUntil or seconds)
      vel = vel + (full and aMax * (1 - vel / vTop) or -2) * 0.05
      out[#out + 1] = { t = t, v = vel, full = full }
      t = t + 0.05
    end
    return out
  end

  it("calls a top speed reached once the speed stops rising at full throttle", function()
    local s = samples(8, 60, 60)
    local top = CC.topSpeed(s)
    expect(top.reached).toBe(true)
    expect(top.mps).toBeNear(60, 1)
    expect(CC.plateaued(s)).toBe(true)
  end)

  it("calls it a lower bound while the speed still rises", function()
    local s = samples(8, 90, 15)
    local top = CC.topSpeed(s)
    expect(top.reached).toBe(false)
    expect(top.limitedBy).toBe("distance")
    expect(top.gain > CC.PLATEAU_ACCEL).toBeTruthy()
    expect(CC.plateaued(s)).toBe(false)
  end)

  it("does not call a slow crawl a top speed", function()
    local s = samples(1, 10, 60)
    expect(CC.topSpeed(s).reached).toBe(false)
  end)

  it("checks the tier order: 0-60 and top speed, ties allowed", function()
    local cars = {
      { label = "patrol A", tier = "patrol", tierRank = 1, zeroTo60 = 6.0, topMps = 60, topReached = true },
      { label = "patrol B", tier = "patrol", tierRank = 1, zeroTo60 = 5.8, topMps = 62, topReached = true },
      { label = "fast", tier = "fast", tierRank = 2, zeroTo60 = 5.0, topMps = 70, topReached = true },
      { label = "pursuit", tier = "pursuit", tierRank = 3, zeroTo60 = 4.98, topMps = 78, topReached = false },
    }
    local o = CC.tierOrder(cars)
    expect(o.ok).toBe(true)
    expect(o.by60[1]).toBe("pursuit")
    expect(o.byTop[1]).toBe("pursuit")
  end)

  it("names every car of a faster tier that a slower tier beats", function()
    local cars = {
      { label = "patrol", tier = "patrol", tierRank = 1, zeroTo60 = 5.0, topMps = 70, topReached = true },
      { label = "pursuit", tier = "pursuit", tierRank = 3, zeroTo60 = 5.5, topMps = 65, topReached = true },
    }
    local o = CC.tierOrder(cars)
    expect(o.ok).toBe(false)
    expect(#o.violations).toBe(2)
    expect(o.violations[1]).toContain("0-60: pursuit (pursuit) 5.50 s is slower than patrol (patrol) 5.00 s")
    expect(o.violations[2]).toContain("top speed")
  end)

  it("only calls a slower top speed unsure when that car was still accelerating", function()
    local cars = {
      { label = "patrol", tier = "patrol", tierRank = 1, zeroTo60 = 6, topMps = 70, topReached = true },
      { label = "pursuit", tier = "pursuit", tierRank = 3, zeroTo60 = 5, topMps = 65, topReached = false },
    }
    local o = CC.tierOrder(cars)
    expect(o.ok).toBe(true)
    expect(#o.unsure).toBe(1)
    expect(o.unsure[1]).toContain("still rising")
  end)
end)

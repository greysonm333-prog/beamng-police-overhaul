-- pog_chase_corridor.uTurn: a unit whose way starts behind it turns round in the road on its race driver, in
-- one sweep where the road is wide enough, instead of the game's AI backing up for a three-point turn.
-- (Greyson 2026-12-11: "U-turns take too long", cops back up even where the road is wide.)
local R = require("modfile")("lua/ge/extensions/pog/chase/roads.lua")
local C = require("modfile")("lua/ge/extensions/pog/chase/corridor.lua")
local RL = require("pog_lib/raceline")
local RD = require("pog_lib/race_driver")
local Sim = require("sim_car")
local Drive = require("sim_drive")

-- A straight east-west road a (0, 0) - b (100, 0) - c (200, 0) with half-width `radius`.
local function road(radius, oneWay)
  local nodes = {
    a = { pos = { x = 0, y = 0, z = 0 }, radius = radius, links = { b = { drivability = 1 } } },
    b = { pos = { x = 100, y = 0, z = 0 }, radius = radius,
      links = { a = { drivability = 1 }, c = { drivability = 1 } } },
    c = { pos = { x = 200, y = 0, z = 0 }, radius = radius, links = { b = { drivability = 1 } } },
  }
  if oneWay then
    nodes.a.links.b.oneWay, nodes.a.links.b.inNode = true, "a"
    nodes.b.links.a.oneWay, nodes.b.links.a.inNode = true, "a"
  end
  local idx = R.newIndex()
  while not R.indexStep(idx, nodes) do end
  return idx
end

local function unit(x, y, heading, speed)
  return { pos = { x = x, y = y, z = 0 }, dir = { x = math.cos(heading), y = math.sin(heading) }, speed = speed,
    n1 = "a", n2 = "b" }
end

local function points(flat)
  local out = {}
  for i = 1, #flat, 6 do
    out[#out + 1] = { x = flat[i], y = flat[i + 1], z = flat[i + 2], wl = flat[i + 3], wr = flat[i + 4],
      cap = flat[i + 5] }
  end
  return out
end

-- Drive the corridor with the race driver on a simulated car; returns the run's log, the widest |y| any side
-- of the car reached and the time at which the car pointed back west.
local function drive(flat, car)
  local C2 = RL.corridor(points(flat))
  C2.half, C2.length = 99, C2.arc[C2.n] -- (the road's own edge is checked below, not the corridor's)
  local d = RD.new()
  RD.command(d, { aggression = 0.75 })
  local widest, backAt = 0, nil
  local log = Drive.run({ track = C2, car = car, driver = d, seconds = 20, grip = 0.9, vEnd = 6,
    each = function(sample, c)
      widest = math.max(widest, math.abs(c.y) + c.width / 2)
      if not backAt and math.cos(c.heading) < -0.9 then backAt = sample.t end
    end })
  return log, widest, backAt
end

describe("U-turn in the road", function()
  it("turns left in one sweep on a wide road, inside its edges, ending on the far side heading back", function()
    local flat, meta = C.uTurn(road(8), unit(50, -4, 0, 8))
    expect(flat ~= nil).toBe(true)
    expect(meta.kind).toBe("uTurn")
    expect(meta.back.x).toBeNear(-1, 1e-9)
    local pts = points(flat)
    expect(pts[1].x).toBeNear(50, 0.5)
    expect(pts[1].y).toBeNear(-4, 0.5)
    local last, before = pts[#pts], pts[#pts - 1]
    expect(last.x < before.x).toBe(true)  -- heading west at the end
    expect(last.y > 0).toBe(true)         -- on the north side: it turned left
    for _, p in ipairs(pts) do
      -- the car's centre stays far enough inside the road's edge (plus the kerb) for its side and margin
      expect(math.abs(p.y) <= 8 + C.U_TURN_EDGE_M - C.U_TURN_BODY_M + 1e-6).toBe(true)
    end
    expect(meta.radius >= C.U_TURN_MIN_R).toBe(true)
  end)

  it("first moves over to the right-hand edge when it starts on the left of the road", function()
    local flat = C.uTurn(road(8), unit(50, 3, 0, 5))
    local pts = points(flat)
    local minY = math.huge
    for _, p in ipairs(pts) do minY = math.min(minY, p.y) end
    expect(minY < -5).toBe(true)
  end)

  it("is driven by the race driver: round in one go, inside the road, in a few seconds", function()
    local u = unit(50, -4, 0, 8)
    local flat = C.uTurn(road(8), u)
    local log, widest, backAt = drive(flat, Sim.new({ x = 50, y = -4, heading = 0, speed = 8 }))
    expect(backAt ~= nil).toBe(true)
    expect(backAt < 7).toBe(true)
    expect(widest <= 8 + C.U_TURN_EDGE_M + 0.1).toBe(true)
    local slowest = math.huge
    for _, sm in ipairs(log.samples) do
      if sm.t > 0.5 and (not backAt or sm.t < backAt) then slowest = math.min(slowest, sm.v) end
    end
    expect(slowest > 2).toBe(true) -- no stop to back up
  end)

  it("does the same from a standstill", function()
    local flat = C.uTurn(road(7.5), unit(50, -4.5, 0, 0))
    local _, widest, backAt = drive(flat, Sim.new({ x = 50, y = -4.5, heading = 0, speed = 0 }))
    expect(backAt ~= nil and backAt < 9).toBe(true)
    expect(widest <= 7.5 + C.U_TURN_EDGE_M + 0.1).toBe(true)
  end)

  it("says narrow on a two-lane road, and gives the road for a three-point turn there", function()
    local flat, why = C.uTurn(road(4.5), unit(50, -2, 0, 8))
    expect(flat).toBeNil()
    expect(why).toBe("narrow")
    local k = C.kTurnRoad(road(4.5), unit(50, -2, math.pi, 8))
    expect(k.ax).toBe(0)
    expect(k.ex).toBeNear(-1, 1e-9) -- the way the unit points along the road
    expect(k.halfWidth).toBeNear(4.5 + C.U_TURN_EDGE_M, 1e-9)
    expect(select(2, C.kTurnRoad(road(4.5), unit(50, -2, 0, C.U_TURN_MAX_SPEED + 1)))).toBe("fast")
    expect(select(2, C.kTurnRoad(road(4.5), unit(50, -2, math.rad(60), 5)))).toBe("angle")
  end)

  it("turns round on a one-way road too (police in a pursuit, Greyson 2026-12-11)", function()
    local flat = C.uTurn(road(8, true), unit(50, -4, 0, 8))
    expect(flat ~= nil).toBe(true)
  end)

  it("does not start one at speed", function()
    local flat, why = C.uTurn(road(8), unit(50, -4, 0, C.U_TURN_MAX_SPEED + 1))
    expect(flat).toBeNil()
    expect(why).toBe("fast")
  end)

  it("does not start one across the road (the unit is not driving along it)", function()
    local flat, why = C.uTurn(road(8), unit(50, -4, math.rad(60), 5))
    expect(flat).toBeNil()
    expect(why).toBe("angle")
  end)
end)

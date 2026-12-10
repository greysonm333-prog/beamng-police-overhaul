-- pog_lib/firing_squad: where each round of the "firing squad" weapons test comes from and goes to
-- (Greyson 2026-12-10: tons of rounds at your car, from front / side / back, random spread).
local FS = require("pog_lib/firing_squad")
local B = require("pog_lib/ballistics")

-- a car 4.6 m long, 1.9 m wide, 1.5 m high at the origin, facing +y
local CAR = {
  center = { x = 0, y = 0, z = 0.75 }, fwd = { x = 0, y = 1, z = 0 },
  axes = { { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 } },
  half = { 0.95, 2.3, 0.75 },
}

local function opts(extra)
  local o = { side = "left", rounds = 20, shooters = 5, distanceM = 15 }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end

local function shots(o, seed)
  local rand = B.rng(seed or 3)
  local volley = FS.volley(o, rand)
  local out = {}
  for i = 1, o.rounds do out[i] = FS.shot(i, o, volley, CAR, rand) end
  return out
end

describe("firing squad", function()
  it("fires from the chosen side at the chosen distance from the car's skin", function()
    local cases = {
      left = function(p) return -p.x end, right = function(p) return p.x end,
      front = function(p) return p.y end, back = function(p) return -p.y end,
    }
    local skin = { left = 0.95, right = 0.95, front = 2.3, back = 2.3 }
    for side, out in pairs(cases) do
      for _, s in ipairs(shots(opts({ side = side }))) do
        expect(out(s.origin) - skin[side]).toBeNear(15, 1e-6)
      end
    end
  end)

  it("stands the shooters in a line across that side, rounds taking turns", function()
    local seen = {}
    local list = shots(opts({ side = "left", shooters = 4, rounds = 8 }))
    for _, s in ipairs(list) do seen[string.format("%.2f", s.origin.y)] = true end
    local n = 0
    for _ in pairs(seen) do n = n + 1 end
    expect(n).toBe(4)
    expect(list[1].origin.y).toBeNear(list[5].origin.y, 1e-9)
    local span = 0
    for _, s in ipairs(list) do span = math.max(span, math.abs(s.origin.y)) end
    expect(span).toBeNear(1.5 * FS.SPACING_M, 1e-9)
  end)

  it("surrounds the car when the side is 'around'", function()
    local quadrants = {}
    for _, s in ipairs(shots(opts({ side = "around", shooters = 8, rounds = 8 }))) do
      quadrants[(s.origin.x > 0 and "r" or "l") .. (s.origin.y > 0 and "f" or "b")] = true
    end
    expect(quadrants.rf and quadrants.rb and quadrants.lf and quadrants.lb).toBeTruthy()
  end)

  it("aims at random points over the car's body, not one spot", function()
    local list = shots(opts({ side = "left", rounds = 40 }))
    local minY, maxY, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
    for _, s in ipairs(list) do
      expect(math.abs(s.aim.y) <= 2.3).toBeTruthy()
      expect(math.abs(s.aim.z - 0.75) <= 0.75).toBeTruthy()
      minY, maxY = math.min(minY, s.aim.y), math.max(maxY, s.aim.y)
      minZ, maxZ = math.min(minZ, s.aim.z), math.max(maxZ, s.aim.z)
    end
    expect(maxY - minY > 2.5).toBeTruthy()
    expect(maxZ - minZ > 0.5).toBeTruthy()
  end)

  it("follows a car that turned", function()
    local turned = { center = { x = 10, y = 5, z = 0.75 }, fwd = { x = 1, y = 0, z = 0 },
      axes = { { x = 0, y = -1, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 1 } }, half = CAR.half }
    local o = opts({ side = "front", shooters = 1 })
    local s = FS.shot(1, o, FS.volley(o, B.rng(1)), turned, B.rng(1))
    expect(s.origin.x).toBeNear(10 + 2.3 + 15, 1e-6)
    expect(s.origin.y).toBeNear(5, 1e-6)
  end)

  it("spaces rounds by the rate (rounds per minute for the whole squad)", function()
    expect(FS.gap(600)).toBeNear(0.1, 1e-9)
    expect(FS.gap(0, 750)).toBeNear(0.08, 1e-9) -- 0 = the gun's own rate
    expect(FS.gap(100000)).toBeNear(60 / FS.MAX_RPM, 1e-9)
  end)

  it("knows its sides", function()
    expect(#FS.SIDES).toBe(5)
    expect(FS.SIDES[1]).toBe("left")
  end)
end)

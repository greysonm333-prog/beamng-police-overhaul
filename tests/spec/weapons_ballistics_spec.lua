local load = require("modfile")
local B = load("lua/common/pog_lib/ballistics.lua")
local D = load("lua/common/pog_lib/ballistics_data.lua")

local function v(x, y, z) return { x = x, y = y, z = z } end

-- Deterministic [0,1) sequence (LCG) so spread statistics are repeatable.
local function lcg(seed)
  local s = seed
  return function()
    s = (1103515245 * s + 12345) % 2147483648
    return s / 2147483648
  end
end

-- RK4 reference for the same drag + gravity model.
local function rk4(pos, vel, k, dt, steps)
  local function acc(vx, vy, vz)
    local sp = math.sqrt(vx * vx + vy * vy + vz * vz)
    return -k * sp * vx, -k * sp * vy, -k * sp * vz - B.GRAVITY
  end
  local px, py, pz, vx, vy, vz = pos.x, pos.y, pos.z, vel.x, vel.y, vel.z
  local h = dt / steps
  for _ = 1, steps do
    local a1x, a1y, a1z = acc(vx, vy, vz)
    local v2x, v2y, v2z = vx + a1x * h / 2, vy + a1y * h / 2, vz + a1z * h / 2
    local a2x, a2y, a2z = acc(v2x, v2y, v2z)
    local v3x, v3y, v3z = vx + a2x * h / 2, vy + a2y * h / 2, vz + a2z * h / 2
    local a3x, a3y, a3z = acc(v3x, v3y, v3z)
    local v4x, v4y, v4z = vx + a3x * h, vy + a3y * h, vz + a3z * h
    local a4x, a4y, a4z = acc(v4x, v4y, v4z)
    px = px + h * (vx + 2 * v2x + 2 * v3x + v4x) / 6
    py = py + h * (vy + 2 * v2y + 2 * v3y + v4y) / 6
    pz = pz + h * (vz + 2 * v2z + 2 * v3z + v4z) / 6
    vx = vx + h * (a1x + 2 * a2x + 2 * a3x + a4x) / 6
    vy = vy + h * (a1y + 2 * a2y + 2 * a3y + a4y) / 6
    vz = vz + h * (a1z + 2 * a2z + 2 * a3z + a4z) / 6
  end
  return v(px, py, pz), v(vx, vy, vz)
end

local function round(id) return D.weapon(id) end

describe("ballistics flight", function()
  it("falls like a stone without drag", function()
    local p, vel = B.step(v(0, 0, 100), v(0, 0, 0), 0, 1)
    expect(p.z).toBeNear(100 - 0.5 * B.GRAVITY, 0.05)
    expect(vel.z).toBeNear(-B.GRAVITY, 1e-6)
  end)

  it("matches an RK4 reference within 1 cm over 300 m for a 9 mm round", function()
    local r = round("pistol")
    local k = B.dragK(r)
    local t = 300 / r.speed * 1.3
    local p1 = v(0, 0, 0)
    local v1 = v(r.speed, 0, 0)
    local frames = math.floor(t * 60)
    for _ = 1, frames do
      p1, v1 = B.step(p1, v1, k, 1 / 60)
    end
    local p2 = rk4(v(0, 0, 0), v(r.speed, 0, 0), k, frames / 60, 4000)
    expect(B.len(B.sub(p1, p2)) < 0.01).toBeTruthy()
  end)

  it("gives plausible 100 m figures for the default rounds", function()
    -- 9 mm keeps ~85-95 % of its speed over 100 m; 5.56 keeps ~80-92 %.
    local cases = { { "pistol", 0.82, 0.96 }, { "rifle", 0.78, 0.93 } }
    for _, c in ipairs(cases) do
      local r = round(c[1])
      local k = B.dragK(r)
      local p, vel = v(0, 0, 0), v(r.speed, 0, 0)
      while p.x < 100 do p, vel = B.step(p, vel, k, 1 / 240) end
      local keep = B.len(vel) / r.speed
      expect(keep > c[2] and keep < c[3]).toBeTruthy()
    end
  end)

  it("computes the drag constant from mass, area and cd", function()
    local k = B.dragK({ mass = 0.01, diameter = 0.01, cd = 0.3 })
    expect(k).toBeNear(1.225 * 0.3 * math.pi * 0.005 ^ 2 / 0.02, 1e-9)
  end)
end)

describe("ballistics geometry", function()
  local box = { center = v(0, 0, 0), axes = { v(1, 0, 0), v(0, 1, 0), v(0, 0, 1) }, half = { 2, 1, 0.5 } }

  it("finds entry and exit of an axis-aligned box", function()
    local t0, t1 = B.rayBox(v(-10, 0, 0), v(1, 0, 0), 20, box)
    expect(t0).toBeNear(8, 1e-9)
    expect(t1).toBeNear(12, 1e-9)
  end)

  it("misses a box beside the ray and one beyond its length", function()
    expect(B.rayBox(v(-10, 3, 0), v(1, 0, 0), 20, box)).toBeNil()
    expect(B.rayBox(v(-10, 0, 0), v(1, 0, 0), 5, box)).toBeNil()
  end)

  it("handles a rotated box and the margin", function()
    local s = math.sqrt(0.5)
    local rot = { center = v(5, 0, 0), axes = { v(s, s, 0), v(-s, s, 0), v(0, 0, 1) }, half = { 1, 1, 1 } }
    local t0 = B.rayBox(v(0, 0, 0), v(1, 0, 0), 20, rot)
    expect(t0).toBeNear(5 - math.sqrt(2), 1e-9)
    expect(B.rayBox(v(0, 1.5, 0), v(1, 0, 0), 20, rot)).toBeNil()
    expect(B.rayBox(v(0, 1.5, 0), v(1, 0, 0), 20, rot, 0.2)).toBeTruthy()
  end)

  it("starts inside the box at t = 0", function()
    local t0, t1 = B.rayBox(v(0, 0, 0), v(0, 1, 0), 20, box)
    expect(t0).toBe(0)
    expect(t1).toBeNear(1, 1e-9)
  end)

  it("intersects triangles from both sides with barycentrics", function()
    local a, b, c = v(0, -1, -1), v(0, 1, -1), v(0, 0, 1)
    local t, u, w = B.rayTriangle(v(-5, 0, 0), v(1, 0, 0), a, b, c)
    expect(t).toBeNear(5, 1e-9)
    expect(u >= 0 and w >= 0 and u + w <= 1).toBeTruthy()
    expect(B.rayTriangle(v(5, 0, 0), v(-1, 0, 0), a, b, c)).toBeNear(5, 1e-9)
    expect(B.rayTriangle(v(-5, 3, 0), v(1, 0, 0), a, b, c)).toBeNil()
    expect(B.rayTriangle(v(-5, 0, 0), v(1, 0, 0), a, b, c, 4)).toBeNil()
    expect(B.rayTriangle(v(-5, 0, 0), v(0, 1, 0), a, b, c)).toBeNil()
  end)

  it("reflects and finds sphere entries", function()
    local r = B.reflect(v(1, 0, -1), v(0, 0, 1))
    expect(r.z).toBeNear(1, 1e-12)
    expect(B.segmentSphere(v(-5, 0, 0), v(5, 0, 0), v(0, 0, 0), 1)).toBeNear(0.4, 1e-9)
    expect(B.segmentSphere(v(-5, 2, 0), v(5, 2, 0), v(0, 0, 0), 1)).toBeNil()
    expect(B.segmentSphere(v(0, 0, 0), v(5, 0, 0), v(0, 0, 0), 1)).toBe(0)
  end)
end)

describe("ballistics aiming", function()
  it("keeps the requested angular spread (1 sigma) on average", function()
    local rand = lcg(7)
    local dir = v(0, 1, 0)
    local sum2, n = 0, 4000
    for _ = 1, n do
      local d = B.spread(dir, 1.0, rand)
      expect(math.abs(B.len(d) - 1) < 1e-9).toBeTruthy()
      local ang = math.acos(math.min(1, B.dot(d, dir))) * 180 / math.pi
      sum2 = sum2 + ang * ang
    end
    -- radial error of a 2-D gaussian: E[r^2] = 2 sigma^2
    expect(math.sqrt(sum2 / n / 2)).toBeNear(1.0, 0.06)
  end)

  it("returns the aim direction when spread is zero and stays within the jitter cone", function()
    local d = B.spread(v(0, 0, 1), 0, lcg(1))
    expect(d.z).toBe(1)
    local rand = lcg(3)
    for _ = 1, 200 do
      local j = B.jitter(v(1, 0, 0), 5, rand)
      expect(math.acos(math.min(1, j.x)) * 180 / math.pi <= 5 + 1e-9).toBeTruthy()
    end
  end)
end)

describe("ballistics impacts (calibration)", function()
  local steel, glass = D.material("steel"), D.material("glass")

  local function through(r, speed, materials, grazing)
    local s = speed
    for _, m in ipairs(materials) do
      local res = B.impact(r, s, grazing or 90, D.material(m), { noRicochet = true })
      if res.kind ~= "penetrate" then return 0 end
      s = res.speedOut
    end
    return s
  end

  it("sends a 9 mm round through both skins of a door, slowed", function()
    local r = round("pistol")
    local out = through(r, r.speed, { "steel", "steel" })
    expect(out > 150 and out < r.speed * 0.9).toBeTruthy()
  end)

  it("lets 00 buckshot pellets only just get through a door", function()
    local r = round("shotgun")
    local out = through(r, r.speed, { "steel", "steel" })
    expect(out > 0 and out < 200).toBeTruthy()
  end)

  it("stops pistol and rifle rounds in an engine block, not a .50", function()
    expect(through(round("pistol"), 360, { "engine" })).toBe(0)
    expect(through(round("rifle"), 930, { "engine" })).toBe(0)
    expect(through(round("heavy"), 890, { "engine" }) > 0).toBeTruthy()
  end)

  it("glances off steel at a shallow angle and keeps part of its speed", function()
    local r = round("pistol")
    local res = B.impact(r, 360, 5, steel, {})
    expect(res.kind).toBe("ricochet")
    expect(res.speedOut).toBeNear(360 * steel.ricochetKeep, 1e-9)
    expect(res.absorbed > 0).toBeTruthy()
  end)

  it("costs more to go through at an angle than straight in", function()
    local straight = B.resistance(glass, 0.009, 90)
    local oblique = B.resistance(glass, 0.009, 30)
    expect(oblique).toBeNear(straight * 2, 1e-6)
    expect(B.resistance(glass, 0.009, 1)).toBeNear(straight / B.MIN_GRAZING_SIN, 1e-6)
  end)

  it("never ricochets off a stopping material above its angle and stops there", function()
    local res = B.impact(round("rifle"), 930, 60, D.material("concrete"), {})
    expect(res.kind).toBe("stop")
    expect(res.speedOut).toBe(0)
  end)

  it("hands over momentum m * dv", function()
    expect(B.impulse(0.008, 360, 200)).toBeNear(0.008 * 160, 1e-12)
    expect(B.impulse(0.008, 360, nil)).toBeNear(0.008 * 360, 1e-12)
  end)
end)

describe("ballistics data", function()
  it("merges every weapon with its round", function()
    for _, id in ipairs(D.WEAPON_ORDER) do
      local w = D.weapon(id)
      expect(w).toBeTruthy()
      expect(w.mass > 0 and w.diameter > 0 and w.speed > 0 and w.rpm > 0).toBeTruthy()
      expect(w.pellets >= 1).toBeTruthy()
    end
    expect(D.weapon("nope")).toBeNil()
    expect(D.material("nope")).toBe(D.MATERIALS.steel)
  end)
end)

describe("ballistics encode and rng", function()
  it("round-trips nested values as a Lua literal", function()
    local value = { 1, 2.5, "a\"b", true, { x = 0.123456789, y = -3 }, key = "v", [10] = 7, ["not ok"] = 1 }
    local back = loadstring("return " .. B.encode(value))()
    expect(back[2]).toBe(2.5)
    expect(back[3]).toBe("a\"b")
    expect(back[5].x).toBeNear(0.123456789, 1e-9)
    expect(back.key).toBe("v")
    expect(back[10]).toBe(7)
    expect(back["not ok"]).toBe(1)
    expect(B.encode(0 / 0)).toBe("0")
  end)

  it("repeats a sequence from the same seed", function()
    local a, b = B.rng(42), B.rng(42)
    for _ = 1, 10 do
      local x = a()
      expect(x).toBe(b())
      expect(x >= 0 and x < 1).toBeTruthy()
    end
  end)

  it("measures the closest distance from a point to a segment", function()
    local d, t = B.segmentPointDistance({ x = 0, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }, { x = 4, y = 3, z = 0 })
    expect(d).toBeNear(3, 1e-9)
    expect(t).toBeNear(0.4, 1e-9)
    d, t = B.segmentPointDistance({ x = 0, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }, { x = -3, y = 4, z = 0 })
    expect(d).toBeNear(5, 1e-9)
    expect(t).toBe(0)
  end)

  it("lets sound fall off with distance and go silent far away", function()
    expect(B.falloff(2, 6, 150)).toBe(1)
    expect(B.falloff(12, 6, 150)).toBeNear(0.5, 1e-9)
    expect(B.falloff(200, 6, 150)).toBe(0)
  end)

  it("opens the spread with rapid fire and recovers after a pause", function()
    local bloom = { perShot = 0.1, maxFactor = 5, recoverS = 0.3 }
    local spread, heat = B.bloomShot(0.12, 0, 0, bloom)
    expect(spread).toBeNear(0.12, 1e-9) -- first shot is accurate
    for _ = 1, 9 do spread, heat = B.bloomShot(0.12, heat, 0.08, bloom) end
    expect(spread > 0.25).toBeTruthy()
    expect(spread <= 0.12 * 6 + 1e-9).toBeTruthy()
    local after = B.bloomShot(0.12, heat, 2.0, bloom)
    expect(after).toBeNear(0.12, 0.001)
    expect(B.bloomShot(0.3, 0.9, 0, nil)).toBe(0.3)
  end)
end)

describe("weapon pools", function()
  it("lists every weapon once, police first, and every pool weapon is complete", function()
    local seen = {}
    for _, id in ipairs(D.WEAPON_ORDER) do
      expect(seen[id]).toBe(nil)
      seen[id] = true
      local w = D.weapon(id)
      expect(w).toBeTruthy()
      expect(D.BLOOM[id]).toBeTruthy()
      expect(D.HANDLING[id]).toBeTruthy()
      expect(D.HANDLING[id].magazine).toBe(D.WEAPONS[id].magazine)
      expect(D.SHOT_PITCH[id]).toBeTruthy()
      expect(type(D.WEAPONS[id].sound)).toBe("string")
    end
    for id in pairs(D.WEAPONS) do expect(seen[id]).toBe(true) end
    expect(D.WEAPON_ORDER[1]).toBe(D.POOLS.police[1])
  end)

  it("gives the street guns their own rounds and a wide sawed-off pattern", function()
    expect(D.weapon("ak").round).toBe("762x39")
    expect(D.weapon("revolver").round).toBe("38spl")
    expect(D.weapon("sawedoff").pellets).toBe(9)
    expect(D.weapon("sawedoff").pelletSpreadDeg > D.weapon("shotgun").pelletSpreadDeg).toBeTruthy()
    expect(D.weapon("glockauto").auto).toBe(true)
    expect(D.weapon("glock").auto).toBe(false)
  end)
end)

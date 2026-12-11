-- pog_lib/impact_fx: what flies off a car where a round hits it (paint chips, sparks, glass, rubber).
local FX = require("pog_lib/impact_fx")
local B = require("pog_lib/ballistics")

local IN = { x = 0, y = 1, z = 0 }           -- the round flies along +y
local OUT = { x = 0, y = -1, z = 0 }         -- the panel faces the shooter
local PAINT = { 0.8, 0.1, 0.1 }

local function crossing(kind, result, extra)
  local c = { pos = { x = 1, y = 8, z = 0.8 }, normal = OUT, kind = kind, result = result or "penetrate",
    speedIn = 360, speedOut = 250, absorbed = 300 }
  for k, v in pairs(extra or {}) do c[k] = v end
  return c
end

local function opts(extra)
  local o = { dir = IN, rand = B.rng(7), paint = PAINT }
  for k, v in pairs(extra or {}) do o[k] = v end
  return o
end

local function count(ps, kind)
  local n = 0
  for _, p in ipairs(ps) do if p.kind == kind then n = n + 1 end end
  return n
end

local function meanVel(ps, kind)
  local s, n = { x = 0, y = 0, z = 0 }, 0
  for _, p in ipairs(ps) do
    if not kind or p.kind == kind then s, n = B.add(s, p.vel), n + 1 end
  end
  return B.scale(s, 1 / math.max(n, 1))
end

describe("impact_fx", function()
  it("throws paint chips and a few sparks back at the shooter from a punched steel panel", function()
    local ps = FX.burst(crossing("steel"), opts())
    expect(count(ps, "chip") >= 4).toBeTruthy()
    expect(count(ps, "spark") >= 1).toBeTruthy()
    expect(count(ps, "shard")).toBe(0)
    for _, p in ipairs(ps) do
      expect(B.dot(p.vel, OUT) > 0).toBeTruthy()                    -- off the panel, never into it
      expect(B.dot(B.sub(p.pos, { x = 1, y = 8, z = 0.8 }), OUT) > 0).toBeTruthy() -- starts just off the surface
      expect(p.life > 0 and p.age == 0).toBeTruthy()
    end
  end)

  it("keeps a round going INTO the car from looking like a ricochet: slow, short sparks and chips at the hole "
    .. "(Greyson 2026-12-11 night)", function()
    local fastest = { chip = 0, spark = 0 }
    local sparkLife = 0
    for seed = 1, 30 do
      for _, p in ipairs(FX.burst(crossing("steel"), opts({ rand = B.rng(seed) }))) do
        fastest[p.kind] = math.max(fastest[p.kind] or 0, B.len(p.vel))
        if p.kind == "spark" then sparkLife = math.max(sparkLife, p.life) end
      end
    end
    expect(fastest.spark <= 3.5).toBeTruthy()
    expect(fastest.chip <= 3).toBeTruthy()
    expect(sparkLife <= 0.15).toBeTruthy()
    -- a real ricochet still throws fast sparks
    local rico = 0
    for _, p in ipairs(FX.burst(crossing("steel", "ricochet"), opts({ dir = B.norm({ x = 1, y = 0.12, z = 0 }) }))) do
      if p.kind == "spark" then rico = math.max(rico, B.len(p.vel)) end
    end
    expect(rico > 5).toBeTruthy()
  end)

  it("colours most chips like the car's paint, the rest primer and bare metal", function()
    local paint, other = 0, 0
    for seed = 1, 20 do
      for _, p in ipairs(FX.burst(crossing("steel"), opts({ rand = B.rng(seed) }))) do
        if p.kind == "chip" then
          if p.rgba[1] == PAINT[1] and p.rgba[2] == PAINT[2] and p.rgba[3] == PAINT[3] then
            paint = paint + 1
          else
            other = other + 1
          end
        end
      end
    end
    expect(paint > other).toBeTruthy()
    expect(other > 0).toBeTruthy()
  end)

  it("sprays sparks along the glancing path of a ricochet", function()
    local dir = B.norm({ x = 1, y = 0.12, z = 0 })                  -- skims the panel
    local ps = FX.burst(crossing("steel", "ricochet"), opts({ dir = dir }))
    expect(count(ps, "spark") >= 6).toBeTruthy()
    local v = B.norm(meanVel(ps, "spark"))
    expect(B.dot(v, B.reflect(dir, OUT)) > 0.7).toBeTruthy()
  end)

  it("blows chips out along the round's path where it leaves the car", function()
    -- an exit hole: the stored normal faces the incoming round (into the car), the debris goes with the round
    local ps = FX.burst(crossing("steel", "penetrate", { normal = OUT }), opts({ exit = true }))
    expect(count(ps, "chip") >= 3).toBeTruthy()
    expect(count(ps, "spark")).toBe(0)
    for _, p in ipairs(ps) do expect(B.dot(p.vel, IN) > 0).toBeTruthy() end
  end)

  it("makes glass bits from glass, more when the pane shatters, and no sparks", function()
    local crack = FX.burst(crossing("glass"), opts())
    local shatter = FX.burst(crossing("glass", "penetrate", { shattered = true }), opts())
    expect(count(crack, "shard") >= 4).toBeTruthy()
    expect(count(crack, "spark") + count(crack, "chip")).toBe(0)
    expect(count(shatter, "shard") > count(crack, "shard")).toBeTruthy()
    expect(count(FX.burst(crossing("windshield"), opts()), "shard") >= 4).toBeTruthy()
  end)

  it("makes dark bits from plastic and rubber, and nothing from parts under the skin", function()
    local plastic = FX.burst(crossing("plastic"), opts())
    expect(count(plastic, "chip") >= 3).toBeTruthy()
    expect(count(plastic, "spark")).toBe(0)
    local tire = FX.burst(crossing("tire"), opts())
    expect(count(tire, "chip") >= 2).toBeTruthy()
    for _, p in ipairs(tire) do expect(p.rgba[1] < 0.2).toBeTruthy() end
    for _, kind in ipairs({ "engine", "radiator", "oilPan", "fuelTank" }) do
      expect(#FX.burst(crossing(kind), opts())).toBe(0)
    end
  end)

  it("carries the debris along with a moving car at first", function()
    local still = meanVel(FX.burst(crossing("steel"), opts()))
    local moving = meanVel(FX.burst(crossing("steel"), opts({ carVel = { x = 30, y = 0, z = 0 } })))
    expect(moving.x - still.x).toBeNear(30, 1e-6)
  end)

  it("throws more off a harder hit, within limits", function()
    local soft = #FX.burst(crossing("steel", "penetrate", { absorbed = 60 }), opts())
    local hard = #FX.burst(crossing("steel", "penetrate", { absorbed = 3000 }), opts())
    local absurd = #FX.burst(crossing("steel", "penetrate", { absorbed = 1e7 }), opts())
    expect(hard > soft).toBeTruthy()
    expect(absurd).toBe(hard)
  end)

  it("is the same burst for the same random seed", function()
    local a = FX.burst(crossing("steel"), opts({ rand = B.rng(3) }))
    local b = FX.burst(crossing("steel"), opts({ rand = B.rng(3) }))
    expect(#a).toBe(#b)
    expect(a[1].vel.x).toBe(b[1].vel.x)
  end)

  it("picks the entry and the exit of a round's way through a car, not the panels inside", function()
    local cs = { crossing("steel"), crossing("steel"), crossing("steel"), crossing("steel") }
    local through = FX.bursts(cs, { dir = IN, exitDir = IN, exited = true, rand = B.rng(1), paint = PAINT })
    local stopped = FX.bursts({ cs[1], crossing("steel", "stop") }, { dir = IN, exited = false, rand = B.rng(1),
      paint = PAINT })
    local back, fwd = 0, 0
    for _, p in ipairs(through) do
      if B.dot(p.vel, IN) > 0 then fwd = fwd + 1 else back = back + 1 end
    end
    expect(back > 0 and fwd > 0).toBeTruthy()
    for _, p in ipairs(stopped) do expect(B.dot(p.vel, OUT) > 0).toBeTruthy() end
    expect(#FX.bursts({}, { dir = IN })).toBe(0)
  end)

  it("lets chips fall and slow down, and ends them after their life", function()
    local p = { kind = "chip", pos = { x = 0, y = 0, z = 1 }, vel = { x = 4, y = 0, z = 0 }, age = 0, life = 0.5,
      size = 0.008, rgba = { 1, 0, 0, 1 }, spin = 0, spinRate = 10 }
    expect(FX.step(p, 0.1)).toBe(true)
    expect(p.vel.z < 0).toBeTruthy()
    expect(p.vel.x < 4).toBeTruthy()
    expect(p.pos.x > 0).toBeTruthy()
    expect(p.age).toBeNear(0.1, 1e-9)
    expect(FX.step(p, 0.5)).toBe(false)
  end)

  it("draws a chip as a small tumbling triangle around its position, facing the camera", function()
    local p = { kind = "chip", pos = { x = 0, y = 0, z = 1 }, vel = { x = 0, y = 0, z = 0 }, age = 0, life = 0.5,
      size = 0.01, rgba = { 1, 0, 0, 1 }, spin = 0, spinRate = 10 }
    local cam = { x = 0, y = -5, z = 1 }
    local out = {}
    FX.triangles(p, cam, out)
    expect(#out).toBe(1)
    local t = out[1]
    for _, v in ipairs({ t.a, t.b, t.c }) do
      expect(B.len(B.sub(v, p.pos)) <= 0.0101).toBeTruthy()
      expect(v.y).toBeNear(0, 1e-9)                                -- in the plane facing the camera
    end
    expect(t.rgba).toBe(p.rgba)
    local first = t.a
    p.age = 0.1
    out = {}
    FX.triangles(p, cam, out)
    expect(B.len(B.sub(out[1].a, first)) > 0.001).toBeTruthy()     -- it turned
  end)

  it("shrinks a bit of debris away at the end of its life instead of popping", function()
    local p = { kind = "shard", pos = { x = 0, y = 0, z = 1 }, vel = { x = 0, y = 0, z = 0 }, age = 0.49, life = 0.5,
      size = 0.01, rgba = { 1, 1, 1, 1 }, spin = 0, spinRate = 0 }
    local out = {}
    FX.triangles(p, { x = 0, y = -5, z = 1 }, out)
    expect(B.len(B.sub(out[1].a, p.pos)) < 0.003).toBeTruthy()
  end)

  it("draws a spark as a sliver trailing behind its flight", function()
    local p = { kind = "spark", pos = { x = 0, y = 0, z = 1 }, vel = { x = 10, y = 0, z = 0 }, age = 0, life = 0.2,
      size = 0.006, rgba = { 1, 1, 1, 1 } }
    local out = {}
    FX.triangles(p, { x = 0, y = -5, z = 1 }, out)
    expect(#out).toBe(1)
    expect(out[1].c.x < -0.1).toBeTruthy()                         -- tail behind the head
    expect(out[1].rgba[1]).toBe(1)
  end)

  it("keeps a capped store of live debris, oldest out first", function()
    local store = FX.newStore(5)
    local function chip(tag)
      return { kind = "chip", pos = { x = 0, y = 0, z = 1 }, vel = { x = 0, y = 0, z = 0 }, age = 0, life = 1,
        size = 0.01, rgba = { 1, 0, 0, 1 }, spin = 0, spinRate = 0, tag = tag }
    end
    store:add({ chip(1), chip(2), chip(3) })
    store:add({ chip(4), chip(5), chip(6), chip(7) })
    expect(store:count()).toBe(5)
    local drawn = {}
    store:update(0.1, { x = 0, y = -5, z = 1 }, function(a, b, c, rgba) drawn[#drawn + 1] = { a, b, c, rgba } end)
    expect(#drawn).toBe(5)
    store:update(2, { x = 0, y = -5, z = 1 }, function() drawn[#drawn + 1] = true end)
    expect(store:count()).toBe(0)
    expect(#drawn).toBe(5)
  end)
end)

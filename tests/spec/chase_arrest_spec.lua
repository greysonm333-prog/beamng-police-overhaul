-- pog_chase_arrest: which units can still make an arrest (not crashed, not on their side, not wrecked).
local A = require("modfile")("lua/ge/extensions/pog/chase/arrest.lua")

local UP = { x = 0, y = 0, z = 1 }

-- Feed one unit a speed profile at 10 Hz: speeds[i] at t0 + i*0.1. Returns the last t and every event.
local function drive(as, id, speeds, t0, over)
  local t, events = t0 or 0, {}
  for _, v in ipairs(speeds) do
    t = t + 0.1
    local o = { speed = v, up = UP }
    for k, x in pairs(over or {}) do o[k] = x end
    local ev = A.observe(as, id, t, o)
    if ev then events[#events + 1] = ev end
  end
  return t, events
end

local function ramp(from, to, perTick)
  local out, v = {}, from
  while (perTick < 0 and v > to) or (perTick > 0 and v < to) do
    v = v + perTick
    if (perTick < 0 and v < to) or (perTick > 0 and v > to) then v = to end
    out[#out + 1] = v
  end
  return out
end

describe("arrest: crashed units", function()
  it("does not call hard braking a crash", function()
    local as = A.new()
    local _, events = drive(as, 1, ramp(30, 0, -1.1)) -- 11 m/s2, a hard stop on good tyres
    expect(#events).toBe(0)
    expect(A.able(as, 1)).toBe(true)
  end)

  it("does not call a bump at PIT or brake-check speed a crash", function()
    local as = A.new()
    local _, events = drive(as, 1, { 25, 25, 22, 21.5, 21, 21 }) -- 3 m/s lost in one tick, then braking
    expect(#events).toBe(0)
    expect(A.able(as, 1)).toBe(true)
  end)

  it("marks a unit that stops dead (a pole, a wall) as crashed and unable to arrest", function()
    local as = A.new()
    local _, events = drive(as, 7, { 20, 20, 12, 3, 0, 0, 0 })
    expect(#events).toBe(1)
    expect(events[1].kind).toBe("crashed")
    expect(events[1].lostMps).toBeNear(20, 1e-9)
    local ok, why = A.able(as, 7)
    expect(ok).toBe(false)
    expect(why).toBe("crashed")
  end)

  it("lets a crashed unit arrest again once it has driven on", function()
    local as = A.new()
    local t = drive(as, 7, { 20, 20, 8, 0, 0 })
    expect(A.able(as, 7)).toBe(false)
    t = drive(as, 7, { 2, 3, 5, 6, 6 }, t) -- a short roll is not enough
    expect(A.able(as, 7)).toBe(false)
    local _, events = drive(as, 7, ramp(6, 8, 0.1), t)
    expect(A.able(as, 7)).toBe(true)
    expect(events[#events].kind).toBe("recovered")
  end)

  it("never lets a car on its side or roof arrest", function()
    local as = A.new()
    drive(as, 3, { 0, 0 }, 0, { up = { x = 0.95, y = 0, z = 0.3 } })
    local ok, why = A.able(as, 3)
    expect(ok).toBe(false)
    expect(why).toBe("on its side")
  end)

  it("uses the damage limit only when one is set", function()
    local as = A.new()
    drive(as, 4, { 0, 0 }, 0, { damage = 50000 })
    expect(A.able(as, 4)).toBe(true)
    local ok, why = A.able(as, 4, { maxDamage = 20000 })
    expect(ok).toBe(false)
    expect(why).toBe("wrecked")
    expect(A.able(as, 4, { maxDamage = 60000 })).toBe(true)
  end)

  it("forgets a unit it has not seen for a while (back in the pool, a new car)", function()
    local as = A.new()
    local t = drive(as, 5, { 20, 20, 5, 0 })
    expect(A.able(as, 5)).toBe(false)
    A.prune(as, t + A.DEFAULTS.forgetS + 0.1)
    expect(A.able(as, 5)).toBe(true)
  end)
end)

describe("arrest: nearest able unit", function()
  it("skips crashed and blind units and gives the nearest one that can arrest", function()
    local as = A.new()
    drive(as, 1, { 20, 20, 6, 0 })
    drive(as, 2, { 0, 0 })
    drive(as, 3, { 0, 0 })
    local d, id = A.nearestAble(as, {
      { id = 1, dist = 4, seen = true },
      { id = 2, dist = 12, seen = false },
      { id = 3, dist = 30, seen = true },
    })
    expect(d).toBe(30)
    expect(id).toBe(3)
  end)

  it("gives nil when no unit can arrest", function()
    local as = A.new()
    drive(as, 1, { 20, 20, 6, 0 })
    expect(A.nearestAble(as, { { id = 1, dist = 4, seen = true } })).toBeNil()
    expect(A.nearestAble(as, {})).toBeNil()
  end)
end)

describe("arrest: one chase tick", function()
  it("feeds every unit, reports crashes by unit, forgets units gone, and gives the nearest able one", function()
    local as = A.new()
    local t, events, d, id = 0, {}, nil, nil
    for i, v in ipairs({ 20, 20, 6, 0, 0 }) do
      t = i * 0.1
      local evs
      d, id, evs = A.update(as, t, {
        { id = 1, speed = v, up = UP, seen = true, dist = 5 },
        { id = 2, speed = 0, up = UP, damage = 900, seen = true, dist = 25 },
      })
      for _, e in ipairs(evs) do events[#events + 1] = e end
    end
    expect(#events).toBe(1)
    expect(events[1].id).toBe(1)
    expect(events[1].kind).toBe("crashed")
    expect(d).toBe(25)
    expect(id).toBe(2)
    expect(A.damage(as, 2)).toBe(900)
    A.update(as, t + A.DEFAULTS.forgetS + 0.5, { { id = 2, speed = 0, up = UP, seen = true, dist = 25 } })
    expect(as.units[1]).toBeNil()
  end)
end)

local LOF = require("pog_lib/line_of_fire")

local function v(x, y, z) return { x = x, y = y, z = z } end

-- A toy car seen from above: the driver's eye at x = -0.4, the driver's door glass at x = -0.85 (between
-- z 1.0 and 1.4), the door below the glass, the A-pillar plane at y = 0.9 (driver side only, x < -0.6),
-- the windshield at y = 1.0 for |x| < 0.6, the passenger glass at x = +0.85.
-- trace(origin, dir, length) answers like vehicle_hits.probe: the worst surface crossed.
local function toyTrace(openDriver)
  local function crosses(o, d, l, axis, value)
    local dv = d[axis]
    if math.abs(dv) < 1e-9 then return nil end
    local t = (value - o[axis]) / dv
    if t <= 0 or t > l then return nil end
    return { x = o.x + d.x * t, y = o.y + d.y * t, z = o.z + d.z * t }
  end
  return function(o, d, l)
    local st = "clear"
    local p = crosses(o, d, l, "x", -0.85)
    if p and p.y > -1 and p.y < 0.9 then
      if p.z >= 1.0 and p.z <= 1.4 then
        if not openDriver then st = LOF.worst(st, "glass") end
      elseif p.z < 1.0 then
        return "blocked"
      end
    end
    p = crosses(o, d, l, "x", 0.85)
    if p and p.y > -1 and p.y < 0.9 and p.z >= 1.0 and p.z <= 1.4 then st = LOF.worst(st, "glass") end
    p = crosses(o, d, l, "y", 1.0)
    if p and math.abs(p.x) < 0.6 and p.z > 0.9 and p.z < 1.5 then return "blocked" end
    p = crosses(o, d, l, "y", 0.9)
    if p and p.x < -0.6 and p.x > -0.85 and p.z > 0.9 and p.z < 1.5 then return "blocked" end
    return st
  end
end

local EYE = v(-0.4, 0, 1.2)
local LEAN = v(-1, 0, 0) -- driver window is to the left
local UP = v(0, 0, 1)

describe("line of fire: statuses", function()
  it("orders blocked < glass < clear", function()
    expect(LOF.worst("clear", "glass")).toBe("glass")
    expect(LOF.worst("blocked", "glass")).toBe("blocked")
    expect(LOF.worst(nil, "clear")).toBe("clear")
  end)

  it("builds lean origins out towards the driver's window, a little higher each time", function()
    local c = LOF.candidates(EYE, LEAN, UP)
    expect(#c).toBe(#LOF.LEAN_OFFSETS)
    expect(c[1].pos.x).toBe(-0.4)
    expect(c[#c].pos.x).toBeNear(-0.4 - LOF.LEAN_OFFSETS[#c], 1e-9)
    expect(c[#c].pos.z > EYE.z).toBeTruthy()
  end)
end)

describe("line of fire: best origin", function()
  it("shoots straight out of an open driver window from the seat (green, no lean)", function()
    local r = LOF.best(toyTrace(true), EYE, LEAN, UP, v(-10, 0, 1.2))
    expect(r.status).toBe("clear")
    expect(r.lean).toBe(0)
  end)

  it("breaks the closed driver window rather than claim a clear lean through it (yellow)", function()
    local r = LOF.best(toyTrace(false), EYE, LEAN, UP, v(-10, 0, 1.2))
    expect(r.status).toBe("glass")
  end)

  it("leans out of an open window to shoot forward past the pillar (grace)", function()
    -- straight from the seat the line crosses the driver-side pillar; leaning out clears it
    local target = v(-2, 30, 1.2)
    local seat = LOF.segment(toyTrace(true), EYE, target)
    expect(seat).toBe("blocked")
    local r = LOF.best(toyTrace(true), EYE, LEAN, UP, target)
    expect(r.status).toBe("clear")
    expect(r.lean > 0).toBeTruthy()
    expect(#r.tried >= 2).toBeTruthy()
  end)

  it("is yellow across the car through the passenger window", function()
    local r = LOF.best(toyTrace(true), EYE, LEAN, UP, v(10, 0, 1.2))
    expect(r.status).toBe("glass")
    expect(r.lean).toBe(0) -- leaning out the other way does not help, the smallest lean wins the tie
  end)

  it("is grey ahead across the windshield and pillar, whatever the lean", function()
    local r = LOF.best(toyTrace(true), EYE, LEAN, UP, v(3, 30, 1.2))
    expect(r.status).toBe("blocked")
    expect(#r.tried).toBe(#LOF.LEAN_OFFSETS)
  end)

  it("shoots straight ahead only by leaning out of the window (head out, past the pillar)", function()
    local open = LOF.best(toyTrace(true), EYE, LEAN, UP, v(0, 30, 1.2))
    expect(open.status).toBe("clear")
    expect(open.lean).toBe(LOF.LEAN_OFFSETS[#LOF.LEAN_OFFSETS])
    -- window up: leaning out means through the glass
    expect(LOF.best(toyTrace(false), EYE, LEAN, UP, v(0, 30, 1.2)).status).toBe("glass")
  end)

  it("reaches a point below the sill by leaning over it, not from the seat", function()
    local target = v(-10, 0, -8)
    expect(LOF.segment(toyTrace(true), EYE, target)).toBe("blocked")
    local r = LOF.best(toyTrace(true), EYE, LEAN, UP, target)
    expect(r.status).toBe("clear")
    expect(r.lean > 0).toBeTruthy()
  end)

  it("stops at the first clear lean (fewest traces)", function()
    local n = 0
    local base = toyTrace(true)
    local r = LOF.best(function(...) n = n + 1; return base(...) end, EYE, LEAN, UP, v(-10, 0, 1.2))
    expect(r.status).toBe("clear")
    expect(n).toBe(1)
  end)

  it("treats a target on top of the origin as clear", function()
    expect(LOF.segment(toyTrace(true), EYE, EYE)).toBe("clear")
  end)
end)

describe("line of fire: filter", function()
  it("turns grey only after two blocked answers, and refuses only while that is fresh", function()
    local f = LOF.newFilter()
    LOF.update(f, "glass", 1.0)
    expect(LOF.shown(f)).toBe("glass")
    LOF.update(f, "blocked", 1.1)
    expect(LOF.shown(f)).toBe("glass")
    expect(LOF.canFire(f, 1.1)).toBe(true)
    LOF.update(f, "blocked", 1.2)
    expect(LOF.shown(f)).toBe("blocked")
    expect(LOF.canFire(f, 1.25)).toBe(false)
    expect(LOF.canFire(f, 1.2 + LOF.FRESH_S + 0.01)).toBe(true)
    LOF.update(f, "clear", 1.3)
    expect(LOF.shown(f)).toBe("clear")
    expect(LOF.canFire(f, 1.3)).toBe(true)
  end)
end)

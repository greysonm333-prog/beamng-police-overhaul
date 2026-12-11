-- pog_lib/crosshair: the game-drawn gun crosshair as screen shapes.
local X = require("pog_lib/crosshair")

local function count(shapes, kind)
  local n = 0
  for _, s in ipairs(shapes) do if s.kind == kind then n = n + 1 end end
  return n
end

describe("crosshair", function()
  it("builds four lines with a centre dot, in the status colour", function()
    local shapes, n = X.build({ status = "glass", gap = 10 })
    expect(n).toBe(#shapes)
    expect(count(shapes, "rect")).toBe(8) -- four lines, each with a dark edge under it
    expect(count(shapes, "dot")).toBe(2)
    expect(shapes[n].col).toBe(X.COLOUR.glass)
    local right = shapes[6] -- second coloured line: right of the centre
    expect(right.x0).toBe(10)
    expect(right.x1).toBe(10 + X.TICK)
    expect(right.y1 - right.y0).toBe(X.THICK)
  end)

  it("leaves the dot out when asked and falls back to the clear colour", function()
    local shapes = X.build({ status = "nonsense", gap = 5, dot = false })
    expect(count(shapes, "dot")).toBe(0)
    expect(shapes[#shapes].col).toBe(X.COLOUR.clear)
  end)

  it("adds a four-stroke hit marker outside the lines, red for a critical hit", function()
    local shapes = X.build({ status = "clear", gap = 8, hit = "crit" })
    expect(count(shapes, "line")).toBe(4)
    local l = shapes[#shapes]
    expect(l.col).toBe(X.HIT_COLOUR.crit)
    expect(math.abs(l.x0) > (8 + X.TICK) * 0.7).toBeTruthy()
  end)

  it("reuses the table it is given and drops stale shapes", function()
    local out = X.build({ status = "clear", gap = 8, hit = "hit" })
    local before = #out
    local same, n = X.build({ status = "clear", gap = 8 }, out)
    expect(same).toBe(out)
    expect(n).toBe(before - 4)
    expect(#out).toBe(n)
  end)

  it("sizes the gap from the spread and clamps it", function()
    expect(X.gap(0, 540)).toBe(X.MIN_GAP)
    expect(X.gap(0.05, 540)).toBe(27)
    expect(X.gap(5, 540)).toBe(270)
    expect(X.gap(0.05, 540, 4)).toBe(31)
  end)

  it("kicks out per shot up to a cap and settles", function()
    expect(X.kickAfterShot(0, 1)).toBe(X.KICK_PX)
    expect(X.kickAfterShot(13, 3)).toBe(X.KICK_MAX)
    expect(X.kickAt(10, 0)).toBe(10)
    expect(math.abs(X.kickAt(10, X.KICK_TAU_S) - 10 / math.exp(1)) < 1e-9).toBeTruthy()
    expect(X.kickAt(10, 2) < 0.001).toBeTruthy()
  end)
end)

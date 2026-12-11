-- pog_lib/swap_spots: where a fresh police car joins a pursuit.

local Spots = require("pog_lib/swap_spots")

-- Index with a straight east-west road (a node every 50 m) and, at x = 300, a side road going north.
local function index()
  local idx = { list = {}, byName = {} }
  local function node(name, x, y)
    local n = { name = name, x = x, y = y, z = 0, radius = 5, links = {} }
    idx.list[#idx.list + 1], idx.byName[name] = n, n
    return n
  end
  local function link(a, b)
    a.links[#a.links + 1] = { to = b.name }
    b.links[#b.links + 1] = { to = a.name }
  end
  local prev
  for i = 0, 20 do
    local n = node("e" .. i, i * 50, 0)
    if prev then link(prev, n) end
    prev = n
  end
  local s1, s2 = node("s1", 300, 50), node("s2", 300, 100)
  link(idx.byName.e6, s1)
  link(s1, s2)
  return idx
end

local function path(idx, length)
  local pts = { { x = 0, y = 0, z = 0, d = 0 } }
  for i = 1, length / 50 do
    pts[#pts + 1] = { x = i * 50, y = 0, z = 0, node = "e" .. i, d = i * 50 }
  end
  return { points = pts, length = length, standing = false }, idx
end

describe("swap spots", function()
  it("puts the best spot on his road about leadS seconds ahead, facing his way and rolling", function()
    local p, idx = path(index(), 800)
    local c = Spots.candidates(idx, p, { speed = 40, leadS = 7 })
    expect(#c > 3).toBeTruthy()
    expect(c[1].kind).toBe("ahead")
    expect(math.abs(c[1].along - 280) <= Spots.STEP_M / 2).toBeTruthy()
    expect(c[1].dir.x).toBe(1)
    expect(c[1].speed).toBe(20)
    for i = 2, #c do expect(c[i].cost >= c[i - 1].cost).toBeTruthy() end
  end)

  it("offers a side road leaving his road, standing and facing the junction", function()
    local p, idx = path(index(), 800)
    local side
    for _, s in ipairs(Spots.candidates(idx, p, { speed = 40 })) do
      if s.kind == "side" then side = s end
    end
    expect(side ~= nil).toBeTruthy()
    expect(side.node).toBe("s1")
    expect(side.junction).toBe("e6")
    expect(side.speed).toBe(0)
    expect(side.dir.y).toBe(-1) -- towards his road
    expect(side.along).toBe(300)
  end)

  it("keeps the spots between MIN_AHEAD_M and the end of the prediction", function()
    local p, idx = path(index(), 800)
    for _, s in ipairs(Spots.candidates(idx, p, { speed = 5 })) do
      if s.kind == "ahead" then expect(s.along >= Spots.MIN_AHEAD_M and s.along <= Spots.MAX_AHEAD_M).toBeTruthy() end
    end
    local short = path(index(), 100)
    expect(#Spots.candidates(idx, short, { speed = 30 })).toBe(0)
  end)

  it("has nothing for a standing suspect", function()
    local p, idx = path(index(), 800)
    p.standing = true
    expect(#Spots.candidates(idx, p, { speed = 0 })).toBe(0)
    expect(#Spots.candidates(idx, nil, {})).toBe(0)
  end)

  it("clamps the ideal distance", function()
    expect(Spots.idealAhead(5, 7)).toBe(Spots.MIN_AHEAD_M)
    expect(Spots.idealAhead(30, 7)).toBe(210)
    expect(Spots.idealAhead(90, 7)).toBe(Spots.MAX_AHEAD_M)
  end)
end)

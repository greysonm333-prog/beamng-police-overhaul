local load = require("modfile")
local H = load("lua/ge/extensions/pog/weapons/holes.lua")

local function v(x, y, z) return { x = x, y = y, z = z } end
local function hole(n) return { nodes = { n, n + 1, n + 2 }, bary = { 1 / 3, 1 / 3, 1 / 3 }, kind = "steel" } end

describe("weapons holes", function()
  it("caps holes per car and in the world, oldest out", function()
    local s = H.new({ maxPerCar = 2, maxWorld = 3 })
    for i = 1, 4 do s:addCar(7, hole(i)) end
    expect(#s.cars[7]).toBe(2)
    expect(s.cars[7][1].nodes[1]).toBe(3)
    for i = 1, 5 do s:addWorld({ pos = v(i, 0, 0), normal = v(0, 0, 1), kind = "concrete" }) end
    expect(#s.world).toBe(3)
    expect(s.world[1].pos.x).toBe(3)
    local c = s:counts()
    expect(c.cars).toBe(1)
    expect(c.carHoles).toBe(2)
    expect(c.worldHoles).toBe(3)
    expect(c.added).toBe(9)
  end)

  it("rejects malformed holes and shrinks to new limits", function()
    local s = H.new()
    expect(s:addCar(1, { nodes = { 1, 2 }, bary = {} })).toBe(false)
    expect(s:addWorld({ pos = v(0, 0, 0) })).toBe(false)
    for i = 1, 10 do s:addCar(1, hole(i)) end
    s:setLimits(4, 0)
    expect(#s.cars[1]).toBe(4)
    s:clearCar(1)
    expect(s.cars[1]).toBeNil()
  end)

  it("lists the unique nodes a car's holes need", function()
    local s = H.new()
    s:addCar(1, hole(1))
    s:addCar(1, hole(2))
    expect(s:carNodes(1)).toEqual({ 1, 2, 3, 4 })
    expect(s:carNodes(99)).toEqual({})
  end)

  it("places a hole from barycentric weights and the triangle normal", function()
    local h = { nodes = { 1, 2, 3 }, bary = { 0.5, 0.25, 0.25 }, normalSign = 1, roll = 0 }
    local pos, n, f = H.place(h, v(0, 0, 0), v(1, 0, 0), v(0, 1, 0))
    expect(pos.x).toBeNear(0.25, 1e-12)
    expect(pos.y).toBeNear(0.25, 1e-12)
    expect(n.z).toBeNear(1, 1e-12)
    expect(math.abs(f.x * n.x + f.y * n.y + f.z * n.z) < 1e-9).toBeTruthy()
    h.normalSign = -1
    local _, n2 = H.place(h, v(0, 0, 0), v(1, 0, 0), v(0, 1, 0))
    expect(n2.z).toBeNear(-1, 1e-12)
    expect(H.place(h, v(0, 0, 0), v(0, 0, 0), v(0, 0, 0))).toBeNil()
    expect(H.place(h, nil, v(0, 0, 0), v(0, 0, 0))).toBeNil()
  end)

  it("works out the normal sign and picks a look per surface", function()
    expect(H.normalSign(v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), v(0, 0, 1))).toBe(1)
    expect(H.normalSign(v(0, 0, 0), v(1, 0, 0), v(0, 1, 0), v(0, 0, -1))).toBe(-1)
    local tex, size = H.look("windshield", 0.009)
    expect(tex).toContain("hole_glass")
    expect(size >= 0.08 and size <= 0.15).toBeTruthy()
    expect(H.look("glass", 0.009)).toContain("hole_glass")
    -- a 9 mm hole in steel: a decal of ~2.5 cm, the dark hole about half of it (run 2: "way too big")
    local _, s2 = H.look("unknown", 0.009)
    expect(s2).toBeNear(math.max(0.018, 0.009 * 2.7), 1e-12)
    expect(s2 < 0.03).toBeTruthy()
  end)

  it("drops only the holes of one break group", function()
    local store = H.new({ maxPerCar = 10, maxWorld = 10 })
    local function grouped(group) return { nodes = { 1, 2, 3 }, bary = { 0.3, 0.3, 0.4 }, group = group } end
    store:addCar(7, grouped("windshield"))
    store:addCar(7, grouped(nil))
    store:addCar(7, grouped("windshield"))
    expect(store:clearCarGroup(7, "windshield")).toBe(2)
    expect(store:counts().carHoles).toBe(1)
    expect(store:clearCarGroup(8, "windshield")).toBe(0)
  end)

  it("builds a car hole shape: dark disc and ring, lifted off the surface, both windings", function()
    local n, f = v(0, 0, 1), v(1, 0, 0)
    local tris = H.shape(v(1, 2, 3), n, f, "steel", 0.009, 0.02)
    expect(#tris).toBe(36)
    expect(tris[1][4]).toBe(H.SHAPES.steel.hole)
    expect(tris[36][4]).toBe(H.SHAPES.steel.ring)
    local maxR = 0
    for _, t in ipairs(tris) do
      for k = 1, 3 do
        expect(t[k].z).toBeNear(3.02, 1e-9)
        maxR = math.max(maxR, math.sqrt((t[k].x - 1) ^ 2 + (t[k].y - 2) ^ 2))
      end
    end
    expect(maxR).toBeNear(0.0045 * 2.2, 1e-9)
    expect(tris[2][2]).toBe(tris[1][3]) -- the second triangle is the first, wound the other way
    -- glass gets a wide crack halo
    local glass = H.shape(v(0, 0, 0), n, f, "glass", 0.009, 0)
    expect(math.abs(glass[36][3].x) + math.abs(glass[36][3].y) > 0.02).toBe(true)
    expect(H.shape(v(0, 0, 0), n, f, "unknown", nil, nil)[1][4]).toBe(H.SHAPES.steel.hole)
  end)

  it("tells whether a hole faces the camera", function()
    expect(H.facing(v(0, 0, 0), v(0, 0, 1), v(0, 0, 5))).toBe(true)
    expect(H.facing(v(0, 0, 0), v(0, 0, 1), v(0, 0, -5))).toBe(false)
  end)
end)

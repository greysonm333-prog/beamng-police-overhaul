local MF = require("pog_lib/muzzle_flash")
local B = require("pog_lib/ballistics")

local function v(x, y, z) return { x = x, y = y, z = z } end

local MUZZLE = v(0, 0, 1)
local SHOT = v(0, 1, 0)          -- the round flies along +y
local BEHIND = v(0.25, -0.5, 1.1) -- first person: the eye half a metre behind and beside the hand
local BESIDE = v(6, 0, 1)        -- third person: six metres to the side of the shot line

local function flash(opts)
  opts = opts or {}
  return MF.new({ pos = opts.pos or MUZZLE, dir = opts.dir or SHOT, scale = opts.scale,
    rand = opts.rand or B.rng(7) })
end

local function tris(f, age, cam)
  local out = {}
  local n = MF.build(f, age, cam, out)
  return out, n
end

-- distance of p from the line camera -> muzzle, and how far along that line it sits past the muzzle
local function offAxis(p, cam)
  local view = B.norm(B.sub(MUZZLE, cam))
  local rel = B.sub(p, MUZZLE)
  local along = B.dot(rel, view)
  return B.len(B.sub(rel, B.scale(view, along))), along
end

local function eachVertex(list, n, fn)
  for i = 1, n do
    for _, key in ipairs({ "a", "b", "c" }) do fn(list[i][key], list[i]) end
  end
end

describe("muzzle flash", function()
  it("is a burst of several thin spikes of different lengths, new every shot", function()
    local f = flash()
    expect(#f.spikes).toBe(MF.SPIKES)
    local shortest, longest = math.huge, 0
    for _, s in ipairs(f.spikes) do
      expect(s.len >= MF.SPIKE_LEN_M[1] and s.len <= MF.SPIKE_LEN_M[2]).toBeTruthy()
      shortest, longest = math.min(shortest, s.len), math.max(longest, s.len)
    end
    expect(longest > shortest * 1.3).toBeTruthy()
    local other = flash({ rand = B.rng(8) })
    expect(other.spikes[1].len ~= f.spikes[1].len).toBeTruthy()
  end)

  it("faces the camera as a star, so it never shows as one flat triangle", function()
    local list, n = tris(flash(), 0, BEHIND)
    expect(n >= 12).toBeTruthy()
    local quadrants = {}
    local view = B.norm(B.sub(MUZZLE, BEHIND))
    local right = B.norm(B.cross(view, v(0, 0, 1)))
    local up = B.cross(right, view)
    eachVertex(list, n, function(p)
      local _, along = offAxis(p, BEHIND)
      expect(math.abs(along) < 1e-6).toBeTruthy() -- all in the plane that faces the eye
      local rel = B.sub(p, MUZZLE)
      local x, y = B.dot(rel, right), B.dot(rel, up)
      if math.abs(x) > 1e-4 and math.abs(y) > 1e-4 then
        quadrants[(x > 0 and "r" or "l") .. (y > 0 and "u" or "d")] = true
      end
    end)
    expect(quadrants.ru and quadrants.rd and quadrants.lu and quadrants.ld).toBeTruthy()
  end)

  it("stays small on screen when the muzzle is right next to the eye (first person)", function()
    local dist = B.len(B.sub(MUZZLE, BEHIND))
    for _, scale in ipairs({ 1, 3 }) do
      local list, n = tris(flash({ scale = scale }), 0, BEHIND)
      eachVertex(list, n, function(p)
        expect(offAxis(p, BEHIND) <= MF.MAX_TAN * dist + 1e-9).toBeTruthy()
      end)
    end
  end)

  it("keeps its real size from across the street (third person)", function()
    local list, n = tris(flash(), 0, BESIDE)
    local widest = 0
    eachVertex(list, n, function(p) widest = math.max(widest, B.len(B.sub(p, MUZZLE))) end)
    expect(widest > MF.SPIKE_LEN_M[1]).toBeTruthy()
    expect(widest < 0.3).toBeTruthy()
  end)

  it("adds a short tongue along the shot when seen from the side, none when seen from behind", function()
    local function reach(cam)
      local list, n = tris(flash(), 0, cam)
      local far = 0
      eachVertex(list, n, function(p) far = math.max(far, B.dot(B.sub(p, MUZZLE), SHOT)) end)
      return far
    end
    expect(reach(BESIDE) > MF.SPIKE_LEN_M[2]).toBeTruthy()
    expect(reach(v(0, -3, 1)) < 1e-6).toBeTruthy()
  end)

  it("lasts about 60 ms (four frames at 70 fps), shrinking and cooling, then is gone", function()
    expect(MF.LIFE_S >= 0.05 and MF.LIFE_S <= 0.07).toBeTruthy()
    local f = flash()
    local function radius(age)
      local list, n = tris(f, age, BESIDE)
      local r = 0
      eachVertex(list, n, function(p) r = math.max(r, offAxis(p, BESIDE)) end)
      return r, list, n
    end
    local r0, first = radius(0)
    local r1, late = radius(MF.LIFE_S * 0.8)
    expect(r1 < r0).toBeTruthy()
    expect(first[1].colour ~= late[1].colour).toBeTruthy()
    local _, n = tris(f, MF.LIFE_S, BESIDE)
    expect(n).toBe(0)
    _, n = tris(f, -0.01, BESIDE)
    expect(n).toBe(0)
  end)

  it("only uses its own constant colour tables (the draw call caches colours by table)", function()
    local known = {}
    for _, c in pairs(MF.COLOURS) do known[c] = true end
    for _, age in ipairs({ 0, MF.LIFE_S * 0.8 }) do
      local list, n = tris(flash(), age, BESIDE)
      for i = 1, n do expect(known[list[i].colour]).toBe(true) end
    end
  end)

  it("reuses the output list and reports how many triangles are valid", function()
    local out = {}
    local n1 = MF.build(flash(), 0, BESIDE, out)
    local first = out[1]
    local n2 = MF.build(flash(), 0, v(0, -3, 1), out)
    expect(out[1]).toBe(first) -- same table, refilled
    expect(n2 < n1).toBeTruthy() -- no tongue from behind
  end)

  it("still draws without a camera position or with the eye on the muzzle", function()
    for _, cam in ipairs({ false, MUZZLE }) do
      local list, n = tris(flash(), 0, cam or nil)
      expect(n > 0).toBeTruthy()
      eachVertex(list, n, function(p)
        expect(p.x == p.x and p.y == p.y and p.z == p.z).toBeTruthy() -- no NaN
      end)
    end
  end)

  it("handles a shot straight up", function()
    local list, n = tris(flash({ dir = v(0, 0, 1) }), 0, v(0, 0, -2))
    expect(n > 0).toBeTruthy()
    eachVertex(list, n, function(p) expect(p.x == p.x and p.z == p.z).toBeTruthy() end)
  end)
end)

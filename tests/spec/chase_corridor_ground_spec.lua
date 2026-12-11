-- pog_chase_corridor.groundRoom: ditches, steep drops and banks beside the suspect's tracks narrow the room a
-- unit may use there (ground sampled with downward rays; here a height function stands in for them).
local load = require("modfile")
local Fake = require("fake_engine")

local Cor
before_each(function()
  Fake.uninstall()
  Fake.install()
  Cor = load("lua/ge/extensions/pog/chase/corridor.lua")
end)

-- A straight corridor along +x (y = 0), a point every 6 m from x = 0 to x = 120, 3 m of room each side.
local function straight(room)
  local flat = {}
  for x = 0, 120, 6 do
    local n = #flat
    flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = x, 0, 0.5, room or 3, room or 3, 20
  end
  return flat
end

local function at(flat, x)
  for i = 1, #flat, 6 do
    if flat[i] == x then return flat[i + 3], flat[i + 4] end
  end
end

-- Counts the rays a height function answers.
local function counted(h)
  local calls = { n = 0 }
  return function(x, y, z)
    calls.n = calls.n + 1
    return h(x, y, z)
  end, calls
end

describe("groundRoom", function()
  it("leaves the room alone on flat or gently sloping ground", function()
    local flat = straight()
    expect(Cor.groundRoom(flat, function() return 0 end, 200)).toBe(0)
    expect(Cor.groundRoom(flat, function(_, y) return 0.2 * y end, 200)).toBe(0) -- a 1 in 5 side slope
    for x = 0, 120, 6 do
      local l, r = at(flat, x)
      expect(l).toBe(3)
      expect(r).toBe(3)
    end
  end)

  it("keeps a unit off a ditch on the left from 2 m out, where the ditch is", function()
    local flat = straight()
    local ditch = function(x, y)
      if y > 2 and x >= 30 and x <= 60 then return -1.5 end
      return 0
    end
    expect(Cor.groundRoom(flat, ditch, 200)).toBe(6) -- x = 30, 36, ..., 60
    local l, r = at(flat, 42)
    expect(l).toBe(1.5) -- half its room: the ground there is still level
    expect(r).toBe(3)
    l = at(flat, 24)
    expect(l).toBe(3)
    l = at(flat, 66)
    expect(l).toBe(3)
  end)

  it("all but closes a side that drops away right beside the tracks", function()
    local flat = straight()
    local drop = function(_, y)
      if y < -1 then return -3 end
      return 0
    end
    Cor.groundRoom(flat, drop, 200)
    local l, r = at(flat, 60)
    expect(l).toBe(3)
    expect(r).toBe(Cor.GROUND_MIN_ROOM_M)
  end)

  it("treats a steep bank like a wall", function()
    local flat = straight()
    Cor.groundRoom(flat, function(_, y) return y > 2 and 2.5 or 0 end, 200)
    local l = at(flat, 60)
    expect(l).toBe(1.5)
  end)

  it("takes no ground under a side ray (a cliff edge, water) as a drop, and no answer as nothing known", function()
    local flat = straight()
    Cor.groundRoom(flat, function(_, y) if y > 1 then return false end return 0 end, 200)
    expect(at(flat, 60)).toBe(Cor.GROUND_MIN_ROOM_M)
    flat = straight()
    expect(Cor.groundRoom(flat, function(_, y) if y ~= 0 then return nil end return 0 end, 200)).toBe(0)
    flat = straight()
    expect(Cor.groundRoom(flat, function(_, y) if y == 0 then return nil end return -5 end, 200)).toBe(0)
  end)

  it("skips a point whose centre ray stopped above the tracks (a branch over them, not the ground)", function()
    local flat = straight()
    expect(Cor.groundRoom(flat, function(x, y) if y == 0 and x == 60 then return 2.5 end return -3 end, 200))
      .toBe(0)
    flat = straight()
    expect(Cor.groundRoom(flat, function(_, y) if y == 0 then return 0 end return -3 end, 200)).toBe(21)
  end)

  it("samples only the stretch ahead it is asked for, with five rays a point", function()
    local flat = straight()
    local ground, calls = counted(function() return 0 end)
    Cor.groundRoom(flat, ground, 30) -- x = 0 .. 30: six points
    expect(calls.n).toBe(6 * 5)
  end)

  it("never widens a side that is narrower than the least it leaves", function()
    local flat = straight(0.8)
    Cor.groundRoom(flat, function(_, y) return y > 0.3 and -3 or 0 end, 200)
    expect(at(flat, 60)).toBe(0.8)
  end)

  it("follows the corridor's direction at each point", function()
    -- Along +y now: the left side is -x.
    local flat = {}
    for y = 0, 60, 6 do
      local n = #flat
      flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = 0, y, 0, 3, 3, 20
    end
    Cor.groundRoom(flat, function(x) return x < -2 and -2 or 0 end, 200)
    expect(flat[4 + 6 * 5]).toBe(1.5)
    expect(flat[5 + 6 * 5]).toBe(3)
  end)
end)

local P = require("modfile")("lua/ge/extensions/pog/chase/perception.lua")

local function unit(x, y, dx, dy)
  return { pos = { x = x, y = y, z = 0 }, dir = { x = dx or 1, y = dy or 0 }, vel = { x = 0, y = 0 } }
end
local function car(x, y, vx, vy)
  return { pos = { x = x, y = y, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = vx or 0, y = vy or 0 } }
end
local clear = function() return nil end
local wall = function() return 3 end

describe("eyes", function()
  it("sees ahead within range and line of sight", function()
    expect(P.visibleNow(unit(0, 0), car(100, 10), { ray = clear })).toBe(true)
    expect(select(2, P.visibleNow(unit(0, 0), car(500, 0), { ray = clear }))).toBe("range")
    expect(select(2, P.visibleNow(unit(0, 0), car(-100, 0), { ray = clear }))).toBe("cone")
    expect(P.visibleNow(unit(0, 0), car(-10, 0), { ray = clear })).toBe(true) -- awareness radius
    expect(select(2, P.visibleNow(unit(0, 0), car(100, 0), { ray = wall }))).toBe("blocked")
  end)

  it("counts one clear ray of the two", function()
    local n = 0
    local half = function() n = n + 1; return n == 1 and 2 or nil end
    expect(P.visibleNow(unit(0, 0), car(50, 0), { ray = half })).toBe(true)
  end)

  it("sees less far at night, and less still with the suspect's lights off", function()
    local target = car(120, 0)
    expect(P.visibleNow(unit(0, 0), target, { ray = clear, night = true })).toBe(true)
    expect(P.visibleNow(unit(0, 0), target, { ray = clear, night = true, targetLightsOff = true })).toBe(false)
  end)

  it("acquires and loses with hysteresis", function()
    local eye = P.newEye()
    local u, c = unit(0, 0), car(50, 0)
    expect(P.look(eye, 0.2, u, c, { ray = clear })).toBe(false)
    expect(P.look(eye, 0.2, u, c, { ray = clear })).toBe(true)
    expect(P.look(eye, 0.5, u, c, { ray = wall })).toBe(true) -- one blocked moment is not a loss
    expect(P.look(eye, 0.8, u, c, { ray = wall })).toBe(false)
    expect(eye.lastReason).toBe("blocked")
  end)
end)

describe("radar", function()
  it("reads a moving car ahead or behind within the beam", function()
    local r = P.radar(unit(0, 0), car(150, 5, 30, 0), { ray = clear })
    expect(r.speed).toBeNear(30, 1e-9)
    expect(P.radar(unit(0, 0), car(-150, 5, 30, 0), { ray = clear }) ~= nil).toBe(true)
    expect(P.radar(unit(0, 0), car(0, 150, 30, 0), { ray = clear })).toBeNil()   -- off to the side
    expect(P.radar(unit(0, 0), car(400, 0, 30, 0), { ray = clear })).toBeNil()   -- out of range
    expect(P.radar(unit(0, 0), car(100, 0, 1, 0), { ray = clear })).toBeNil()    -- too slow
    expect(P.radar(unit(0, 0), car(100, 0, 30, 0), { ray = wall })).toBeNil()    -- blocked
  end)
end)

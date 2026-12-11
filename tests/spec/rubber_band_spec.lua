-- pog_lib/rubber_band: hidden help for a cop that has fallen far behind (Greyson 2026-12-11: "medium rubber
-- banding with setting to adjust ingame").

local RB = require("modfile")("lua/common/pog_lib/rubber_band.lua")

local function car(over)
  local c = { fx = 1, fy = 0, fz = 0, ux = 0, uy = 0, uz = 1, throttle = 1, brake = 0, speed = 30, maxSpeed = 80,
    airborne = false }
  for k, v in pairs(over or {}) do c[k] = v end
  return c
end

describe("rubber_band.boost", function()
  it("is nothing for a cop close behind and grows to the strength far behind", function()
    expect(RB.boost(30, 0.5)).toBe(0)
    expect(RB.boost(RB.START_M, 0.5)).toBe(0)
    local mid = RB.boost((RB.START_M + RB.FULL_M) / 2, 0.5)
    expect(mid > 0.2 and mid < 0.3).toBe(true)
    expect(RB.boost(RB.FULL_M, 0.5)).toBe(0.5)
    expect(RB.boost(1000, 0.5)).toBe(0.5)
  end)

  it("is off at strength 0 and never more than 1", function()
    expect(RB.boost(1000, 0)).toBe(0)
    expect(RB.boost(1000, 3)).toBe(1)
    expect(RB.boost(1000, nil)).toBe(0)
    expect(RB.boost(0 / 0, 0.5)).toBe(0)
  end)
end)

describe("rubber_band.accel", function()
  it("pushes forward with the throttle and down into the road", function()
    local a = RB.accel(0.5, car())
    expect(a.x).toBeNear(0.5 * RB.POWER_MPS2, 1e-6)
    expect(a.y).toBeNear(0, 1e-6)
    expect(a.z).toBeNear(-0.5 * RB.DOWNFORCE_G * RB.G, 1e-6)
  end)

  it("adds no power off the throttle, on the brake, at top speed or backwards; downforce stays", function()
    for _, over in ipairs({ { throttle = 0.2 }, { brake = 0.3 }, { speed = 79.5 }, { speed = -3 } }) do
      local a = RB.accel(1, car(over))
      expect(a.x).toBeNear(0, 1e-6)
      expect(a.z < 0).toBe(true)
    end
  end)

  it("follows the car: down is the car's own floor", function()
    local a = RB.accel(1, car({ fx = 0, fy = 1, ux = 0.2, uy = 0, uz = 0.98, throttle = 0 }))
    expect(a.x < 0).toBe(true) -- along -up
    expect(a.y).toBeNear(0, 1e-6)
  end)

  it("gives nothing in the air or without boost", function()
    expect(RB.accel(1, car({ airborne = true }))).toBeNil()
    expect(RB.accel(0, car())).toBeNil()
  end)
end)

describe("rubber_band.gripGain", function()
  it("is what the race driver may plan on: most of the extra load becomes grip", function()
    expect(RB.gripGain(0)).toBe(1)
    local g = RB.gripGain(0.5)
    expect(g).toBeNear(1 + 0.5 * RB.DOWNFORCE_G * RB.LOAD_SENSITIVITY, 1e-6)
    expect(g > 1.05 and g < 1.2).toBe(true)
  end)
end)

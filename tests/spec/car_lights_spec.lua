-- pog_lib/car_lights and the vehicle extension pog_lights: blackout, strobes, dazzle.
local L = require("pog_lib/car_lights")
local load = require("modfile")

local function v(x, y) return { x = x, y = y, z = 0 } end

describe("car lights: blackout", function()
  it("turns every outside light value off, brake lights included, and leaves the rest", function()
    local values = { lowbeam = true, highbeam = 1, brakelights = 1, reverse = true, brake = 0.8, rpm = 3000 }
    L.blackout(values)
    expect(values.lowbeam).toBe(0)
    expect(values.highbeam).toBe(0)
    expect(values.brakelights).toBe(0)
    expect(values.brakelight_signal_L).toBe(0)
    expect(values.reverse).toBe(0)
    expect(values.brake).toBe(0.8)
    expect(values.rpm).toBe(3000)
  end)
end)

describe("car lights: strobes", function()
  it("flashes the left side three times, then the right side", function()
    local seen, last = {}, nil
    for i = 0, 1000 do
      local p = L.phase(i * 0.001)
      if p and p ~= last then seen[#seen + 1] = p end
      last = p
    end
    expect(table.concat(seen, "", 1, 6)).toBe("LLLRRR")
  end)

  it("drives brake and reverse lights for rear strobes and adds headlights for all", function()
    local values = {}
    L.strobe(values, 0.01, "rear")
    expect(values.brakelight_signal_L).toBe(1)
    expect(values.brakelight_signal_R).toBe(0)
    expect(values.brakelights).toBe(1)
    expect(values.reverse_wigwag_R).toBe(1)
    expect(values.highbeam).toBeNil()
    L.strobe(values, 0.01, "all")
    expect(values.highbeam).toBe(1)
    L.strobe(values, 0.05, "rear") -- between flashes
    expect(values.brakelights).toBe(0)
  end)

  it("ignores unknown modes", function()
    local values = { brakelights = 1 }
    L.strobe(values, 0.01, "disco")
    expect(values.brakelights).toBe(1)
  end)
end)

describe("car lights: dazzle", function()
  local me = { pos = v(0, 0), dir = v(0, 1) }

  it("bothers a police driver close behind who looks at you, mildly", function()
    local d = L.dazzle(me, { pos = v(0, -20), dir = v(0, 1) }, "rear")
    expect(d > 0).toBe(true)
    expect(d <= L.DAZZLE_MAX).toBe(true)
    expect(L.dazzle(me, { pos = v(0, -10), dir = v(0, 1) }, "rear") > d).toBe(true)
  end)

  it("has no effect far away, off to the side, facing away, or with strobes off", function()
    expect(L.dazzle(me, { pos = v(0, -200), dir = v(0, 1) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(30, 0), dir = v(-1, 0) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(0, -20), dir = v(0, -1) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(0, -20), dir = v(0, 1) }, nil)).toBe(0)
  end)

  it("reaches units ahead only with the all-round strobes", function()
    local ahead = { pos = v(0, 30), dir = v(0, -1) }
    expect(L.dazzle(me, ahead, "rear")).toBe(0)
    expect(L.dazzle(me, ahead, "all") > 0).toBe(true)
  end)
end)

describe("vehicle extension pog_lights", function()
  local ext
  before_each(function()
    _G.electrics = { values = { lowbeam = true, brakelights = 1, brake = 1 } }
    ext = load("lua/vehicle/extensions/pog/lights.lua")
  end)

  it("does nothing until told", function()
    ext.updateGFX(0.016)
    expect(electrics.values.lowbeam).toBe(true)
  end)

  it("blacks out every frame and blackout wins over strobes", function()
    ext.set({ blackout = true, strobe = "rear" })
    ext.updateGFX(0.016)
    expect(electrics.values.lowbeam).toBe(0)
    expect(electrics.values.brakelights).toBe(0)
    expect(ext.state().strobe).toBe("rear")
  end)

  it("runs the strobe pattern and stops when cleared", function()
    ext.set({ strobe = "rear" })
    ext.updateGFX(0.01)
    expect(electrics.values.brakelight_signal_L).toBe(1)
    ext.set({})
    _G.electrics.values.brakelights = 1
    ext.updateGFX(0.01)
    expect(electrics.values.brakelights).toBe(1)
  end)
end)

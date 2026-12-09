-- pog_lib/runflat and the vehicle extension pog_runflat.
local R = require("pog_lib/runflat")
local load = require("modfile")

local PSI = R.PSI

describe("runflat: tyre model", function()
  it("does nothing while the tyre is healthy", function()
    local t = R.newTire(32 * PSI)
    expect(R.tick(t, 31 * PSI, 20, 0.1)).toBeNil()
    expect(t.running).toBe(false)
  end)

  it("holds half the normal pressure once the tyre loses air", function()
    local t = R.newTire(32 * PSI)
    local action, gauge = R.tick(t, 2 * PSI, 20, 0.1)
    expect(action).toBe("hold")
    expect(gauge).toBeNear(16 * PSI, 1e-6)
    expect(t.running).toBe(true)
    expect(R.left(t)).toBeNear(R.BUDGET_M - 2, 1e-6)
  end)

  it("lets the tyre go flat after its distance, faster when driven hard", function()
    local slow, fast = R.newTire(32 * PSI), R.newTire(32 * PSI)
    R.tick(slow, 0, 20, 0)
    R.tick(fast, 0, 40, 0)
    local slowSteps, fastSteps = 0, 0
    while not slow.spent do R.tick(slow, 16 * PSI, 20, 1); slowSteps = slowSteps + 1 end
    while not fast.spent do R.tick(fast, 16 * PSI, 40, 1); fastSteps = fastSteps + 1 end
    expect(slowSteps).toBe(800)          -- 16 km at 20 m/s
    expect(fastSteps).toBe(200)          -- 16 km at 40 m/s, counted double
    expect(R.tick(slow, 0, 20, 1)).toBeNil()
  end)

  it("learns the normal pressure while healthy and ignores bad readings", function()
    local t = R.newTire(0)
    expect(R.tick(t, 0, 10, 0.1)).toBeNil() -- nothing known yet
    R.observe(t, 30 * PSI)
    expect(R.tick(t, 10 * PSI, 10, 0.1)).toBe("hold")
    R.observe(t, 50 * PSI)                  -- running: no longer learns
    expect(t.nominal).toBeNear(30 * PSI, 1e-6)
  end)
end)

describe("vehicle extension pog_runflat", function()
  local ext, pressure, sets, msgs

  before_each(function()
    pressure, sets, msgs = { [7] = R.ATMOSPHERE + 32 * PSI }, {}, {}
    _G.v = { data = { pressureGroups = { tireFL = 7 } } }
    _G.wheels = { wheels = { [0] = { name = "FL", pressureGroup = "tireFL",
      startingPressure = R.ATMOSPHERE + 32 * PSI } } }
    _G.electrics = { values = { airspeed = 20 } }
    _G.obj = {
      getGroupPressure = function(_, g) return pressure[g] end,
      setGroupPressure = function(_, g, p) pressure[g] = p; sets[#sets + 1] = p end,
    }
    _G.guihooks = { message = function(text) msgs[#msgs + 1] = text end }
    ext = load("lua/vehicle/extensions/pog/runflat.lua")
  end)

  it("is off until set", function()
    pressure[7] = R.ATMOSPHERE
    ext.updateGFX(0.02)
    expect(#sets).toBe(0)
  end)

  it("holds a punctured tyre at half pressure and says so once", function()
    ext.set(true)
    ext.updateGFX(0.02)
    expect(#sets).toBe(0)
    pressure[7] = R.ATMOSPHERE + 0.1 * PSI -- vanilla deflateTire
    ext.updateGFX(0.02)
    ext.updateGFX(0.02)
    expect(pressure[7]).toBeNear(R.ATMOSPHERE + 16 * PSI, 1e-6)
    expect(#msgs).toBe(1)
    expect(msgs[1]).toContain("FL")
    expect(ext.status().saves).toBe(1)
  end)

  it("forgets its tyres on a reset and when switched off", function()
    ext.set(true)
    pressure[7] = R.ATMOSPHERE
    ext.updateGFX(0.02)
    ext.onReset()
    expect(#ext.status().tires).toBe(0)
    ext.set(false)
    pressure[7] = R.ATMOSPHERE
    local n = #sets
    ext.updateGFX(0.02)
    expect(#sets).toBe(n)
  end)
end)

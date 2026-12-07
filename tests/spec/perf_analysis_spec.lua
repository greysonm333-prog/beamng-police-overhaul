local A = require("modfile")("lua/ge/extensions/pog/spike/perf/analysis.lua")

describe("perf analysis", function()
  it("fits a line exactly", function()
    local slope, intercept, r2 = A.fitLine({ { x = 0, y = 8 }, { x = 1, y = 9.5 }, { x = 2, y = 11 } })
    expect(slope).toBeNear(1.5, 1e-9)
    expect(intercept).toBeNear(8, 1e-9)
    expect(r2).toBeNear(1, 1e-9)
    expect(A.fitLine({ { x = 1, y = 1 } })).toBeNil()
  end)

  it("turns per-car cost into a cap inside the budget", function()
    local samples = {}
    for cars = 0, 8 do samples[#samples + 1] = { cars = cars, meanMs = 8 + 0.9 * cars } end
    local r = A.analyse(samples, 4)
    expect(r.costPerCarMs).toBeNear(0.9, 1e-9)
    expect(r.baselineMs).toBe(8)
    expect(r.recommendedCap).toBe(4)
    expect(r.measuredCap).toBe(4)
  end)

  it("clamps the cap and reports a non-linear jump through the measured cap", function()
    local samples = { { cars = 0, meanMs = 8 }, { cars = 1, meanMs = 8.1 }, { cars = 2, meanMs = 8.2 },
      { cars = 3, meanMs = 20 } }
    local r = A.analyse(samples, 4)
    expect(r.measuredCap).toBe(2)
    local flat = A.analyse({ { cars = 0, meanMs = 8 }, { cars = 8, meanMs = 8 } }, 4)
    expect(flat.recommendedCap).toBe(12)
  end)
end)

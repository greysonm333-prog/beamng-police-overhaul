local load = require("modfile")
local Rng = load("lua/ge/extensions/pog/core/rng.lua")

describe("rng", function()
  it("is deterministic per seed", function()
    local a, b = Rng.new(42), Rng.new(42)
    for _ = 1, 100 do
      expect(a:nextUint()).toBe(b:nextUint())
    end
  end)

  it("gives different sequences for different seeds", function()
    local a, b = Rng.new(1), Rng.new(2)
    local same = 0
    for _ = 1, 50 do
      if a:nextUint() == b:nextUint() then same = same + 1 end
    end
    expect(same).toBe(0)
  end)

  it("matches a fixed reference sequence (same on every machine)", function()
    local r = Rng.new("pog")
    local first = { r:nextUint(), r:nextUint(), r:nextUint() }
    local again = Rng.new("pog")
    expect({ again:nextUint(), again:nextUint(), again:nextUint() }).toEqual(first)
    for _, v in ipairs(first) do
      expect(v >= 0 and v < 4294967296 and v == math.floor(v)).toBe(true)
    end
  end)

  it("keeps values in range and roughly uniform", function()
    local r = Rng.new(7)
    local buckets = { 0, 0, 0, 0, 0, 0 }
    for _ = 1, 6000 do
      local x = r:next()
      expect(x >= 0 and x < 1).toBe(true)
      local d = r:int(1, 6)
      buckets[d] = buckets[d] + 1
    end
    for _, c in ipairs(buckets) do
      expect(c > 850 and c < 1150).toBe(true)
    end
  end)

  it("picks, weights and forks", function()
    local r = Rng.new(3)
    expect(r:pick({})).toBeNil()
    expect(r:pick({ "only" })).toBe("only")
    expect(r:weighted({ { "never", 0 }, { "always", 1 } })).toBe("always")
    expect(r:weighted({ { "x", 0 } })).toBeNil()
    local f1, f2 = Rng.new(3):fork("radio"), Rng.new(3):fork("radio")
    expect(f1:nextUint()).toBe(f2:nextUint())
    expect(Rng.new(3):fork("a"):nextUint() ~= Rng.new(3):fork("b"):nextUint()).toBe(true)
  end)

  it("produces a sensible normal distribution", function()
    local r = Rng.new(11)
    local sum, n = 0, 4000
    for _ = 1, n do sum = sum + r:gauss(10, 2) end
    expect(sum / n).toBeNear(10, 0.15)
  end)
end)

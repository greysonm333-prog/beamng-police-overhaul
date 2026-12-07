local probe = require("modfile")("lua/ge/extensions/pog/core/probe.lua")

describe("resolve", function()
  local root = { a = { b = { c = 42 } }, f = function() return 1 end }

  it("walks dotted paths", function()
    expect(probe.resolve("a.b.c", root)).toBe(42)
  end)

  it("returns nil for missing segments", function()
    expect(probe.resolve("a.x.c", root)).toBeNil()
    expect(probe.resolve("zzz", root)).toBeNil()
  end)

  it("rejects empty or non-string paths", function()
    expect(probe.resolve("", root)).toBeNil()
    expect(probe.resolve(nil, root)).toBeNil()
  end)

  it("survives an __index that throws", function()
    local hostile = setmetatable({}, { __index = function() error("boom") end })
    expect(probe.resolve("x.y", { x = hostile })).toBeNil()
  end)
end)

describe("describe", function()
  it("reports presence and kind", function()
    local root = { t = {}, n = 3 }
    expect(probe.describe("t", root)).toEqual({ path = "t", present = true, kind = "table" })
    expect(probe.describe("q", root)).toEqual({ path = "q", present = false, kind = "missing" })
    expect(#probe.describeAll({ "t", "n", "q" }, root)).toBe(3)
  end)
end)

describe("call", function()
  it("captures success and the first return value", function()
    expect(probe.call(function(a, b) return a + b end, 2, 3)).toEqual({ ok = true, value = 5 })
  end)

  it("captures errors as strings", function()
    local r = probe.call(function() error("nope", 0) end)
    expect(r.ok).toBe(false)
    expect(r.error).toBe("nope")
  end)

  it("rejects non-functions", function()
    expect(probe.call(7).ok).toBe(false)
  end)

  it("callMethod passes the object as self", function()
    _G.__probeTestObj = { v = 9, get = function(self) return self.v end }
    expect(probe.callMethod("__probeTestObj", "get")).toEqual({ ok = true, value = 9 })
    expect(probe.callMethod("__probeTestObj", "missing").ok).toBe(false)
    expect(probe.callMethod("__noSuchObject", "get").ok).toBe(false)
    _G.__probeTestObj = nil
  end)
end)

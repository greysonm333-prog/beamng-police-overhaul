local load = require("modfile")
local config = load("lua/ge/extensions/pog/core/config.lua")

local file, written, emitted, warnings
before_each(function()
  config.clear()
  file, written, emitted, warnings = nil, nil, {}, {}
  config.setIo(function() return file end, function(_, data) written = data; return true end)
  _G.pog_core_events = { emit = function(name, p) emitted[#emitted + 1] = { name, p } end }
  _G.pog_core_log = { warn = function(_, fmt, ...) warnings[#warnings + 1] = string.format(fmt, ...) end }
end)

describe("define and get", function()
  it("returns defaults", function()
    config.define("pool.size", { type = "integer", default = 6, min = 0, max = 12 })
    expect(config.get("pool.size")).toBe(6)
  end)

  it("rejects an invalid default", function()
    expect(function() config.define("x", { type = "integer", default = 1.5 }) end).toThrow()
    expect(function() config.define("y", { type = "enum", default = "a" }) end).toThrow()
  end)

  it("raises on an undefined key", function()
    expect(function() config.get("nope") end).toThrow()
  end)
end)

describe("set", function()
  before_each(function()
    config.define("pool.size", { type = "integer", default = 6, min = 0, max = 12 })
    config.define("units", { type = "enum", default = "mph", values = { "mph", "kmh" } })
    config.define("on", { type = "boolean", default = true })
    config.define("ratio", { type = "number", default = 0.5, min = 0, max = 1 })
  end)

  it("validates type, range and enum values with readable reasons", function()
    local ok, err = config.set("pool.size", 99)
    expect(ok).toBe(false)
    expect(err).toContain("above the maximum 12")
    err = select(2, config.set("pool.size", 2.5))
    expect(err).toContain("whole number")
    err = select(2, config.set("units", "furlongs"))
    expect(err).toContain("not one of")
    err = select(2, config.set("on", "yes"))
    expect(err).toContain("true or false")
    err = select(2, config.set("ratio", 0 / 0))
    expect(err).toContain("expected a number")
    expect(config.set("missing", 1)).toBe(false)
  end)

  it("emits config.changed only when the value changes", function()
    expect(config.set("pool.size", 4)).toBe(true)
    expect(config.set("pool.size", 4)).toBe(true)
    expect(#emitted).toBe(1)
    expect(emitted[1][2]).toEqual({ key = "pool.size", value = 4, old = 6 })
  end)

  it("saves only overrides, and only when dirty", function()
    expect(config.save()).toBe(true)
    expect(written).toBeNil()
    config.set("units", "kmh")
    config.save()
    expect(written).toEqual({ version = 1, values = { units = "kmh" } })
    expect(config.isDirty()).toBe(false)
  end)

  it("resets to the default", function()
    config.set("ratio", 0.9)
    config.reset("ratio")
    expect(config.get("ratio")).toBe(0.5)
  end)
end)

describe("load", function()
  it("applies valid saved values and warns about invalid ones", function()
    config.define("pool.size", { type = "integer", default = 6, min = 0, max = 12 })
    file = { version = 1, values = { ["pool.size"] = 50 } }
    config.load()
    expect(config.get("pool.size")).toBe(6)
    expect(warnings[1]).toContain("above the maximum")
    file = { version = 1, values = { ["pool.size"] = 3 } }
    config.load()
    expect(config.get("pool.size")).toBe(3)
  end)

  it("holds values for keys defined later", function()
    file = { version = 1, values = { ["dragy.units"] = "kmh" } }
    config.load()
    expect(config.overrides()["dragy.units"]).toBe("kmh")
    config.define("dragy.units", { type = "enum", default = "mph", values = { "mph", "kmh" } })
    expect(config.get("dragy.units")).toBe("kmh")
  end)

  it("treats a malformed file as defaults", function()
    config.define("on", { type = "boolean", default = true })
    file = { nonsense = true }
    expect(config.load()).toBe(false)
    expect(config.get("on")).toBe(true)
  end)

  it("lists every setting for the UI", function()
    config.defineAll({ b = { type = "boolean", default = false }, a = { type = "string", default = "x" } })
    local d = config.describe()
    expect(d[1].key).toBe("a")
    expect(d[2].value).toBe(false)
  end)
end)

local configs = require("modfile")("lua/ge/extensions/pog/spike/spawn/configs.lua")

local RAW = {
  configs = {
    {
      model_key = "fullsize", key = "police", Name = "Police Interceptor",
      aggregates = { ["Config Type"] = { Police = true } },
    },
    { model_key = "fullsize", key = "base", Name = "Base", ["Config Type"] = "Factory" },
    { model_key = "bastion", key = "pursuit_m", Name = "Pursuit Special" },
    { model_key = "pickup", key = "d15", Name = "D15", ["Config Type"] = "Factory" },
    { model_key = "midsize", key = "sheriff", ["Config Type"] = "Police" },
    { key = "orphan" },
    "not a table",
  },
  filters = {},
}

describe("spawn configs: normalize", function()
  it("reads entries from {configs = ...}, sorted, skipping incomplete ones", function()
    local list = configs.normalizeConfigList(RAW)
    expect(#list).toBe(5)
    expect(list[1].model).toBe("bastion")
    expect(list[2].config).toBe("base")
    expect(list[3].config).toBe("police")
    expect(list[3].configType).toBe("Police")
  end)

  it("accepts a bare table and non-tables", function()
    local list = configs.normalizeConfigList({ x = { model = "m", config = "c" } })
    expect(#list).toBe(1)
    expect(list[1].name).toBe("c")
    expect(configs.normalizeConfigList(nil)).toEqual({})
  end)
end)

describe("spawn configs: police discovery", function()
  local police = configs.findPoliceConfigs(configs.normalizeConfigList(RAW))

  it("finds configs by Config Type and by name keywords", function()
    expect(#police).toBe(3)
    local reasons = {}
    for _, e in ipairs(police) do
      reasons[e.model .. "/" .. e.config] = e.reason
    end
    expect(reasons["fullsize/police"]).toBe("configType")
    expect(reasons["midsize/sheriff"]).toBe("configType")
    expect(reasons["bastion/pursuit_m"]).toBe("name")
  end)

  it("chooses an override, then stock fullsize/police, then a tagged config", function()
    expect(configs.chooseConfig(police, "bastion/pursuit_m").source).toBe("override")
    local stock = configs.chooseConfig(police, nil)
    expect(stock.source).toBe("stockPreferred")
    expect(stock.model).toBe("fullsize")
    local noStock = { police[1], police[3] } -- bastion (name), midsize (configType)
    expect(configs.chooseConfig(noStock, "bad override!").model).toBe("midsize")
    expect(configs.chooseConfig({ police[1] }).source).toBe("nameMatch")
    local fallback = configs.chooseConfig({})
    expect(fallback.source).toBe("fallbackUnverified")
  end)

  it("parses overrides strictly", function()
    expect(configs.parseOverride("fullsize/police")).toEqual({ model = "fullsize", config = "police" })
    expect(configs.parseOverride("fullsize")).toBeNil()
    expect(configs.parseOverride("a/b; os.exit()")).toBeNil()
    expect(configs.parseOverride(42)).toBeNil()
  end)
end)

describe("spawn configs: table utilities", function()
  it("lists function names, safely", function()
    expect(configs.functionNames({ b = function() end, a = function() end, x = 1 })).toEqual({ "a", "b" })
    expect(configs.functionNames(nil)).toEqual({})
  end)

  it("deep-copies plain data, keeping key types and dropping functions", function()
    local src = { strictness = 0.5, scoreLevels = { 100, 500, 2000 }, f = function() end, nested = { on = true } }
    local copy = configs.deepCopy(src)
    expect(copy.scoreLevels[2]).toBe(500)
    expect(copy.f).toBeNil()
    src.scoreLevels[2] = 1
    expect(copy.scoreLevels[2]).toBe(500)
    local cyc = {}
    cyc.self = cyc
    local c2 = configs.deepCopy(cyc)
    expect(c2.self).toBe(c2)
    expect(configs.deepCopy(7)).toBe(7)
  end)

  it("makes JSON-safe scalar copies", function()
    local out = configs.copyScalars({ a = 1, b = 0 / 0, c = math.huge, d = { e = "x", f = { g = 1 } }, h = print }, 1)
    expect(out.a).toBe(1)
    expect(out.b).toBe(tostring(0 / 0))
    expect(out.c).toBe("inf")
    expect(out.d.e).toBe("x")
    expect(out.d.f).toBeNil()
    expect(out.h).toBeNil()
    expect(configs.copyScalars("x")).toBeNil()
  end)
end)

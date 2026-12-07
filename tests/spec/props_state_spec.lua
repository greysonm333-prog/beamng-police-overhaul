local S = require("modfile")("lua/ge/extensions/pog/spike/props/state.lua")

describe("props state: model discovery", function()
  it("recognises spike-strip names case-insensitively", function()
    expect(S.isSpikeName("SpikeStrip_Flex")).toBe(true)
    expect(S.isSpikeName("stinger")).toBe(true)
    expect(S.isSpikeName("pickup")).toBe(false)
    expect(S.isSpikeName(nil)).toBe(false)
  end)

  it("normalises map, array and string model lists", function()
    local fromMap = S.normalizeModelList({ models = { pickup = { Name = "D-Series" }, spikestrip = {} } })
    expect(#fromMap).toBe(2)
    expect(fromMap[1].name).toBe("pickup")
    expect(fromMap[1].info.Name).toBe("D-Series")
    local fromArray = S.normalizeModelList({ { key = "b" }, { model = "a" }, "c", { key = "a" } })
    expect(#fromArray).toBe(3)
    expect(fromArray[1].name).toBe("a")
    expect(fromArray[3].info).toBeNil()
    expect(#S.normalizeModelList(nil)).toBe(0)
    expect(#S.normalizeModelList({ models = 5 })).toBe(0)
  end)

  it("picks spike models by key or display name", function()
    local models = S.normalizeModelList({
      pickup = {}, spikestrip_flex = {}, prop_x = { Name = "Edge Spike Strip" },
    })
    local picked = S.spikeModels(models)
    expect(#picked).toBe(2)
    expect(picked[1].name).toBe("prop_x")
    expect(picked[2].name).toBe("spikestrip_flex")
  end)

  it("extracts model folders and configs from paths", function()
    expect(S.modelFromPath("/vehicles/spikestrip/")).toBe("spikestrip")
    expect(S.modelFromPath("vehicles\\spikestrip\\flex.pc")).toBe("spikestrip")
    expect(S.modelFromPath("/levels/x")).toBeNil()
    expect(S.modelFromPath(nil)).toBeNil()
    local configs = S.configsFromPaths({
      "/vehicles/spikestrip/flex_8m.pc", "/vehicles/spikestrip/flex_4m.pc",
      "/vehicles/spikestrip/flex_4m.pc", "/vehicles/other/x.pc", "/vehicles/spikestrip/info.json",
    }, "spikestrip")
    expect(#configs).toBe(2)
    expect(configs[1]).toEqual({ name = "flex_4m", path = "vehicles/spikestrip/flex_4m.pc" })
  end)

  it("reads configs from model info and merges lists", function()
    local fromInfo = S.configsFromModelInfo({ configs = { edge_40 = {}, flex_4m = {} } }, "spikestrip")
    expect(#fromInfo).toBe(2)
    expect(fromInfo[1].path).toBe("vehicles/spikestrip/edge_40.pc")
    expect(#S.configsFromModelInfo(nil, "x")).toBe(0)
    local merged = S.mergeConfigs({ { name = "flex_4m", path = "a" } }, fromInfo)
    expect(#merged).toBe(2)
    expect(merged[2].path).toBe("a") -- first list wins
    expect(#S.filterConfigs(merged, "EDGE")).toBe(1)
    expect(#S.filterConfigs(merged, "")).toBe(2)
  end)
end)

describe("props state: change detection", function()
  it("diffs numeric and boolean snapshots", function()
    local d = S.diffValues({ a = 1, b = true, c = 5, gone = 1 }, { a = 1.0001, b = false, c = 6, new = 2 })
    local keys = {}
    for _, x in ipairs(d) do keys[#keys + 1] = x.key end
    expect(keys).toEqual({ "b", "c", "gone", "new" })
    expect(d[1].before).toBe(1)
    expect(d[1].after).toBe(0)
  end)

  it("measures extent changes", function()
    local a = { min = { x = 0, y = 0, z = 0 }, max = { x = 1, y = 0.3, z = 0.1 } }
    local b = { min = { x = -2, y = 0, z = 0 }, max = { x = 2, y = 0.3, z = 0.1 } }
    expect(S.extentSize(b).x).toBeNear(4, 1e-9)
    expect(S.extentChange(a, b)).toBeNear(3, 1e-9)
    expect(S.extentChange(a, nil)).toBeNil()
  end)

  it("classifies effects and removes noise", function()
    local diff = { { key = "timer" }, { key = "spikesDeployed" } }
    local clean = S.subtractNoise(diff, { { key = "timer" } })
    expect(#clean).toBe(1)
    local e = S.classifyEffect(clean, 0.1)
    expect(e.changed).toBe(true)
    expect(e.geometryChanged).toBe(false)
    expect(e.keys).toEqual({ "spikesDeployed" })
    local g = S.classifyEffect({}, 1.0)
    expect(g.changed).toBe(true)
    expect(g.geometryChanged).toBe(true)
    expect(S.classifyEffect({}, nil).changed).toBe(false)
  end)
end)

describe("props state: tires", function()
  local before = {
    { name = "FL", fields = { pressure = 30, isTireDeflated = false } },
    { name = "FR", fields = { pressure = 30, isTireDeflated = false } },
  }
  local after = {
    { name = "FL", fields = { pressure = 10, isTireDeflated = true } },
    { name = "FR", fields = { pressure = 30, isTireDeflated = false } },
  }

  it("summarises pressure and deflation", function()
    local s = S.tireSummary(after)
    expect(s.wheelCount).toBe(2)
    expect(s.deflatedCount).toBe(1)
    expect(s.minPressure).toBe(10)
    expect(s.meanPressure).toBeNear(20, 1e-9)
    expect(s.pressureField).toBe("pressure")
    expect(S.tireSummary(nil).wheelCount).toBe(0)
  end)

  it("lists only wheels whose tire fields changed", function()
    local c = S.compareTires(before, after)
    expect(#c).toBe(1)
    expect(c[1].name).toBe("FL")
    expect(#c[1].changes).toBe(2)
  end)

  it("recognises tire field names", function()
    expect(S.isTireField("isTireDeflated")).toBe(true)
    expect(S.isTireField("tirePressure")).toBe(true)
    expect(S.isTireField("angularVelocity")).toBe(false)
  end)

  it("computes simple stats", function()
    local s = S.stats({ 1, 3, "x", 2 })
    expect(s.n).toBe(3)
    expect(s.mean).toBeNear(2, 1e-9)
    expect(s.max).toBe(3)
    expect(S.stats({}).n).toBe(0)
  end)
end)

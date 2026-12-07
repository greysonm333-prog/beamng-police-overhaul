local stats = require("modfile")("lua/ge/extensions/pog/spike/spawn/stats.lua")

local function rep(value, n)
  local out = {}
  for i = 1, n do
    out[i] = value
  end
  return out
end

describe("spawn stats", function()
  it("computes median and nearest-rank percentile", function()
    expect(stats.median({})).toBeNil()
    expect(stats.median({ 3, 1, 2 })).toBe(2)
    expect(stats.median({ 4, 1, 3, 2 })).toBe(2.5)
    expect(stats.percentile({}, 95)).toBeNil()
    expect(stats.percentile({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, 95)).toBe(10)
    expect(stats.percentile({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, 50)).toBe(5)
    expect(stats.percentile({ 5 }, 0)).toBe(5)
  end)

  it("summarises frame times in milliseconds", function()
    local samples = rep(1 / 60, 59)
    samples[#samples + 1] = 0.1
    local s = stats.frameStats(samples)
    expect(s.count).toBe(60)
    expect(s.median).toBeNear(16.67, 0.01)
    expect(s.max).toBeNear(100, 0.01)
    expect(s.excessOverMedian).toBeNear(83.33, 0.01)
    expect(s.hitches).toBe(1)
    expect(stats.frameStats({})).toEqual({ count = 0 })
  end)

  it("compares frame windows before and after an action", function()
    local before = rep(0.016, 60)
    local after = rep(0.016, 60)
    after[1] = 0.050
    after[2] = 0.040
    local c = stats.compareWindows(before, after)
    expect(c.spikeMs).toBeNear(34, 0.01)
    expect(c.spikeFrames).toBe(2)
    local empty = stats.compareWindows({}, after)
    expect(empty.spikeMs).toBeNil()
  end)

  it("finds the first time a trace reaches a threshold", function()
    local trace = { { t = 0, v = 0 }, { t = 0.5, v = 10 }, { t = 1, v = 17 }, { t = 1.5, v = 20 } }
    expect(stats.timeToReach(trace, 16)).toBe(1)
    expect(stats.timeToReach(trace, 0)).toBe(0)
    expect(stats.timeToReach(trace, 30)).toBeNil()
  end)

  it("aggregates spikes, ignoring trials without data", function()
    local agg = stats.aggregateSpikes({ { spikeMs = 10 }, { spikeMs = 30 }, {} })
    expect(agg.trials).toBe(3)
    expect(agg.worstSpikeMs).toBe(30)
    expect(agg.meanSpikeMs).toBe(20)
    local none = stats.aggregateSpikes({})
    expect(none.worstSpikeMs).toBeNil()
    expect(none.meanSpikeMs).toBeNil()
  end)
end)

describe("compareWindows call cost (M0 bug 4)", function()
  it("counts the blocking call even though its frame is not in the after window", function()
    local frames = {}
    for i = 1, 10 do frames[i] = 1 / 60 end
    local r = stats.compareWindows(frames, frames, 650)
    expect(r.spikeMs).toBeNear(650, 0.01)
    expect(r.spikeFromCall).toBe(true)
    expect(stats.compareWindows(frames, frames).spikeFromCall).toBeNil()
  end)
end)

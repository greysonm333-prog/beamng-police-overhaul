-- The runner reads pog_spike_session and spike extensions from globals, as in the game.
_G.pog_spike_session = require("modfile")("lua/ge/extensions/pog/spike/session.lua")
local runner = require("modfile")("lua/ge/extensions/pog/spike/runner.lua")

local written, logs, spikes

local function fakeEngine()
  return {
    log = function(level, message) logs[#logs + 1] = level .. " " .. message end,
    loadExtension = function(name) return spikes[name] end,
    writeJson = function(path, data) written[path] = data return true end,
    gameVersion = function() return "0.40.test" end,
    levelName = function() return "west_coast_usa" end,
    now = function() return "2026-12-06T00:00:00Z" end,
    fileStamp = function() return "20261206-000000" end,
  }
end

describe("runner", function()
  before_each(function()
    written, logs, spikes = {}, {}, {}
    runner.engine = fakeEngine()
    runner.abort()
  end)

  it("runs a synchronous spike and writes its result", function()
    spikes.pog_spike_world = { runSpike = function(ctx) ctx.check("ok", true) ctx.finish() end }
    expect(runner.run("world")).toBe(true)
    local result = written[runner.resultsDir .. "world.json"]
    expect(result.status).toBe("done")
    expect(result.meta.gameVersion).toBe("0.40.test")
    expect(result.meta.level).toBe("west_coast_usa")
  end)

  it("drives asynchronous spikes from onUpdate", function()
    spikes.pog_spike_world = { runSpike = function(ctx) ctx.after(1, function() ctx.finish() end) end }
    runner.run("world")
    expect(runner.status()).toBe("world")
    runner.onUpdate(1.0)
    expect(runner.status()).toBeNil()
    expect(written[runner.resultsDir .. "world.json"].status).toBe("done")
  end)

  it("refuses to start a second spike while one runs", function()
    spikes.pog_spike_world = { runSpike = function() end }
    runner.run("world")
    expect(runner.run("world")).toBe(false)
  end)

  it("records an error for a spike that does not exist", function()
    runner.run("nothing")
    expect(written[runner.resultsDir .. "nothing.json"].status).toBe("error")
  end)

  it("runAll runs every known spike in order", function()
    local order = {}
    for _, name in ipairs(runner.knownSpikes) do
      spikes["pog_spike_" .. name] = {
        runSpike = function(ctx) ctx.after(0.5, function() order[#order + 1] = name ctx.finish() end) end,
      }
    end
    runner.runAll()
    for _ = 1, 20 do runner.onUpdate(0.5) end
    expect(order).toEqual(runner.knownSpikes)
  end)

  it("abort ends the current spike as aborted and clears the queue", function()
    spikes.pog_spike_world = { runSpike = function() end }
    runner.runAll()
    runner.abort()
    expect(written[runner.resultsDir .. "world.json"].status).toBe("aborted")
    expect(runner.status()).toBeNil()
  end)
end)

describe("runner result writing", function()
  before_each(function()
    written, logs, spikes = {}, {}, {}
    runner.engine = fakeEngine()
    runner.abort()
  end)

  it("survives a writer that throws", function()
    runner.engine.writeJson = function() error("disk full") end
    spikes.pog_spike_world = { runSpike = function(ctx) ctx.finish() end }
    runner.run("world")
    local found = false
    for _, line in ipairs(logs) do
      if line:find("disk full", 1, true) then found = true end
    end
    expect(found).toBe(true)
    expect(runner.status()).toBeNil()
  end)
end)

describe("runner keeps every run", function()
  before_each(function()
    written, logs, spikes = {}, {}, {}
    runner.engine = fakeEngine()
    runner.abort()
  end)

  it("writes a timestamped copy next to the latest result", function()
    spikes.pog_spike_world = { runSpike = function(ctx) ctx.finish() end }
    runner.run("world")
    expect(written[runner.resultsDir .. "world.json"].status).toBe("done")
    expect(written[runner.resultsDir .. "world_20261206-000000.json"].status).toBe("done")
  end)
end)

local load = require("modfile")
local Store = load("lua/ge/extensions/pog/dragy/store.lua")

local function setup(overrides)
  local s = {
    model = "sunburst2", configFile = "vehicles/sunburst2/sport_M.pc",
    parts = { sunburst2_engine = "sunburst2_engine_2.0_turbo", sunburst2_turbo = "turbo_stage2", empty = "" },
    vars = { ["$boost"] = 1.2, ["$finaldrive"] = 4.1 },
  }
  for k, v in pairs(overrides or {}) do s[k] = v end
  return s
end

local function slip(results, opts)
  opts = opts or {}
  return { kind = opts.kind or "standing", endReason = "lift", peakMps = 40, rollout = opts.rollout == true,
    results = results }
end

local function res(id, timeS, extra)
  local r = { id = id, label = id, timeS = timeS, distM = 50, gradePct = 0.2, slopeFlag = false, valid = true,
    rankBy = "timeS", standing = true }
  for k, v in pairs(extra or {}) do r[k] = v end
  return r
end

describe("dragy store: setup identity", function()
  it("builds a stable key from the model and a hash of sorted parts and vars", function()
    local a = Store.identify(setup())
    local b = Store.identify(setup({ parts = { empty = "", sunburst2_turbo = "turbo_stage2",
      sunburst2_engine = "sunburst2_engine_2.0_turbo" } }))
    expect(a.key).toBe(b.key)
    expect(a.key:sub(1, 10)).toBe("sunburst2-")
    expect(#a.key).toBe(10 + 16)
    expect(a.name).toBe("sunburst2 sport_M #" .. a.key:sub(11, 14))
    expect(a.model).toBe("sunburst2")
    expect(a.config).toBe("sport_M")
  end)

  it("changes the key when a part or a tuning value changes", function()
    local base = Store.identify(setup()).key
    local s = setup()
    s.parts.sunburst2_turbo = "turbo_stage3"
    expect(Store.identify(s).key ~= base).toBe(true)
    s = setup()
    s.vars["$boost"] = 1.3
    expect(Store.identify(s).key ~= base).toBe(true)
    s = setup()
    s.vars["$extra"] = 0
    expect(Store.identify(s).key ~= base).toBe(true)
  end)

  it("hashes deterministically and ignores non-plain values", function()
    expect(Store.hash("abc")).toBe(Store.hash("abc"))
    expect(Store.hash("abc") ~= Store.hash("abd")).toBe(true)
    expect(#Store.hash("")).toBe(16)
    local s = setup()
    s.parts.weird = { nested = true }
    expect(Store.identify(s).key).toBe(Store.identify(setup()).key)
    expect(Store.canonical({ model = "m", parts = { b = 1, a = 2.5 }, vars = {} })).toBe("m|a=2.5;b=1|")
  end)

  it("names an unreadable setup 'unknown'", function()
    expect(Store.identify(nil).key).toBe("unknown")
    expect(Store.identify({ parts = {} }).key).toBe("unknown")
    local noFile = Store.identify({ model = "pickup" })
    expect(noFile.name).toBe("pickup #" .. noFile.key:sub(8, 11))
  end)
end)

describe("dragy store: bests", function()
  it("records runs and keeps the lowest valid, unflagged result per measurement", function()
    local data = Store.empty()
    local id = Store.identify(setup())
    local rec = Store.record(data, id, slip({ res("0-60mph", 5.0) }), 100)
    expect(rec.newBests["0-60mph"]).toBe(true)
    rec = Store.record(data, id, slip({ res("0-60mph", 5.2) }), 200)
    expect(rec.newBests["0-60mph"]).toBeNil()
    expect(rec.previous["0-60mph"].timeS).toBe(5.0)
    rec = Store.record(data, id, slip({ res("0-60mph", 4.8) }), 300)
    expect(rec.newBests["0-60mph"]).toBe(true)
    expect(Store.bests(data, id.key)["0-60mph"].timeS).toBe(4.8)
    expect(Store.bests(data, id.key)["0-60mph"].at).toBe(300)
    expect(Store.runCount(data, id.key)).toBe(3)
  end)

  it("keeps invalid and slope-flagged results in history but never as bests", function()
    local data = Store.empty()
    local id = Store.identify(setup())
    local rec = Store.record(data, id, slip({ res("0-60mph", 3.0, { valid = false }),
      res("quarter", 9.0, { slopeFlag = true }) }), 1)
    expect(next(rec.newBests)).toBeNil()
    expect(next(Store.bests(data, id.key))).toBeNil()
    expect(#data.setups[id.key].runs[1].results).toBe(2)
    expect(data.setups[id.key].runs[1].results[1].valid).toBe(false)
  end)

  it("ranks braking by distance", function()
    local data = Store.empty()
    local id = Store.identify(setup())
    Store.record(data, id, slip({ res("60-0mph", 3.0, { distM = 40, rankBy = "distM", standing = false }) },
      { kind = "brake" }), 1)
    local rec = Store.record(data, id, slip({ res("60-0mph", 2.9, { distM = 41, rankBy = "distM",
      standing = false }) }, { kind = "brake" }), 2)
    expect(rec.newBests["60-0mph"]).toBeNil()
    rec = Store.record(data, id, slip({ res("60-0mph", 3.1, { distM = 39, rankBy = "distM", standing = false }) },
      { kind = "brake" }), 3)
    expect(rec.newBests["60-0mph"]).toBe(true)
  end)

  it("keeps rollout bests apart from bests without rollout, for standing results only", function()
    local data = Store.empty()
    local id = Store.identify(setup())
    Store.record(data, id, slip({ res("0-60mph", 5.0) }), 1)
    local rec = Store.record(data, id, slip({ res("0-60mph", 4.8), res("60-100mph", 4.0, { standing = false }) },
      { rollout = true }), 2)
    expect(rec.newBests["0-60mph"]).toBe(true) -- first rollout best
    local bests = Store.bests(data, id.key)
    expect(bests["0-60mph"].timeS).toBe(5.0)
    expect(bests["0-60mph@rollout"].timeS).toBe(4.8)
    expect(bests["0-60mph@rollout"].rollout).toBe(true)
    expect(bests["60-100mph"].timeS).toBe(4.0)
    expect(Store.bestFor(data, id.key, { id = "0-60mph", standing = true }, true).timeS).toBe(4.8)
    expect(Store.bestFor(data, id.key, { id = "0-60mph", standing = true }, false).timeS).toBe(5.0)
  end)

  it("keeps setups apart", function()
    local data = Store.empty()
    local a, s = Store.identify(setup()), setup()
    s.vars["$boost"] = 2
    local b = Store.identify(s)
    Store.record(data, a, slip({ res("0-60mph", 5.0) }), 1)
    local rec = Store.record(data, b, slip({ res("0-60mph", 6.0) }), 2)
    expect(rec.newBests["0-60mph"]).toBe(true)
    expect(Store.bests(data, a.key)["0-60mph"].timeS).toBe(5.0)
  end)

  it("bounds history per setup and the number of setups, keeping bests", function()
    local data = Store.empty()
    local id = Store.identify(setup())
    Store.record(data, id, slip({ res("0-60mph", 1.0) }), 0)
    for i = 1, Store.MAX_RUNS_PER_SETUP + 10 do
      Store.record(data, id, slip({ res("0-60mph", 5 + i) }), i)
    end
    expect(Store.runCount(data, id.key)).toBe(Store.MAX_RUNS_PER_SETUP)
    expect(Store.bests(data, id.key)["0-60mph"].timeS).toBe(1.0)
    for i = 1, Store.MAX_SETUPS + 5 do
      Store.record(data, Store.identify({ model = "car" .. i }), slip({ res("0-60mph", 5) }), 1000 + i)
    end
    local n = 0
    for _ in pairs(data.setups) do n = n + 1 end
    expect(n).toBe(Store.MAX_SETUPS)
    expect(data.setups[id.key]).toBeNil() -- least recently used goes first
  end)

  it("survives junk timeslips", function()
    local data = Store.empty()
    local rec = Store.record(data, nil, nil, nil)
    expect(rec.setup.key).toBe("unknown")
    rec = Store.record(data, Store.identify(setup()), { results = { "x", { id = 5 }, res("0-60mph", 0 / 0) } }, 1)
    expect(next(rec.newBests)).toBeNil()
  end)

  it("clears one setup or everything", function()
    local data = Store.empty()
    local a, b = Store.identify(setup()), Store.identify({ model = "pickup" })
    Store.record(data, a, slip({ res("0-60mph", 5.0) }), 1)
    Store.record(data, b, slip({ res("0-60mph", 6.0) }), 1)
    expect(Store.clear(data, a.key)).toBe(true)
    expect(Store.clear(data, a.key)).toBe(false)
    expect(data.setups[b.key]).toBeTruthy()
    expect(Store.clear(data, "*")).toBe(true)
    expect(next(data.setups)).toBeNil()
    expect(Store.clear(nil, "*")).toBe(false)
  end)
end)

describe("dragy store: file", function()
  it("round-trips through the reader and writer", function()
    local files = {}
    local data = Store.empty()
    local id = Store.identify(setup())
    Store.record(data, id, slip({ res("0-60mph", 5.0) }), 1)
    expect(Store.save(data, function(path, t) files[path] = t; return true end)).toBe(true)
    expect(files[Store.FILE].version).toBe(Store.VERSION)
    local loaded, warning = Store.load(function(path) return files[path] end)
    expect(warning).toBeNil()
    expect(Store.bests(loaded, id.key)["0-60mph"].timeS).toBe(5.0)
    expect(loaded.setups[id.key].name).toBe(id.name)
  end)

  it("tolerates a missing, corrupt or unreadable file", function()
    local data, warning = Store.load(function() return nil end)
    expect(next(data.setups)).toBeNil()
    expect(warning).toBeNil()
    data, warning = Store.load(function() return "garbage" end)
    expect(next(data.setups)).toBeNil()
    expect(warning).toContain("not a JSON object")
    expect(select(2, Store.load(function() return { setups = {} } end))).toContain("no version")
    expect(select(2, Store.load(function() error("disk on fire") end))).toContain("disk on fire")
    expect(select(2, Store.load(nil))).toBe("no file reader")
    data, warning = Store.load(function()
      return { version = 1, setups = { good = { name = "Good", runs = { { results = { { id = "0-60mph", timeS = 5 },
        { id = "bad" }, "junk" } }, "junk" }, bests = { ["0-60mph"] = { id = "0-60mph", timeS = 5 }, bad = 7 } },
        bad = "junk" } }
    end)
    expect(warning).toContain("dropped 1")
    expect(#data.setups.good.runs).toBe(1)
    expect(#data.setups.good.runs[1].results).toBe(1)
    expect(data.setups.good.bests["0-60mph"].timeS).toBe(5)
    expect(data.setups.good.bests.bad).toBeNil()
  end)

  it("never overwrites a file from a newer version", function()
    local data, warning = Store.load(function() return { version = 99, setups = {} } end)
    expect(data.readOnly).toBe(true)
    expect(warning).toContain("newer")
    local wrote = false
    local ok, err = Store.save(data, function() wrote = true; return true end)
    expect(ok).toBe(false)
    expect(err).toContain("newer")
    expect(wrote).toBe(false)
  end)

  it("reports write failures", function()
    local data = Store.empty()
    expect(Store.save(data, function() return false, "read-only disk" end)).toBe(false)
    local ok, err = Store.save(data, function() error("boom") end)
    expect(ok).toBe(false)
    expect(err).toContain("boom")
    expect(Store.save(data, nil)).toBe(false)
    expect(Store.save(nil, function() return true end)).toBe(false)
  end)
end)

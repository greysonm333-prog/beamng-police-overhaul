local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, dev, ctx, calls, wanted

local function lastEvent(name)
  for i = #engine.uiEvents, 1, -1 do
    if engine.uiEvents[i].name == name then return engine.uiEvents[i].data end
  end
end

local function frames(n, dt)
  for _ = 1, n do core.scheduler.update(dt or 1 / 60) end
end

local function logLines(tag)
  local out = {}
  for _, e in ipairs(core.log.recent()) do
    if e.tag == tag then out[#out + 1] = e.message end
  end
  return out
end

before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  core.config.defineAll(load("lua/ge/extensions/pog/core/main.lua").SETTINGS)
  core.config.defineAll({
    ["chase.pitEnabled"] = { type = "boolean", default = true, description = "Units may PIT you" },
    ["chase.maxBackups"] = { type = "integer", default = 2, min = 0, max = 3 },
  })
  dev = load("lua/ge/extensions/pog/ui/devtools.lua")
  dev.onExtensionLoaded()
  engine.playerId = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
  calls, wanted = {}, nil
  _G.pog_core_main = { setSetting = function(key, value)
    local ok, err = core.config.set(key, value)
    calls[#calls + 1] = "set " .. key
    return ok, err
  end, uiState = function() return { running = true, level = "west_coast_usa" } end }
  _G.pog_chase_main = {
    solo = function() calls[#calls + 1] = "solo"; return true end,
    offense = function(name) calls[#calls + 1] = "offense " .. name; return true end,
    clearCops = function() error("boom") end,
    reset = function() return false, "chase not started" end,
    wanted = function() return wanted end,
    pogStatus = function() return { running = true, state = "pursuit", level = 3, backups = 1, wrecks = 0 } end,
  }
  ctx = Fake.context(core)
end)

describe("devtools settings browser", function()
  it("pushes tabs and the rows of the first group while the mod is off", function()
    local p = dev.settingsRequest()
    expect(p.group).toBe("mod")
    expect(p.total > 0).toBe(true)
    local keys = {}
    for _, r in ipairs(lastEvent("PogDevSettings").rows) do keys[#keys + 1] = r.key end
    expect(keys).toContain("enabled")
    expect(keys).toContain("debug.perfLog")
    p = dev.settingsRequest({ group = "chase" })
    expect(#p.rows).toBe(2)
    p = dev.settingsRequest({ search = "pit" })
    expect(#p.rows).toBe(1)
    expect(p.rows[1].key).toBe("chase.pitEnabled")
  end)

  it("sets through pog_core_main, reports a refused value, resets one key and a group", function()
    expect(dev.set("chase.maxBackups", 3)).toBe(true)
    expect(calls[1]).toBe("set chase.maxBackups")
    expect(dev.set("chase.maxBackups", 9)).toBe(false)
    expect(dev.settingsRequest({ group = "chase" }).note).toContain("above the maximum")
    dev.set("chase.pitEnabled", false)
    expect(dev.settingsRequest({ group = "chase" }).changed).toBe(2)
    expect(dev.reset("chase.pitEnabled")).toBe(true)
    expect(core.config.get("chase.pitEnabled")).toBe(true)
    expect(dev.reset("nope")).toBe(false)
    expect(dev.resetGroup("chase")).toBe(1)
    expect(core.config.get("chase.maxBackups")).toBe(2)
    expect(dev.settingsRequest({ group = "chase" }).note).toBe("1 setting back to its default")
  end)
end)

describe("devtools tools", function()
  it("lists the built-in tools by group, in order", function()
    local groups = dev.list()
    expect(groups[1].id).toBe("cops")
    expect(groups[1].tools[1].label).toBe("1 cop behind me")
    expect(groups[2].label).toBe("Helicopter")
    expect(groups[#groups].id).toBe("reports")
  end)

  it("runs a tool and reports success, failure and errors", function()
    dev.pogStart(ctx)
    expect(dev.run("cops.solo")).toBe(true)
    expect(calls[#calls]).toBe("solo")
    local ok, note = dev.run("cops.reset")
    expect(ok).toBe(false)
    expect(note).toBe("chase not started")
    ok, note = dev.run("cops.clear")
    expect(ok).toBe(false)
    expect(note).toContain("boom")
    local last = lastEvent("PogDevTools").last
    expect(last.id).toBe("cops.clear")
    expect(last.ok).toBe(false)
    expect(dev.run("missing")).toBe(false)
    dev.run("cops.stars4")
    expect(calls[#calls]).toBe("offense ramPolice")
    _G.pog_police_heli = nil
    ok, note = dev.run("heli.launch")
    expect(ok).toBe(false)
    expect(note).toContain("not running")
  end)

  it("takes tools from other modules and puts unknown groups last", function()
    dev.register({ id = "fleet.tier3", group = "cops", label = "Spawn 3-star car", run = function() return true end })
    dev.register({ id = "x.y", group = "experiments", label = function() return "Dynamic" end,
      on = function() return true end, run = function() end })
    local groups = dev.list()
    local cops = groups[1].tools
    expect(cops[#cops].id).toBe("fleet.tier3")
    expect(groups[#groups].id).toBe("experiments")
    expect(groups[#groups].tools[1].label).toBe("Dynamic")
    expect(groups[#groups].tools[1].on).toBe(true)
    expect(dev.run("x.y")).toBe(true)
    expect(dev.unregister("x.y")).toBe(true)
    expect(dev.unregister("x.y")).toBe(false)
  end)
end)

describe("devtools perf recorder", function()
  it("records while wanted, logs a perf line per sample, and saves on the way out", function()
    dev.pogStart(ctx)
    frames(120)
    expect(dev.pogStatus().recording).toBe(false)
    wanted = { state = "pursuit", level = 3 }
    frames(60 * 12)
    expect(dev.pogStatus().recording).toBe(true)
    expect(dev.pogStatus().samples >= 2).toBe(true)
    local lines = logLines("perf")
    expect(lines[1]).toContain("recording started (chase)")
    expect(lines[2]).toContain("fps 60")
    expect(lines[2]).toContain("chase pursuit lvl 3")
    wanted = { state = "patrol", level = 0 }
    frames(70)
    expect(dev.pogStatus().recording).toBe(false)
    local file = engine.files[dev.PERF_FILE]
    expect(#file.samples >= 2).toBe(true)
    expect(file.samples[1].fps).toBeNear(60, 0.5)
  end)

  it("records by hand with the setting off and stops the frame counter afterwards", function()
    core.config.set("debug.perfLog", "off")
    dev.pogStart(ctx)
    wanted = { state = "pursuit", level = 3 }
    frames(120)
    expect(dev.pogStatus().recording).toBe(false)
    expect(dev.pogStatus().frameCounter).toBe(false)
    expect(dev.run("reports.perf")).toBe(true)
    expect(dev.pogStatus().recording).toBe(true)
    expect(dev.list()[4].tools[2].label).toBe("Stop perf recording")
    expect(lastEvent("PogDevTools").last.label).toBe("Start perf recording")
    frames(60 * 6)
    dev.togglePerf()
    expect(dev.pogStatus().recording).toBe(false)
    frames(60 * 2)
    expect(dev.pogStatus().frameCounter).toBe(false)
  end)

  it("marks a moment in the log and on screen, with the frame rate while recording", function()
    expect(dev.mark()).toBe(false)
    dev.pogStart(ctx)
    wanted = { state = "pursuit", level = 3 }
    frames(90)
    local ok, note = dev.mark("pit overshoot")
    expect(ok).toBe(true)
    expect(note).toBe("MARK 1")
    expect(logLines("mark")[1]).toContain("=== MARK 1 === pursuit lvl 3 | pit overshoot | fps 60")
    expect(engine.messages[#engine.messages]).toContain("marked moment 1")
  end)

  it("cleans up on stop", function()
    dev.pogStart(ctx)
    dev.togglePerf()
    frames(60 * 6)
    dev.pogStop(ctx)
    expect(core.scheduler.count()).toBe(0)
    expect(engine.files[dev.PERF_FILE] ~= nil).toBe(true)
    expect(dev.pogStatus().recording).toBe(false)
  end)
end)

describe("devtools live readout", function()
  it("pushes the digest with frame figures while polled, and keeps counting frames only while polled", function()
    dev.pogStart(ctx)
    dev.debugRequest()
    frames(30)
    local d = dev.debugRequest()
    expect(d.running).toBe(true)
    expect(d.chase.state).toBe("pursuit")
    expect(d.perf.fps).toBeNear(60, 1)
    expect(lastEvent("PogDevDebug").level).toBe("west_coast_usa")
    frames(60 * 7)
    expect(dev.pogStatus().frameCounter).toBe(false)
  end)

  it("still answers while the mod is off", function()
    local d = dev.debugRequest()
    expect(d.perf).toBeNil()
    expect(d.chase).toBeNil()
  end)
end)

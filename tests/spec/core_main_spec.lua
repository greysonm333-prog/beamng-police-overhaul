local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, main, calls

local function fakeSubsystem(name, opts)
  opts = opts or {}
  return {
    pogStart = function(ctx) table.insert(calls, name .. ".start"); assert(ctx.adapter and ctx.rng) end,
    pogLevelReady = function(ctx)
      table.insert(calls, name .. ".levelReady:" .. tostring(ctx.levelName))
      if opts.failLevelReady then error("level boom") end
    end,
    pogLevelEnd = function() table.insert(calls, name .. ".levelEnd") end,
    pogStop = function() table.insert(calls, name .. ".stop") end,
    pogStatus = function() return { name = name } end,
  }
end

local function boot(opts)
  opts = opts or {}
  Fake.uninstall()
  engine = Fake.install({ level = opts.level })
  if opts.file then engine.files["settings/pog/config.json"] = opts.file end
  core = Fake.loadCore()
  calls = {}
  main = load("lua/ge/extensions/pog/core/main.lua")
  main.SUBSYSTEMS = { "pog_test_a", "pog_test_b" }
  _G.pog_test_a = fakeSubsystem("a")
  _G.pog_test_b = fakeSubsystem("b", opts.b)
  if opts.missing then _G.pog_test_b = nil end
  main.onExtensionLoaded()
  main.onUpdate(0.016) -- boot runs on the first frame
end

describe("main lifecycle", function()
  it("starts subsystems in order and delivers level ready when a level is loaded", function()
    boot()
    expect(calls).toEqual({ "a.start", "b.start", "a.levelReady:west_coast_usa", "b.levelReady:west_coast_usa" })
    expect(main.isRunning()).toBe(true)
  end)

  it("waits for a level when started in the main menu", function()
    boot({ level = "" })
    expect(calls).toEqual({ "a.start", "b.start" })
    engine.level = "west_coast_usa"
    main.onClientPostStartMission()
    expect(calls[3]).toBe("a.levelReady:west_coast_usa")
    main.onClientEndMission()
    expect(calls[5]).toBe("b.levelEnd")
    expect(calls[6]).toBe("a.levelEnd")
  end)

  it("stops in reverse order, ending the level first, and saves the switch", function()
    boot()
    calls = {}
    main.setEnabled(false)
    expect(calls).toEqual({ "b.levelEnd", "a.levelEnd", "b.stop", "a.stop" })
    expect(engine.files["settings/pog/config.json"].values.enabled).toBe(false)
    calls = {}
    main.setEnabled(true)
    expect(calls[1]).toBe("a.start")
    expect(engine.files["settings/pog/config.json"].values.enabled).toBeNil()
  end)

  it("stays off when the saved switch is off", function()
    boot({ file = { version = 1, values = { enabled = false } } })
    expect(#calls).toBe(0)
    expect(main.isRunning()).toBe(false)
    expect(engine.uiEvents[#engine.uiEvents].data.enabled).toBe(false)
  end)

  it("keeps going when one subsystem fails, and reports it", function()
    boot({ b = { failLevelReady = true } })
    expect(main.isRunning()).toBe(true)
    local s = main.status()
    expect(s.subsystems.pog_test_b.failure).toContain("level boom")
    expect(s.subsystems.pog_test_a.status.name).toBe("a")
  end)

  it("reports a subsystem that did not load", function()
    boot({ missing = true })
    expect(main.status().subsystems.pog_test_b.loaded).toBe(false)
    expect(calls).toEqual({ "a.start", "a.levelReady:west_coast_usa" })
  end)

  it("pushes UI state every second and applies log level changes", function()
    boot()
    local before = #engine.uiEvents
    for _ = 1, 70 do main.onUpdate(1 / 60) end
    expect(#engine.uiEvents > before).toBe(true)
    expect(main.setSetting("log.level", "debug")).toBe(true)
    expect(core.log.getLevel()).toBe("debug")
    expect(main.setSetting("log.level", "chatty")).toBe(false)
  end)

  it("stops everything when unloaded", function()
    boot()
    calls = {}
    main.onExtensionUnloaded()
    expect(calls[#calls]).toBe("a.stop")
    expect(main.isRunning()).toBe(false)
  end)

  it("keeps VERSION in step with the repo VERSION file", function()
    local f = assert(io.open("VERSION"))
    local v = f:read("*l")
    f:close()
    expect(load("lua/ge/extensions/pog/core/main.lua").VERSION).toBe(v)
  end)
end)

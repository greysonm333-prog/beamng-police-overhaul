local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, panel

before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  panel = load("lua/ge/extensions/pog/ui/panel.lua")
  core.config.defineAll({
    ["dragy.primaryUnit"] = { type = "enum", values = { "mph", "kmh" }, default = "mph" },
    ["dragy.enabled"] = { type = "boolean", default = true },
  })
  _G.pog_core_main = {
    uiState = function()
      return { version = "0.1.0", enabled = false, running = false, debugOverlay = true, level = "x" }
    end,
    status = function() return { version = "0.1.0" } end,
  }
  _G.pog_police_pool = { pogStatus = function() return { counts = { parked = 4, active = 2 } } end }
end)

describe("ui panel", function()
  it("pushes the rich state while the mod is off and without pogStart", function()
    local p = panel.request()
    expect(p.enabled).toBe(false)
    expect(p.summary).toBe("Mod is switched off")
    expect(p.poolCounts.parked).toBe(4)
    expect(p.dragyUnit).toBe("mph")
    local last = engine.uiEvents[#engine.uiEvents]
    expect(last.name).toBe("PogPanel")
    expect(last.data.debugOverlay).toBe(true)
  end)

  it("is absent-safe without the pool or core main", function()
    _G.pog_police_pool, _G.pog_core_main = nil, nil
    local p = panel.request()
    expect(p.poolCounts).toBeNil()
    expect(p.summary).toBe("Starting...")
  end)

  it("summarises the pool when running", function()
    _G.pog_core_main.uiState = function() return { version = "0.1.0", enabled = true, running = true } end
    expect(panel.request().summary).toContain("4 parked, 2 active")
  end)

  it("writes a status report, preferring dumpStatus", function()
    expect(panel.saveStatusReport()).toBe(true)
    expect(engine.files[panel.REPORT_FILE].version).toBe("0.1.0")
    local called = false
    _G.pog_core_main.dumpStatus = function() called = true; return true end
    expect(panel.saveStatusReport()).toBe(true)
    expect(called).toBe(true)
    _G.pog_core_main = nil
    expect(panel.saveStatusReport()).toBe(false)
  end)

  it("pushes on start and has a status", function()
    panel.pogStart()
    expect(#engine.uiEvents).toBe(1)
    expect(panel.pogStatus().requests >= 1).toBe(true)
  end)
end)

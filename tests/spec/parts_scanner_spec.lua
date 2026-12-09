-- pog_parts_scanner: police radio calls reach the scanner app only while a scanner is fitted.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, scanner, ctx

local function announce(loadout)
  core.events.emit("parts.loadoutChanged", { vehId = 1, loadout = loadout })
end

local function radio(speaker, text, priority)
  core.events.emit("chase.radio", { speaker = speaker, text = text, priority = priority or 2, t = 0, duration = 2 })
end

local function pushes()
  local out = {}
  for _, e in ipairs(engine.uiEvents) do
    if e.name == "PogScanner" then out[#out + 1] = e.data end
  end
  return out
end

local function last() local p = pushes() return p[#p] end

before_each(function()
  if scanner and ctx then scanner.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end }
  scanner = load("lua/ge/extensions/pog/parts/scanner.lua")
  ctx = Fake.context(core)
end)

describe("parts scanner", function()
  it("hears nothing without the item", function()
    scanner.pogStart(ctx)
    announce({ kit = true })
    radio("Adam-12", "In pursuit")
    expect(#pushes()).toBe(0)
  end)

  it("shows the latest calls newest first, urgent ones flagged", function()
    scanner.pogStart(ctx)
    announce({ kit = true, scanner = "scanner" })
    radio("Dispatch", "All units, be advised")
    radio("Adam-12", "Shots fired!", 4)
    local p = last()
    expect(p.fitted).toBe(true)
    expect(p.mhz).toBe(scanner.MHZ)
    expect(#p.lines).toBe(2)
    expect(p.lines[1].speaker).toBe("Adam-12")
    expect(p.lines[1].urgent).toBe(true)
    expect(p.lines[2].urgent).toBe(false)
  end)

  it("keeps only the last few calls and ages them", function()
    scanner.pogStart(ctx)
    announce({ kit = true, scanner = "scanner" })
    for i = 1, scanner.MAX_LINES + 3 do radio("Unit", "call " .. i) end
    expect(#last().lines).toBe(scanner.MAX_LINES)
    expect(last().lines[1].text).toBe("call " .. (scanner.MAX_LINES + 3))
    for _ = 1, 60 * 3 do core.scheduler.update(1 / 60) end
    expect(last().lines[1].ageS >= 2).toBe(true)
  end)

  it("blanks the app when the scanner is removed or POG stops", function()
    scanner.pogStart(ctx)
    announce({ kit = true, scanner = "scanner" })
    radio("Unit", "call")
    announce({ kit = true })
    expect(last().fitted).toBe(false)
    announce({ kit = true, scanner = "scanner" })
    expect(#last().lines).toBe(0)
    scanner.pogStop(ctx)
    expect(last().fitted).toBe(false)
    ctx = nil
  end)
end)

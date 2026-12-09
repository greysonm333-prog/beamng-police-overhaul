-- pog_parts_detector: scans police cars while a radar detector is fitted and feeds the app.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, detector, ctx, carId, copId, cop

local function tick(n)
  for _ = 1, n or 1 do core.scheduler.update(0.1) end
end

local function announce(loadout)
  core.events.emit("parts.loadoutChanged", { vehId = carId, loadout = loadout })
end

local function lastPush()
  for i = #engine.uiEvents, 1, -1 do
    if engine.uiEvents[i].name == "PogDetector" then return engine.uiEvents[i].data end
  end
  return nil
end

before_each(function()
  if detector and ctx then detector.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end }
  detector = load("lua/ge/extensions/pog/parts/detector.lua")
  core.config.defineAll(detector.SETTINGS)
  carId = engine.addVehicle({ model = "pickup", pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
  copId, cop = engine.addVehicle({ model = "fullsize", pos = { x = 0, y = 200, z = 0 },
    dir = { x = 0, y = -1, z = 0 } })
  engine.playerId = carId
  _G.pog_police_pool = { isPoolVehicle = function(id) return id == copId end }
  ctx = Fake.context(core)
end)

describe("parts detector", function()
  it("alerts with an arrow, bars and a beep rate when a police car's radar points at you", function()
    detector.pogStart(ctx)
    announce({ kit = true, detector = "radar" })
    tick(3)
    local p = lastPush()
    expect(p.fitted).toBe(true)
    expect(p.alert).toBe(true)
    expect(p.arrow).toBe("front")
    expect(p.band).toBe("Ka")
    expect(p.bars >= 1).toBe(true)
    expect(p.maxBars).toBe(8)
    expect(p.beepMs > 0).toBe(true)
    expect(p.speedUnit).toBe("mph")
    expect(detector.pogStatus().alerts).toBe(1)
  end)

  it("ignores hidden pool cars and cars that are not police", function()
    _G.pog_police_pool = { isPoolVehicle = function() return false end }
    detector.pogStart(ctx)
    announce({ kit = true, detector = "radar" })
    tick(2)
    expect(lastPush().alert).toBe(false)
    _G.pog_police_pool = { isPoolVehicle = function(id) return id == copId end }
    cop.hidden = true
    tick(2)
    expect(lastPush().alert).toBe(false)
  end)

  it("does nothing without the item and clears the screen when it is removed", function()
    detector.pogStart(ctx)
    announce({ kit = true })
    tick(3)
    expect(lastPush()).toBeNil()
    announce({ kit = true, detector = "radar" })
    tick(1)
    announce({ kit = true })
    expect(lastPush().fitted).toBe(false)
    local n = #engine.uiEvents
    tick(3)
    expect(#engine.uiEvents).toBe(n)
  end)

  it("mutes the beeps and filters weak signals in city mode", function()
    detector.pogStart(ctx)
    announce({ kit = true, detector = "radar" })
    core.config.set("parts.detectorMute", true)
    tick(3)
    expect(lastPush().alert).toBe(true)
    expect(lastPush().beepMs).toBeNil()
    cop.pos.y = 520 -- weak: about 1 bar
    core.config.set("parts.detectorCity", true)
    tick(40)
    expect(lastPush().alert).toBe(false)
  end)

  it("stops scanning and blanks the app on pogStop", function()
    detector.pogStart(ctx)
    announce({ kit = true, detector = "radar" })
    tick(1)
    detector.pogStop(ctx)
    expect(lastPush().fitted).toBe(false)
    expect(detector.pogStatus().running).toBe(false)
    local n = #engine.uiEvents
    tick(3)
    expect(#engine.uiEvents).toBe(n)
    ctx = nil
  end)
end)

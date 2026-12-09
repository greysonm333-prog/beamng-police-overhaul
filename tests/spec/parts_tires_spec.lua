-- pog_parts_tires: run-flats are switched on in the car's VM while fitted.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, tires, ctx, carId

local function announce(loadout, extra)
  local e = { vehId = carId, loadout = loadout }
  for k, val in pairs(extra or {}) do e[k] = val end
  core.events.emit("parts.loadoutChanged", e)
end

local function chunks() return engine.lua[carId] or {} end

before_each(function()
  if tires and ctx then tires.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end }
  tires = load("lua/ge/extensions/pog/parts/tires.lua")
  carId = engine.addVehicle({ model = "pickup" })
  engine.playerId = carId
  ctx = Fake.context(core)
end)

describe("parts tires", function()
  it("switches run-flats on once, again after a respawn, and off when removed", function()
    tires.pogStart(ctx)
    announce({ kit = true })
    expect(#chunks()).toBe(0)
    announce({ kit = true, tires = "runflat" })
    expect(#chunks()).toBe(1)
    expect(chunks()[1]).toContain('extensions.load("pog_runflat")')
    expect(chunks()[1]).toContain("pog_runflat.set(true)")
    announce({ kit = true, tires = "runflat" })
    expect(#chunks()).toBe(1)
    announce({ kit = true, tires = "runflat" }, { respawned = true })
    expect(#chunks()).toBe(2)
    announce({ kit = true })
    expect(chunks()[3]).toContain("pog_runflat.set(false)")
    expect(tires.pogStatus().runflat).toBe(false)
  end)

  it("switches them off on pogStop", function()
    tires.pogStart(ctx)
    announce({ kit = true, tires = "runflat" })
    tires.pogStop(ctx)
    expect(chunks()[2]).toContain("pog_runflat.set(false)")
    ctx = nil
  end)
end)

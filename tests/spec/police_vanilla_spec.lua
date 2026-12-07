local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, vanilla, ctx
before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  vanilla = load("lua/ge/extensions/pog/police/vanilla.lua")
  _G.pog_police_pool = { isPoolVehicle = function(id) return id == 7 end }
  ctx = Fake.context(core)
end)

describe("vanilla police", function()
  it("switches vanilla police and the traffic police provider off, and restores the switch", function()
    vanilla.pogStart(ctx)
    expect(engine.police.enabled).toBe(false)
    expect(engine.trafficProviders.police).toBeNil()
    vanilla.pogStop(ctx)
    expect(engine.police.enabled).toBe(true)
  end)

  it("removes the provider again whenever traffic asks providers to register", function()
    vanilla.pogStart(ctx)
    engine.trafficProviders.police = { name = "police" }
    vanilla.onTrafficSpecialVehiclesProviders()
    expect(engine.trafficProviders.police).toBeNil()
    vanilla.pogStop(ctx)
    engine.trafficProviders.police = { name = "police" }
    vanilla.onTrafficSpecialVehiclesProviders()
    expect(engine.trafficProviders.police ~= nil).toBe(true)
  end)

  it("sweeps police cars out of traffic, leaving civilians and our pool alone", function()
    local cop = engine.addVehicle({})
    local civ = engine.addVehicle({})
    engine.traffic[cop] = { roleName = "police" }
    engine.traffic[civ] = { roleName = "standard" }
    engine.traffic[7] = { roleName = "police" }
    vanilla.pogStart(ctx)
    core.scheduler.update(1.1)
    expect(engine.vehicle(cop)).toBeNil()
    expect(engine.vehicle(civ) ~= nil).toBe(true)
    expect(vanilla.pogStatus().removedCars).toBe(1)
  end)

  it("sweeps on the frame after a traffic car is added", function()
    vanilla.pogStart(ctx)
    local cop = engine.addVehicle({})
    engine.traffic[cop] = { roleName = "police" }
    vanilla.onTrafficVehicleAdded(cop)
    expect(engine.vehicle(cop) ~= nil).toBe(true)
    core.scheduler.update(0.016)
    expect(engine.vehicle(cop)).toBeNil()
  end)

  it("ignores hooks while off and re-applies on level load", function()
    vanilla.onTrafficStarted()
    expect(engine.police.enabled).toBe(true)
    vanilla.pogStart(ctx)
    engine.police.enabled = true -- vanilla reset at level change
    vanilla.pogLevelReady(ctx)
    expect(engine.police.enabled).toBe(false)
  end)
end)

-- pog_parts_flip: the flip plate hides and shows the plate meshes live.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, flip, ctx, carId, car, loaderMeshes

local function announce(loadout, extra)
  local e = { vehId = carId, loadout = loadout }
  for k, val in pairs(extra or {}) do e[k] = val end
  core.events.emit("parts.loadoutChanged", e)
end

local function step(seconds)
  for _ = 1, math.floor(seconds * 60 + 0.5) do core.scheduler.update(1 / 60) end
end

before_each(function()
  if flip and ctx then flip.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  loaderMeshes = { "plate_f", "plate_r" }
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end,
    flipMeshes = function() return loaderMeshes end }
  flip = load("lua/ge/extensions/pog/parts/flip.lua")
  carId, car = engine.addVehicle({ model = "pickup" })
  engine.playerId = carId
  ctx = Fake.context(core)
end)

describe("parts flip plate", function()
  it("fades the plates out and back in on the key, and counts as no plates while hidden", function()
    flip.pogStart(ctx)
    announce({ kit = true, plate = "flip" })
    expect(flip.toggle()).toBe(true)
    step(flip.FLIP_S + 0.1)
    expect(car.meshAlpha.plate_f).toBe(0)
    expect(car.meshAlpha.plate_r).toBe(0)
    expect(flip.platesHidden()).toBe(true)
    expect(flip.toggle()).toBe(false)
    step(0.1)
    expect(car.meshAlpha.plate_f > 0 and car.meshAlpha.plate_f < 1).toBe(true)
    step(flip.FLIP_S)
    expect(car.meshAlpha.plate_f).toBe(1)
    expect(flip.platesHidden()).toBe(false)
  end)

  it("prefers the mesh list in the spawned car's data", function()
    car.vdataNodes = {}
    car.vdata = { nodes = car.vdataNodes, pogPlates = { meshes = { "own_plate" } } }
    flip.pogStart(ctx)
    announce({ kit = true, plate = "flip" })
    flip.toggle()
    step(1)
    expect(car.meshAlpha.own_plate).toBe(0)
    expect(car.meshAlpha.plate_f).toBeNil()
  end)

  it("does nothing without the item or without plate meshes, and says why", function()
    flip.pogStart(ctx)
    announce({ kit = true, plate = "quiet" })
    expect(flip.toggle()).toBe(false)
    expect(engine.messages[1]).toContain("No flip plates")
    loaderMeshes = {}
    announce({ kit = true, plate = "flip" })
    expect(flip.toggle()).toBe(false)
    expect(engine.messages[2]).toContain("no plate found")
  end)

  it("shows the plates again on a respawn, when the item is removed and on pogStop", function()
    flip.pogStart(ctx)
    announce({ kit = true, plate = "flip" })
    flip.toggle()
    step(1)
    announce({ kit = true, plate = "flip" }, { respawned = true })
    expect(car.meshAlpha.plate_f).toBe(1)
    expect(flip.platesHidden()).toBe(false)
    flip.toggle()
    step(1)
    announce({ kit = true })
    expect(car.meshAlpha.plate_r).toBe(1)
    announce({ kit = true, plate = "flip" })
    flip.toggle()
    step(1)
    flip.pogStop(ctx)
    expect(car.meshAlpha.plate_f).toBe(1)
    ctx = nil
  end)
end)

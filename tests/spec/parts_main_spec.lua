local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, main, ctx, car

local function tree(gunPart, kitPart)
  return { children = {
    pickup_engine = { id = "pickup_engine", chosenPartName = "pickup_engine_v8" },
    pog = { id = "pog", chosenPartName = kitPart or "pog_kit", children = {
      pog_gun = { id = "pog_gun", chosenPartName = gunPart or "pog_gun_default" } } },
  } }
end

local function tick(seconds)
  for _ = 1, math.floor((seconds or 1) * 60) do core.scheduler.update(1 / 60) end
end

local function emitted()
  local out = {}
  core.events.on("parts.loadoutChanged", function(e) out[#out + 1] = e end, "spec")
  return out
end

before_each(function()
  if main and ctx then main.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_kit = load("lua/ge/extensions/pog/parts/kit.lua")
  _G.pog_parts_mount = load("lua/ge/extensions/pog/parts/mount.lua")
  _G.pog_parts_plates = load("lua/ge/extensions/pog/parts/plates.lua")
  _G.pog_parts_tint = load("lua/ge/extensions/pog/parts/tint.lua")
  main = load("lua/ge/extensions/pog/parts/main.lua")
  core.config.defineAll(main.SETTINGS)
  core.config.define("gun.weapon", { type = "enum", values = { "glock", "ak", "smg" }, default = "glock" })
  local id, veh = engine.addVehicle({ model = "pickup", pos = { x = 0, y = 0, z = 0 } })
  car = veh
  car.partsTree = tree()
  engine.playerId = id
  ctx = Fake.context(core)
end)

describe("parts main: slot hook", function()
  it("adds the POG slot to the main part handed out by jbeam/io", function()
    engine.jbeam.parts.pog_kit = { slotType = "pog_kit" }
    main.pogStart(ctx)
    local part = engine.jbeamIO.getPart({}, "pickup")
    expect(part.slots2[#part.slots2].name).toBe("pog")
    local engPart = engine.jbeamIO.getPart({}, "pickup_engine_v8")
    expect(engPart.slots2).toBeNil()
    expect(engine.jbeam.parts.pickup.slots2[2]).toBeNil() -- the cached original is untouched
    expect(engine.jbeam.cacheClears).toBe(1)
    expect(main.pogStatus().hooked).toBe(true)
  end)

  it("adds the slot only where the kit part exists", function()
    main.pogStart(ctx)
    local part = engine.jbeamIO.getPart({}, "pickup")
    expect(#part.slots2).toBe(1) -- the fake has no pog_kit part
    engine.jbeam.parts.pog_kit = { slotType = "pog_kit" }
    part = engine.jbeamIO.getPart({}, "pickup") -- a new io context
    expect(#part.slots2).toBe(2)
  end)

  it("labels the slot in the available parts list", function()
    main.pogStart(ctx)
    local available = engine.jbeamIO.getAvailableParts({})
    expect(available.pickup.slotInfoUi.pog.description).toBe("POG")
    expect(engine.jbeam.descs.pickup.slotInfoUi.pog).toBeNil()
  end)

  it("restores jbeam/io on stop and clears the bundle cache again", function()
    local origGet, origAvail = engine.jbeamIO.getPart, engine.jbeamIO.getAvailableParts
    engine.jbeam.parts.pog_kit = { slotType = "pog_kit" }
    main.pogStart(ctx)
    expect(engine.jbeamIO.getPart ~= origGet).toBe(true)
    main.pogStop(ctx)
    expect(engine.jbeamIO.getPart).toBe(origGet)
    expect(engine.jbeamIO.getAvailableParts).toBe(origAvail)
    expect(#engine.jbeamIO.getPart({}, "pickup").slots2).toBe(1)
    expect(engine.jbeam.cacheClears).toBe(2)
  end)

  it("passes through if another mod wrapped jbeam/io after us", function()
    engine.jbeam.parts.pog_kit = { slotType = "pog_kit" }
    main.pogStart(ctx)
    local ours = engine.jbeamIO.getPart
    engine.jbeamIO.getPart = function(c, n) return ours(c, n) end -- someone else's wrapper
    main.pogStop(ctx)
    expect(#engine.jbeamIO.getPart({}, "pickup").slots2).toBe(1)
    main.pogStart(ctx) -- and works again when turned back on
    expect(#engine.jbeamIO.getPart({}, "pickup").slots2).toBe(2)
  end)

  it("keeps the part when a hook errors", function()
    engine.jbeam.parts.pog_kit = { slotType = "pog_kit" }
    main.pogStart(ctx)
    _G.pog_parts_kit.addSlot = function() error("boom") end
    local part = engine.jbeamIO.getPart({}, "pickup")
    expect(part.slotType).toBe("main")
    expect(core.adapter.jbeamPartHookStatus().errors >= 1).toBe(true)
  end)

  it("reports a missing jbeam/io instead of failing", function()
    Fake.uninstall()
    engine = Fake.install({ noJbeam = true })
    core = Fake.loadCore()
    core.config.defineAll(main.SETTINGS)
    ctx = Fake.context(core)
    package.loaded["jbeam/io"] = nil
    main.pogStart(ctx)
    expect(main.pogStatus().hooked).toBe(false)
    expect(main.pogStatus().hookError).toContain("jbeam/io")
  end)

  it("builds mounts for cars that carry a pogMounts section, inside the loader", function()
    main.pogStart(ctx)
    local nodes = {}
    for i, y in ipairs({ -0.5, 0.3, 0.65, 1.0 }) do
      nodes["n" .. i] = { posX = 0, posY = y, posZ = 1.4 - (y > 0.3 and (y - 0.3) or 0) }
      nodes["l" .. i] = { posX = -0.7, posY = y, posZ = 1.3 }
      nodes["r" .. i] = { posX = 0.7, posY = y, posZ = 1.3 }
    end
    local car1 = { options = {}, nodes = nodes, beams = {}, flexbodies = {},
      pogMounts = { gapcam = { kind = "gapcam", length = 1.6, tilt = 35 } } }
    expect(engine.jbeamTableSchema.process(car1)).toBe(true)
    expect(car1.nodes.pog_gc_t ~= nil).toBe(true)
    local plain = { options = {}, nodes = { a = { posX = 0, posY = 0, posZ = 0 } }, beams = {} }
    engine.jbeamTableSchema.process(plain)
    expect(plain.nodes.pog_gc_t).toBeNil()
    expect(main.pogStatus().mountsApplied).toBe(1)
    expect(main.pogStatus().lastMount.mounts.gapcam ~= nil).toBe(true)
    main.pogStop(ctx)
    local car2 = { options = {}, nodes = nodes, beams = {},
      pogMounts = { gapcam = { kind = "gapcam" } } }
    engine.jbeamTableSchema.process(car2)
    expect(main.pogStatus().mountsApplied).toBe(1) -- unhooked after stop
  end)

  it("hides the plate meshes of plate parts it has seen when no plates are picked", function()
    engine.jbeam.parts.pickup_licenseplate_R = { slotType = "pickup_licenseplate_R" }
    main.pogStart(ctx)
    engine.jbeamIO.getPart({}, "pickup_licenseplate_R")
    local v = { options = {}, nodes = {}, beams = {}, pogPlates = { hide = true },
      flexbodies = { [1] = { mesh = "pickup_body", partOrigin = "pickup_body" },
        [2] = { mesh = "pickup_plate_R", partOrigin = "pickup_licenseplate_R" } } }
    engine.jbeamTableSchema.process(v)
    expect(v.flexbodies[1] ~= nil).toBe(true)
    expect(v.flexbodies[2]).toBeNil()
    expect(main.pogStatus().platesHidden).toBe(1)
  end)

  it("follows the parts.slot setting", function()
    main.pogStart(ctx)
    core.config.set("parts.slot", false)
    expect(main.pogStatus().hooked).toBe(false)
    core.config.set("parts.slot", true)
    expect(main.pogStatus().hooked).toBe(true)
  end)
end)

describe("parts main: loadout", function()
  before_each(function()
    _G.pog_parts_kit.ITEMS = { { key = "plate", slot = "pog_plate", label = "Plate", default = "stock",
      choices = { { id = "stock", label = "Stock" }, { id = "none", label = "None" } } } }
  end)

  local function plateTree(part)
    return { children = { pog = { id = "pog", chosenPartName = "pog_kit", children = {
      pog_plate = { id = "pog_plate", chosenPartName = part } } } } }
  end

  it("announces the player's picks once per change", function()
    local events = emitted()
    car.partsTree = plateTree("pog_plate_none")
    main.pogStart(ctx)
    tick(2)
    expect(#events).toBe(1)
    expect(events[1].loadout).toEqual({ kit = true, plate = "none" })
    expect(main.loadout().plate).toBe("none")
    car.partsTree = plateTree("pog_plate_stock")
    tick(1)
    expect(#events).toBe(2)
    expect(events[2].loadout).toEqual({ kit = true })
  end)

  it("puts the plate text on after every spawn", function()
    _G.pog_parts_kit.ITEMS[1].choices[3] = { id = "quiet", label = "QUIET",
      jbeam = { pogPlates = { text = "QUIET" } } }
    local events = emitted()
    car.partsTree = plateTree("pog_plate_quiet")
    car.vdataNodes = {}
    main.pogStart(ctx)
    tick(1)
    expect(#engine.plateTexts).toBe(1)
    expect(engine.plateTexts[1].text).toBe("QUIET")
    tick(1)
    expect(#engine.plateTexts).toBe(1) -- nothing new
    car.vdataNodes = {}                -- respawn (Ctrl+R): new vehicle data, same parts
    tick(1)
    expect(#engine.plateTexts).toBe(2)
    expect(events[2].respawned).toBe(true)
    car.partsTree = plateTree("pog_plate_stock")
    tick(1)
    expect(#engine.plateTexts).toBe(2)
  end)

  it("never touches the gun setting", function()
    car.partsTree = plateTree("pog_plate_none")
    main.pogStart(ctx)
    tick(1)
    expect(core.config.get("gun.weapon")).toBe("glock")
  end)

  it("reads old-style flat parts when there is no tree", function()
    local events = emitted()
    car.partsTree = nil
    car.parts = { pog = "pog_kit", pog_plate = "pog_plate_none" }
    main.pogStart(ctx)
    tick(1)
    expect(events[1].loadout.plate).toBe("none")
  end)

  it("stops polling after stop", function()
    local events = emitted()
    main.pogStart(ctx)
    tick(1)
    main.pogStop(ctx)
    car.partsTree = plateTree("pog_plate_none")
    tick(1)
    expect(#events).toBe(1)
  end)
end)

describe("parts main: street plates and plate cover", function()
  local PD = require("pog_lib/plate_design")
  local WCUSA = "vehicles/common/licenseplates/west_coast_usa/licensePlate-default.sktemplate.json"

  local function plateTree(plate, cover)
    return { children = { pog = { id = "pog", chosenPartName = "pog_kit", children = {
      pog_plate = { id = "pog_plate", chosenPartName = plate },
      pog_platecover = { id = "pog_platecover", chosenPartName = cover } } } } }
  end

  local function levelDesign()
    return { version = 3, name = "WCUSA", format = { ["30-15"] = { size = { 512, 256 }, background = "x.png",
      root = { name = "root", children = { { name = "plate", type = "text", text = "{plate}" } } } } } }
  end

  before_each(function()
    engine.level = "west_coast_usa"
    engine.files[WCUSA] = levelDesign()
  end)

  it("puts a street design and its text on the plates", function()
    car.partsTree = plateTree("pog_plate_quiet", "pog_platecover_none")
    main.pogStart(ctx)
    tick(1)
    expect(#engine.plateTexts).toBe(1)
    expect(engine.plateTexts[1].text).toBe("QUIET")
    expect(engine.plateTexts[1].design).toBe(PD.path("lonestar"))
  end)

  it("uses the plate text setting, cleaned up", function()
    core.config.set("parts.plateText", ' shhh"h ')
    car.partsTree = plateTree("pog_plate_legacy", "pog_platecover_none")
    main.pogStart(ctx)
    tick(1)
    expect(engine.plateTexts[1].text).toBe("SHHHH")
    expect(engine.plateTexts[1].design).toBe(PD.path("legacy"))
  end)

  it("paints a cover over the level's own plate and keeps its text", function()
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_smoked")
    main.pogStart(ctx)
    tick(1)
    local set = engine.plateTexts[1]
    expect(set.text).toBeNil()
    expect(set.design).toBe(PD.coverPath(WCUSA, "smoked"))
    local written = engine.files[set.design]
    local children = written.format["30-15"].root.children
    expect(#children).toBe(2)
    expect(children[2].name).toBe("pogCover")
    expect(#engine.files[WCUSA].format["30-15"].root.children).toBe(1) -- the level design is untouched
  end)

  it("never stacks a cover on a cover after a respawn", function()
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_dark")
    main.pogStart(ctx)
    tick(1)
    car.vdataNodes = {} -- respawn: the car still points at the covered design
    tick(1)
    expect(#engine.plateTexts).toBe(2)
    local written = engine.files[engine.plateTexts[2].design]
    expect(#written.format["30-15"].root.children).toBe(2)
  end)

  it("puts the level's plates back when the POG design is taken off", function()
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_smoked")
    main.pogStart(ctx)
    tick(1)
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_none")
    tick(1)
    expect(#engine.plateTexts).toBe(2)
    expect(engine.plateTexts[2].design).toBe(WCUSA)
    car.partsTree = plateTree("pog_plate_none", "pog_platecover_none") -- now a vanilla design: leave it
    tick(1)
    expect(#engine.plateTexts).toBe(2)
  end)

  it("falls back to vanilla's default design when the level has none", function()
    engine.files[WCUSA] = nil
    engine.files[PD.DEFAULT_PATH] = levelDesign()
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_smoked")
    main.pogStart(ctx)
    tick(1)
    expect(engine.plateTexts[1].design).toBe(PD.coverPath(PD.DEFAULT_PATH, "smoked"))
  end)

  it("keeps the plain design when the base design cannot be read", function()
    engine.files[WCUSA] = nil
    car.partsTree = plateTree("pog_plate_stock", "pog_platecover_smoked")
    main.pogStart(ctx)
    tick(1)
    expect(engine.plateTexts[1].design).toBe(PD.DEFAULT_PATH)
  end)
end)

-- pog_parts_lights: keys toggle blackout and strobes only while the items are fitted.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, lights, ctx, carId

local function announce(loadout, extra)
  local e = { vehId = carId, loadout = loadout }
  for k, val in pairs(extra or {}) do e[k] = val end
  core.events.emit("parts.loadoutChanged", e)
end

local function chunks() return engine.lua[carId] or {} end
local function lastChunk() local c = chunks() return c[#c] end

before_each(function()
  if lights and ctx then lights.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end }
  lights = load("lua/ge/extensions/pog/parts/lights.lua")
  carId = engine.addVehicle({ model = "pickup" })
  engine.playerId = carId
  ctx = Fake.context(core)
end)

describe("parts lights", function()
  it("tells you the item is missing instead of switching", function()
    lights.pogStart(ctx)
    announce({ kit = true })
    expect(lights.toggleBlackout()).toBe(false)
    expect(lights.toggleStrobes()).toBe(false)
    expect(#chunks()).toBe(0)
    expect(engine.messages[1]).toContain("Blackout switch")
  end)

  it("toggles the blackout in the car's VM", function()
    lights.pogStart(ctx)
    announce({ kit = true, blackout = "switch" })
    expect(lights.toggleBlackout()).toBe(true)
    expect(lastChunk()).toContain('extensions.load("pog_lights")')
    expect(lastChunk()).toContain("blackout=true")
    expect(lights.effects().blackout).toBe(true)
    expect(lights.toggleBlackout()).toBe(false)
    expect(lastChunk()).toContain("blackout=false")
  end)

  it("runs the fitted strobe mode, kept dark under the blackout", function()
    lights.pogStart(ctx)
    announce({ kit = true, blackout = "switch", strobes = "all" })
    lights.toggleStrobes()
    expect(lastChunk()).toContain('strobe="all"')
    expect(lights.effects().strobe).toBe("all")
    lights.toggleBlackout()
    expect(lights.effects().strobe).toBeNil()
    expect(lastChunk():find("strobe=", 1, true)).toBeNil()
  end)

  it("switches off when the item is removed and sends again after a respawn", function()
    lights.pogStart(ctx)
    announce({ kit = true, strobes = "rear" })
    lights.toggleStrobes()
    local n = #chunks()
    announce({ kit = true, strobes = "rear" }, { respawned = true })
    expect(#chunks()).toBe(n + 1)
    expect(lastChunk()).toContain('strobe="rear"')
    announce({ kit = true })
    expect(lights.effects().strobe).toBeNil()
    expect(lastChunk():find("strobe=", 1, true)).toBeNil()
  end)

  it("gives a mild dazzle to a unit close behind only while the strobes run", function()
    lights.pogStart(ctx)
    announce({ kit = true, strobes = "rear" })
    local behind = { pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } }
    expect(lights.dazzle(behind)).toBe(0)
    lights.toggleStrobes()
    expect(lights.dazzle(behind) > 0).toBe(true)
  end)

  it("turns everything off on pogStop", function()
    lights.pogStart(ctx)
    announce({ kit = true, blackout = "switch" })
    lights.toggleBlackout()
    lights.pogStop(ctx)
    expect(lastChunk()).toContain("blackout=false")
    expect(lights.pogStatus().running).toBe(false)
    ctx = nil
  end)
end)

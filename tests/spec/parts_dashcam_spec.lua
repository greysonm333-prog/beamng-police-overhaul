-- pog_parts_dashcam: the rear dash cam render and overlay follow the loadout and the active camera.
local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, dashcam, ctx, car, carId

local REAR_CID = 12

local function tick(frames)
  for _ = 1, frames or 1 do core.scheduler.update(1 / 60) end
end

local function announce(loadout, vehId)
  core.events.emit("parts.loadoutChanged", { vehId = vehId or carId, loadout = loadout })
end

before_each(function()
  if dashcam and ctx then dashcam.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_parts_main = { LOADOUT_EVENT = "parts.loadoutChanged", loadout = function() return nil end }
  dashcam = load("lua/ge/extensions/pog/parts/dashcam.lua")
  core.config.defineAll(dashcam.SETTINGS)
  carId, car = engine.addVehicle({ model = "pickup", pos = { x = 10, y = 20, z = 0 } })
  car.vdataNodes = { [0] = { cid = 0, name = "ref" }, [REAR_CID] = { cid = REAR_CID, name = "pog_dcr" } }
  car.nodes[REAR_CID] = { x = 10, y = 21.5, z = 1.3 }
  engine.playerId = carId
  engine.camera.name = "pog_dashcam"
  ctx = Fake.context(core)
  _G.pog_parts_dashcam = dashcam
end)

describe("parts dashcam: split screen", function()
  it("draws the rear view under the dash cam view when the rear cam is fitted", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    tick(1)
    local v = engine.renderViews.pog_rearcam
    expect(v ~= nil).toBe(true)
    expect(v.namedTexTargetColor).toBe("pog_rearcam")
    expect(v.resolution.x).toBe(1152) -- 1920 x 0.6
    expect(v.resolution.y).toBe(324)  -- 1080 x 0.5 x 0.6
    expect(v.cameraMatrix.pos.y).toBeNear(21.5, 1e-9)
    expect(v.cameraMatrix.q.y < -0.9).toBe(true) -- looks backward (car faces +Y in the fake)
    expect(#engine.imageDraws).toBe(13)          -- 12 fade bands + the solid rest
    expect(engine.imageDraws[1].tex).toBe("#pog_rearcam")
    expect(engine.imageDraws[13].pmax.y).toBe(1080)
    expect(dashcam.splitEnabled()).toBe(true)
    expect(dashcam.pogStatus().frames).toBe(1)
  end)

  it("draws nothing with the front cam only, or in another camera", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "front" })
    tick(2)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    expect(dashcam.splitEnabled()).toBe(false)
    announce({ kit = true, dashcam = "both" })
    engine.camera.name = "orbit"
    tick(2)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    expect(#engine.imageDraws).toBe(0)
  end)

  it("frees the render view when the player leaves the dash cam view", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    tick(1)
    engine.camera.name = "orbit"
    tick(1)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    expect(engine.destroyedViews).toBe(1)
    expect(dashcam.pogStatus().viewActive).toBe(false)
  end)

  it("respects the split setting and the mirror setting", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    core.config.set("parts.dashcamSplit", false)
    tick(1)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    core.config.set("parts.dashcamSplit", true)
    core.config.set("parts.rearcamMirror", true)
    tick(1)
    expect(engine.imageDraws[1].uvmin.x).toBe(1)
    expect(engine.imageDraws[1].uvmax.x).toBe(0)
  end)

  it("stays off when the rear cam node is missing", function()
    car.vdataNodes = { [0] = { cid = 0, name = "ref" } }
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    tick(2)
    expect(engine.renderViews.pog_rearcam).toBeNil()
  end)

  it("turns itself off for this car after a failed draw, and retries after a respawn", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    _G.ui_imgui.ImDrawList_AddImage = function() error("no draw list") end
    tick(3)
    local st = dashcam.pogStatus()
    expect(st.failures).toBe(1)
    expect(st.disabled).toBe(true)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    announce({ kit = true, dashcam = "both" })
    expect(dashcam.pogStatus().disabled).toBe(false)
  end)

  it("ignores another car's loadout until the player is in it", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" }, carId + 100)
    tick(1)
    expect(engine.renderViews.pog_rearcam).toBeNil()
  end)

  it("removes everything on stop", function()
    dashcam.pogStart(ctx)
    announce({ kit = true, dashcam = "both" })
    tick(1)
    dashcam.pogStop(ctx)
    expect(engine.renderViews.pog_rearcam).toBeNil()
    expect(core.scheduler.count()).toBe(0)
    expect(dashcam.splitEnabled()).toBe(false)
  end)
end)

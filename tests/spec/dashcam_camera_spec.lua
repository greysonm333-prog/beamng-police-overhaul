-- Plumbing test of the dash cam mode against fakes of the engine's camera inputs.
local load = require("modfile")

local function fakeZoom()
  return { init = function() end, reset = function() end, update = function() end }
end

local saved = {}
local function install()
  for _, k in ipairs({ "vec3", "quatFromDir", "MoveManager", "extensions" }) do saved[k] = rawget(_G, k) end
  saved.zoom = package.loaded["core/cameraModes/manualzoom"]
  package.loaded["core/cameraModes/manualzoom"] = fakeZoom
  _G.vec3 = function(x, y, z) return { x = x, y = y, z = z } end
  _G.quatFromDir = function(d, u) return { dir = d, up = u } end
  _G.MoveManager = { yawRelative = 0, pitchRelative = 0, yawRight = 0, yawLeft = 0, pitchDown = 0, pitchUp = 0 }
end
local function uninstall()
  for k, v in pairs(saved) do
    if k == "zoom" then package.loaded["core/cameraModes/manualzoom"] = v else _G[k] = v end
  end
end

-- Car facing +Y: ref at origin, back node 1 m behind (-Y), left node 1 m to the left (-X).
local POS = { [0] = { 0, 0, 1 }, [1] = { 0, -1, 1 }, [2] = { -1, 0, 1 }, [7] = { 0, 1.8, 2.6 } }
local function fakeVeh()
  return { getId = function() return 42 end,
    getNodePositionXYZ = function(_, cid) local p = POS[cid]; return p[1], p[2], p[3] end }
end

describe("dash cam mode", function()
  before_each(function()
    install()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function()
      return { vdata = { nodes = { [7] = { cid = 7, name = "pog_dcf" }, [0] = { cid = 0, name = "ref" } } } }
    end } }
  end)

  it("is hidden on cars without a dash cam", function()
    local make = load("lua/ge/extensions/core/cameraModes/pog_dashcam.lua")
    expect(make({}).hidden).toBe(true)
    expect(make({ pogDashcam = true }).hidden).toBe(false)
    uninstall()
  end)

  it("sits at the dash cam node and looks forward, tipped down", function()
    local make = load("lua/ge/extensions/core/cameraModes/pog_dashcam.lua")
    local cam = make({ pogDashcam = true, pitchDeg = 20 })
    cam:setRefNodes(0, 2, 1)
    local data = { veh = fakeVeh(), pos = { x = 100, y = 200, z = 0 }, dt = 1 / 60, res = {} }
    expect(cam:update(data)).toBe(true)
    expect(data.res.pos.x).toBeNear(100, 1e-9)
    expect(data.res.pos.y).toBeNear(201.8, 1e-9)
    expect(data.res.pos.z).toBeNear(2.6, 1e-9)
    local d = data.res.rot.dir
    expect(d.y > 0.9).toBe(true)
    expect(d.z).toBeNear(-math.sin(math.rad(20)), 1e-9)
    uninstall()
  end)

  it("falls back to the car centre if the cam node is missing", function()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function() return { vdata = { nodes = {} } } end } }
    local make = load("lua/ge/extensions/core/cameraModes/pog_dashcam.lua")
    local cam = make({ pogDashcam = true })
    cam:setRefNodes(0, 2, 1)
    local data = { veh = fakeVeh(), pos = { x = 0, y = 0, z = 0 }, dt = 1 / 60, res = {} }
    expect(cam:update(data)).toBe(true)
    expect(data.res.pos.y).toBeNear(0, 1e-9)
    uninstall()
  end)

  it("tips further down while the rear view covers the bottom half", function()
    _G.pog_parts_dashcam = { splitEnabled = function() return true end }
    local make = load("lua/ge/extensions/core/cameraModes/pog_dashcam.lua")
    local layout = require("pog_lib/dashcam_view")
    local cam = make({ pogDashcam = true, rear = true })
    cam:setRefNodes(0, 2, 1)
    local data = { veh = fakeVeh(), pos = { x = 0, y = 0, z = 0 }, dt = 1 / 60, res = {} }
    cam:update(data)
    expect(data.res.rot.dir.z).toBeNear(-math.sin(math.rad(layout.SPLIT_PITCH_DEG)), 1e-9)
    local frontOnly = make({ pogDashcam = true, rear = false })
    frontOnly:setRefNodes(0, 2, 1)
    frontOnly:update(data)
    expect(data.res.rot.dir.z).toBeNear(-math.sin(math.rad(layout.FRONT_PITCH_DEG)), 1e-9)
    _G.pog_parts_dashcam = nil
    uninstall()
  end)
end)

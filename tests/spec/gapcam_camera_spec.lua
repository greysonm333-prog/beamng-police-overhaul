-- Plumbing test of the gap camera mode against fakes of the engine's camera inputs.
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

describe("gap camera mode", function()
  before_each(function()
    install()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function()
      return { vdata = { nodes = { [7] = { cid = 7, name = "pog_gc_t" }, [0] = { cid = 0, name = "ref" } } } }
    end } }
  end)

  it("is hidden on cars without the gap camera", function()
    local make = load("lua/ge/extensions/core/cameraModes/pog_gapcam.lua")
    expect(make({}).hidden).toBe(true)
    expect(make({ pogGapcam = true }).hidden).toBe(false)
    uninstall()
  end)

  it("sits at the pole tip and looks forward, tipped down", function()
    local make = load("lua/ge/extensions/core/cameraModes/pog_gapcam.lua")
    local cam = make({ pogGapcam = true, pitchDeg = 20 })
    cam:setRefNodes(0, 2, 1)
    local data = { veh = fakeVeh(), pos = { x = 100, y = 200, z = 0 }, dt = 1 / 60, res = {} }
    expect(cam:update(data)).toBe(true)
    expect(data.res.pos.x).toBeNear(100, 1e-9)
    expect(data.res.pos.y).toBeNear(201.8, 1e-9)
    expect(data.res.pos.z > 2.6).toBe(true)
    local d = data.res.rot.dir
    expect(d.y > 0.9).toBe(true)
    expect(d.z).toBeNear(-math.sin(math.rad(20)), 1e-9)
    uninstall()
  end)

  it("falls back to the car centre if the tip node is missing", function()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function() return { vdata = { nodes = {} } } end } }
    local make = load("lua/ge/extensions/core/cameraModes/pog_gapcam.lua")
    local cam = make({ pogGapcam = true })
    cam:setRefNodes(0, 2, 1)
    local data = { veh = fakeVeh(), pos = { x = 0, y = 0, z = 0 }, dt = 1 / 60, res = {} }
    expect(cam:update(data)).toBe(true)
    expect(data.res.pos.y).toBeNear(0, 1e-9)
    uninstall()
  end)
end)

-- Plumbing test of the gap camera mode against fakes of the engine's camera inputs. The rotation is vanilla
-- onboard.lua's code; these check what goes into it (signs of the look-around, the tip-down pitch), where the
-- view sits (on the pole's line, past the tip), that only the head is hidden while the view is active, and
-- the field of view from the tuning slider.
local load = require("modfile")

local zoomInits = {}
local function fakeZoom()
  return { init = function(_, fov, lo, hi) zoomInits[#zoomInits + 1] = { fov, lo, hi } end,
    reset = function() end, update = function() end }
end

-- Minimal vec3 with the methods the mode uses (names as in vanilla cameraModes).
local V = {}
V.__index = V
local function vec(x, y, z) return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V) end
function V:set(x, y, z) self.x, self.y, self.z = x, y, z end
function V:setSub2(a, b) self.x, self.y, self.z = a.x - b.x, a.y - b.y, a.z - b.z end
function V:squaredLength() return self.x * self.x + self.y * self.y + self.z * self.z end
function V:normalize()
  local l = math.sqrt(self:squaredLength())
  self.x, self.y, self.z = self.x / l, self.y / l, self.z / l
end
function V:setCross(a, b)
  self.x, self.y, self.z = a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x
end
function V:dot(b) return self.x * b.x + self.y * b.y + self.z * b.z end
function V:setRotate() self.x, self.y, self.z = 0, 0, 1 end -- level car: the rotated up is world up

-- Quats record the Euler steps applied to them.
local Q = {}
Q.__index = Q
Q.__mul = function(a, b)
  local steps = {}
  for _, s in ipairs(b.steps or {}) do steps[#steps + 1] = s end
  for _, s in ipairs(a.steps or {}) do steps[#steps + 1] = s end
  return setmetatable({ steps = steps, dir = b.dir or a.dir }, Q)
end

local saved = {}
local input -- the fake MoveManager
local function install()
  for _, k in ipairs({ "vec3", "quat", "quatFromDir", "quatFromEuler", "MoveManager", "extensions",
    "getObjectByID" }) do
    saved[k] = rawget(_G, k)
  end
  saved.zoom = package.loaded["core/cameraModes/manualzoom"]
  package.loaded["core/cameraModes/manualzoom"] = fakeZoom
  _G.vec3 = vec
  _G.quat = function() return setmetatable({ steps = {} }, Q) end
  _G.quatFromDir = function(d) return setmetatable({ steps = {}, dir = { x = d.x, y = d.y, z = d.z } }, Q) end
  _G.quatFromEuler = function(x, y, z) return setmetatable({ steps = { { x = x, y = y, z = z } } }, Q) end
  input = { yawRelative = 0, pitchRelative = 0, yawRight = 0, yawLeft = 0, pitchDown = 0, pitchUp = 0 }
  _G.MoveManager = input
end
local function uninstall()
  for k, v in pairs(saved) do
    if k == "zoom" then package.loaded["core/cameraModes/manualzoom"] = v else _G[k] = v end
  end
end

-- Car facing +Y: ref at origin, back node 1 m behind (-Y), left node 1 m to the left (-X), tip node 7,
-- knuckle node 6 (the pole runs 0.6 m back and 0.8 m up: unit direction (0, 0.6, 0.8)).
local POS = { [0] = { 0, 0, 1 }, [1] = { 0, -1, 1 }, [2] = { -1, 0, 1 }, [6] = { 0, 1.2, 1.8 },
  [7] = { 0, 1.8, 2.6 } }
local function fakeVeh(alphas)
  return { getId = function() return 42 end,
    getNodePositionXYZ = function(_, cid) local p = POS[cid]; return p[1], p[2], p[3] end,
    setMeshAlpha = function(_, alpha, mesh) alphas[mesh] = alpha end }
end

-- The yaw and pitch (radians) handed to rotateEuler: steps are roll (y slot), yaw (z slot), pitch (x slot).
local function yawPitch(rot)
  local s = rot.steps
  return s[2].z, s[3].x
end

describe("gap camera mode", function()
  local make, alphas, veh
  before_each(function()
    install()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function()
      return { vdata = { nodes = { [7] = { cid = 7, name = "pog_gc_t" }, [6] = { cid = 6, name = "pog_gc_k" },
        [0] = { cid = 0, name = "ref" } } } }
    end } }
    alphas = {}
    veh = fakeVeh(alphas)
    _G.getObjectByID = function(id) return id == 42 and veh or nil end
    make = load("lua/ge/extensions/core/cameraModes/pog_gapcam.lua")
  end)

  local function frame(cam, dt)
    local data = { veh = veh, pos = { x = 100, y = 200, z = 0 }, dt = dt or 1 / 60, res = {} }
    local ok = cam:update(data)
    return ok, data
  end

  it("is hidden on cars without the gap camera", function()
    expect(make({}).hidden).toBe(true)
    expect(make({ pogGapcam = true }).hidden).toBe(false)
    uninstall()
  end)

  it("sits on the pole's line just past the tip (its blind spot) and looks forward, tipped down", function()
    local cam = make({ pogGapcam = true, pitchDeg = 20 })
    cam:setRefNodes(0, 2, 1)
    local ok, data = frame(cam)
    expect(ok).toBe(true)
    expect(data.res.pos.x).toBeNear(100, 1e-9)
    expect(data.res.pos.y).toBeNear(201.8 + 0.6 * 0.10, 1e-9)
    expect(data.res.pos.z).toBeNear(2.6 + 0.8 * 0.10, 1e-9)
    expect(data.res.rot.dir.y).toBeNear(1, 1e-9)
    local yaw, pitch = yawPitch(data.res.rot)
    expect(yaw).toBeNear(0, 1e-9)
    expect(pitch).toBeNear(math.rad(20), 1e-9)
    uninstall()
  end)

  it("turns with the same signs as vanilla onboard: mouse like the keys, mouse up looks up", function()
    local cam = make({ pogGapcam = true, pitchDeg = 14 })
    cam:setRefNodes(0, 2, 1)
    input.yawRelative = 1 -- mouse right
    local _, data = frame(cam)
    local yaw = yawPitch(data.res.rot)
    expect(yaw).toBeNear(math.rad(10), 1e-9)
    input.yawRelative, input.yawRight = 0, 1 -- right key: same way
    _, data = frame(cam, 0.1)
    yaw = yawPitch(data.res.rot)
    expect(yaw).toBeNear(math.rad(20), 1e-9)
    input.yawRight, input.pitchRelative = 0, 1 -- mouse pitch as in onboard.lua: less tip-down
    _, data = frame(cam)
    local _, pitch = yawPitch(data.res.rot)
    expect(pitch).toBeNear(math.rad(14 - 10), 1e-9)
    input.pitchRelative, input.pitchDown = 0, 1 -- down key: more tip-down
    _, data = frame(cam, 0.1)
    _, pitch = yawPitch(data.res.rot)
    expect(pitch).toBeNear(math.rad(14), 1e-9)
    uninstall()
  end)

  it("hides only the camera head while active (the pole stays) and shows it when the view changes", function()
    local cam = make({ pogGapcam = true })
    cam:setRefNodes(0, 2, 1)
    frame(cam)
    expect(alphas.pog_gapcam_head).toBe(0)
    expect(alphas.pog_gapcam_pole).toBeNil()
    expect(alphas.pog_gapcam_mount).toBeNil()
    cam:onCameraChanged(false)
    expect(alphas.pog_gapcam_head).toBe(1)
    alphas.pog_gapcam_head = nil
    frame(cam)
    expect(alphas.pog_gapcam_head).toBe(0) -- active again: hidden again
    uninstall()
  end)

  it("takes the field of view from the tuning slider, also after a respawn changes it", function()
    for k in pairs(zoomInits) do zoomInits[k] = nil end
    local cam = make({ pogGapcam = true, fov = 90 })
    expect(zoomInits[#zoomInits][1]).toBe(90)
    cam.fov = 140 -- vanilla initCam merges the new jbeam entry, then calls this
    cam:onVehicleCameraConfigChanged()
    expect(zoomInits[#zoomInits][1]).toBe(140)
    expect(zoomInits[#zoomInits][3] >= 150).toBe(true)
    cam.fov = "$pog_gc_fov" -- unresolved: default
    cam:onVehicleCameraConfigChanged()
    expect(zoomInits[#zoomInits][1]).toBe(115)
    uninstall()
  end)

  it("falls back to the car centre if the tip node is missing, and hides nothing", function()
    _G.extensions = { core_vehicle_manager = { getVehicleData = function() return { vdata = { nodes = {} } } end } }
    local cam = make({ pogGapcam = true })
    cam:setRefNodes(0, 2, 1)
    local ok, data = frame(cam)
    expect(ok).toBe(true)
    expect(data.res.pos.y).toBeNear(200, 1e-9)
    expect(next(alphas)).toBeNil()
    uninstall()
  end)
end)

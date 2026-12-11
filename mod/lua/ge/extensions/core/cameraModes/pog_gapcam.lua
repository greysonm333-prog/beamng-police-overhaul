-- POG gap camera view: a vehicle camera mode that looks from the camera on the gap cam pole.
--
-- BeamNG's camera system (core/camera.lua) creates one camera of every file in this folder for
-- each vehicle, passing the vehicle's jbeam "cameras" entry of the same name as its config. The
-- gap camera part adds "cameras": { "pog_gapcam": { "pogGapcam": true, ... } }, so the view is
-- only offered on cars with the camera fitted (hidden otherwise). The pole tip node (pog_gc_t,
-- added by pog_parts_mount) is found by name in the vehicle data once per spawn.
--
-- This file runs inside the engine's camera system, like vanilla modes. The car frame, the
-- look-around input and the rotation are vanilla 0.40.6 cameraModes/onboard.lua's own code, so
-- mouse and keys turn the view the same way as in the game's other cameras. (Our first version
-- used its own vector maths and input signs and panned the wrong way, Greyson 2026-12-10.)
--
-- The view sits on the pole's own line just past the tip (pog_lib/gapcam_view.axisPos), so the pole
-- runs straight away from the eye and stays out of sight like the stick under a real 360 camera, with
-- no near-plane cut (Greyson 2026-12-11; the 2026-12-10 version hid the pole instead). Only the camera
-- head is hidden while the view is active (obj:setMeshAlpha, the call the gun uses for glass, verified
-- in game run 4), since the eye sits inside it; it shows again when the view changes.
-- Field of view: the "Camera field of view" tuning slider (jbeam variable $pog_gc_fov in the cameras
-- entry), and the zoom keys live.
-- Unverified in game: the blind spot look, the head hiding, the look-around.

local view = require("pog_lib/gapcam_view")
local manualzoom = require("core/cameraModes/manualzoom")

local TIP_NODE = "pog_gc_t"
local KNUCKLE_NODE = "pog_gc_k"
local MOUSE_DEG_PER_UNIT = 10      -- vanilla onboard: 10 x relative mouse, 100 deg/s keys
local KEY_DEG_PER_S = 100
local MAX_LOOK_PITCH_DEG = 60
local HIDDEN_MESHES = { "pog_gapcam_head" }
local REHIDE_S = 1                 -- re-apply the hiding this often (a reset or respawn shows meshes again)

local vecZ = vec3(0, 0, 1)
local ref, left, back = vec3(), vec3(), vec3()
local dir, camLeft, camUp, rotatedUp = vec3(), vec3(), vec3(), vec3()

-- vanilla onboard.lua rotateEuler
local function rotateEuler(x, y, z, q)
  q = q or quat()
  q = quatFromEuler(0, z, 0) * q
  q = quatFromEuler(0, 0, x) * q
  q = quatFromEuler(y, 0, 0) * q
  return q
end

local C = {}
C.__index = C

function C:init()
  self.hidden = self.pogGapcam ~= true
  self.icon = "info"
  self.pitchDeg = tonumber(self.pitchDeg) or view.DEFAULT_PITCH_DEG
  self.manualzoom = manualzoom()
  self:applyFov()
  self:reset()
end

-- The jbeam fov (tuning slider) as the zoom's start value, within the zoom limits.
function C:applyFov()
  local fov = tonumber(self.fov) or view.DEFAULT_FOV_DEG
  self.fov = math.max(view.FOV_MIN_DEG, math.min(view.FOV_MAX_DEG, fov))
  self.manualzoom:init(self.fov, view.FOV_MIN_DEG, view.FOV_MAX_DEG)
end

-- core/camera merges the new jbeam entry into this object first (vanilla initCam), e.g. after the
-- field of view slider respawns the car.
function C:onVehicleCameraConfigChanged()
  self.hidden = self.pogGapcam ~= true
  self.nodesFor, self.tipCid, self.knuckleCid = nil, nil, nil
  self:applyFov()
end

function C:reset()
  self.camRot = { x = 0, y = 0 } -- deg; x: + turns right, y: + tips down (vanilla onboard)
  self.manualzoom:reset()
end

function C:setRefNodes(centerNodeID, leftNodeID, backNodeID)
  self.refNodes = { ref = centerNodeID, left = leftNodeID, back = backNodeID }
end

-- Show or hide the pole and head of the car with id `vid`.
local function setMeshesAlpha(vid, alpha)
  local veh = vid and getObjectByID and getObjectByID(vid) -- vanilla global, as pog_adapter uses it
  if not veh then return end
  for _, mesh in ipairs(HIDDEN_MESHES) do
    pcall(function() veh:setMeshAlpha(alpha, mesh) end)
  end
end

function C:onCameraChanged(focused)
  if not focused and self.hiddenVid then
    setMeshesAlpha(self.hiddenVid, 1)
    self.hiddenVid, self.hideAge = nil, nil
  end
end

local function hidePole(self, veh, dt)
  local vid = veh:getId()
  self.hideAge = (self.hideAge or REHIDE_S) + (dt or 0)
  if self.hiddenVid == vid and self.hideAge < REHIDE_S then return end
  if self.hiddenVid and self.hiddenVid ~= vid then setMeshesAlpha(self.hiddenVid, 1) end
  for _, mesh in ipairs(HIDDEN_MESHES) do
    pcall(function() veh:setMeshAlpha(0, mesh) end)
  end
  self.hiddenVid, self.hideAge = vid, 0
end

-- The tip and knuckle node cids, looked up by name in the vehicle data (cached per vehicle data table).
local function findNodes(self, veh)
  local vm = extensions.core_vehicle_manager
  local data = vm and vm.getVehicleData and vm.getVehicleData(veh:getId())
  local vdata = data and data.vdata
  if not vdata then return nil end
  if self.nodesFor ~= vdata then
    self.nodesFor, self.tipCid, self.knuckleCid = vdata, nil, nil
    for cid, node in pairs(vdata.nodes or {}) do
      if type(node) == "table" then
        if node.name == TIP_NODE then self.tipCid = node.cid or cid end
        if node.name == KNUCKLE_NODE then self.knuckleCid = node.cid or cid end
      end
    end
  end
  return self.tipCid, self.knuckleCid
end

local function xyz(veh, cid)
  local x, y, z = veh:getNodePositionXYZ(cid)
  return { x = x, y = y, z = z }
end

function C:update(data)
  local veh = data.veh
  if not veh or not self.refNodes then return false end
  local mm = MoveManager
  self.camRot.x = self.camRot.x + MOUSE_DEG_PER_UNIT * mm.yawRelative
    + KEY_DEG_PER_S * data.dt * (mm.yawRight - mm.yawLeft)
  self.camRot.y = self.camRot.y - MOUSE_DEG_PER_UNIT * mm.pitchRelative
    + KEY_DEG_PER_S * data.dt * (mm.pitchDown - mm.pitchUp)
  self.camRot.y = math.max(-MAX_LOOK_PITCH_DEG, math.min(MAX_LOOK_PITCH_DEG, self.camRot.y))
  self.manualzoom:update(data)

  -- car frame, as vanilla onboard.lua builds it
  ref:set(veh:getNodePositionXYZ(self.refNodes.ref))
  left:set(veh:getNodePositionXYZ(self.refNodes.left))
  back:set(veh:getNodePositionXYZ(self.refNodes.back))
  dir:setSub2(ref, back)
  camLeft:setSub2(ref, left)
  if dir:squaredLength() == 0 or camLeft:squaredLength() == 0 then return false end
  dir:normalize()
  camLeft:normalize()
  camUp:setCross(camLeft, dir) -- = -(dir x camLeft), vanilla's camUp
  camUp:normalize()

  local qdir = quatFromDir(dir)
  rotatedUp:setRotate(qdir, vecZ)
  local roll = math.atan2(rotatedUp:dot(camLeft), rotatedUp:dot(camUp))
  local yaw = self.camRot.x + (data.lookBack and 180 or 0)
  qdir = rotateEuler(math.rad(yaw), math.rad(self.pitchDeg + self.camRot.y), roll, qdir)

  local up = { x = camUp.x, y = camUp.y, z = camUp.z }
  local tipCid, knuckleCid = findNodes(self, veh)
  local tip = tipCid and xyz(veh, tipCid)
  local lens = tip and knuckleCid and view.axisPos(xyz(veh, knuckleCid), tip)
    or view.lensPos(tip or xyz(veh, self.refNodes.ref), up)
  data.res.pos = vec3(data.pos.x + lens.x, data.pos.y + lens.y, data.pos.z + lens.z)
  data.res.rot = qdir
  if tipCid then hidePole(self, veh, data.dt) end
  return true
end

-- DO NOT CHANGE CLASS IMPLEMENTATION BELOW (same constructor shape as vanilla modes)

return function(...)
  local o = ... or {}
  setmetatable(o, C)
  o:init()
  return o
end

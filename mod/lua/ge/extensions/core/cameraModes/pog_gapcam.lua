-- POG gap camera view: a vehicle camera mode that looks from the camera on the gap cam pole.
--
-- BeamNG's camera system (core/camera.lua) creates one camera of every file in this folder for
-- each vehicle, passing the vehicle's jbeam "cameras" entry of the same name as its config. The
-- gap camera part adds "cameras": { "pog_gapcam": { "pogGapcam": true, ... } }, so the view is
-- only offered on cars with the camera fitted (hidden otherwise). The pole tip node (pog_gc_t,
-- added by pog_parts_mount) is found by name in the vehicle data once per spawn.
--
-- This file runs inside the engine's camera system, like vanilla modes (structure follows vanilla
-- 0.40.6 cameraModes/onboard.lua); the view math is in pog_lib/gapcam_view (unit-tested).
-- Unverified in game: all of it.

local view = require("pog_lib/gapcam_view")
local manualzoom = require("core/cameraModes/manualzoom")

local TIP_NODE = "pog_gc_t"
local MOUSE_DEG_PER_UNIT = 10      -- same feel as vanilla onboard: 10 x relative mouse, 100 deg/s keys
local KEY_DEG_PER_S = 100

local C = {}
C.__index = C

function C:init()
  self.hidden = self.pogGapcam ~= true
  self.icon = "info"
  self.fov = self.fov or view.DEFAULT_FOV_DEG
  self.pitchDeg = self.pitchDeg or view.DEFAULT_PITCH_DEG
  self.manualzoom = manualzoom()
  self.manualzoom:init(self.fov)
  self:reset()
end

function C:onVehicleCameraConfigChanged()
  self.hidden = self.pogGapcam ~= true
  self.tipCid, self.tipFor = nil, nil
end

function C:reset()
  self.look = { yaw = 0, pitch = 0 }
  self.manualzoom:reset()
end

function C:setRefNodes(centerNodeID, leftNodeID, backNodeID)
  self.refNodes = { ref = centerNodeID, left = leftNodeID, back = backNodeID }
end

-- The tip node's cid, looked up by name in the vehicle data (cached per vehicle data table).
local function findTip(self, veh)
  local vm = extensions.core_vehicle_manager
  local data = vm and vm.getVehicleData and vm.getVehicleData(veh:getId())
  local vdata = data and data.vdata
  if not vdata then return nil end
  if self.tipFor == vdata then return self.tipCid end
  self.tipFor, self.tipCid = vdata, nil
  for cid, node in pairs(vdata.nodes or {}) do
    if type(node) == "table" and node.name == TIP_NODE then
      self.tipCid = node.cid or cid
      break
    end
  end
  return self.tipCid
end

local function xyz(veh, cid)
  local x, y, z = veh:getNodePositionXYZ(cid)
  return { x = x, y = y, z = z }
end

function C:update(data)
  local veh = data.veh
  if not veh or not self.refNodes then return false end
  self.look.yaw = self.look.yaw - MOUSE_DEG_PER_UNIT * MoveManager.yawRelative
    - KEY_DEG_PER_S * data.dt * (MoveManager.yawRight - MoveManager.yawLeft)
  self.look.pitch = self.look.pitch + MOUSE_DEG_PER_UNIT * MoveManager.pitchRelative
    + KEY_DEG_PER_S * data.dt * (MoveManager.pitchDown - MoveManager.pitchUp)
  self.look.pitch = math.max(-60, math.min(60, self.look.pitch))
  self.manualzoom:update(data)

  local ref, left, back = xyz(veh, self.refNodes.ref), xyz(veh, self.refNodes.left), xyz(veh, self.refNodes.back)
  local fwd = { x = ref.x - back.x, y = ref.y - back.y, z = ref.z - back.z }
  local toLeft = { x = left.x - ref.x, y = left.y - ref.y, z = left.z - ref.z }
  local up = { x = fwd.y * toLeft.z - fwd.z * toLeft.y, y = fwd.z * toLeft.x - fwd.x * toLeft.z,
    z = fwd.x * toLeft.y - fwd.y * toLeft.x }
  local dir, viewUp = view.direction(fwd, up, { pitchDeg = self.pitchDeg + self.look.pitch,
    yawDeg = self.look.yaw, lookBack = data.lookBack })
  if not dir then return false end

  local tipCid = findTip(self, veh)
  local lens = tipCid and view.lensPos(xyz(veh, tipCid), up) or view.lensPos(ref, up)
  data.res.pos = vec3(data.pos.x + lens.x, data.pos.y + lens.y, data.pos.z + lens.z)
  data.res.rot = quatFromDir(vec3(dir.x, dir.y, dir.z), vec3(viewUp.x, viewUp.y, viewUp.z))
  return true
end

-- DO NOT CHANGE CLASS IMPLEMENTATION BELOW (same constructor shape as vanilla modes)

return function(...)
  local o = ... or {}
  setmetatable(o, C)
  o:init()
  return o
end

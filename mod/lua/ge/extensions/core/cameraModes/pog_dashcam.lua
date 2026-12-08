-- POG dash cam view: a vehicle camera mode that looks forward from the front dash cam.
--
-- Same mechanism as pog_gapcam.lua: the dash cam part adds "cameras": { "pog_dashcam":
-- { "pogDashcam": true, "rear": <bool>, ... } }, so the view only exists on cars with a dash cam.
-- The camera sits at node pog_dcf (added by pog_parts_mount behind the top of the windshield),
-- tipped down so the hood shows in the lower half of the screen. With the rear cam fitted,
-- pog_parts_dashcam draws the rear view over the bottom half while this camera is active
-- (pog_lib/dashcam_view has the layout).
--
-- Unverified in game: all of it.

local view = require("pog_lib/gapcam_view")
local layout = require("pog_lib/dashcam_view")
local manualzoom = require("core/cameraModes/manualzoom")

local MOUSE_DEG_PER_UNIT = 10      -- same feel as vanilla onboard: 10 x relative mouse, 100 deg/s keys
local KEY_DEG_PER_S = 100
local LOOK_LIMIT_DEG = 60

local C = {}
C.__index = C

function C:init()
  self.hidden = self.pogDashcam ~= true
  self.icon = "info"
  self.fov = self.fov or layout.FRONT_FOV_DEG
  self.pitchDeg = self.pitchDeg or layout.FRONT_PITCH_DEG
  self.manualzoom = manualzoom()
  self.manualzoom:init(self.fov)
  self:reset()
end

function C:onVehicleCameraConfigChanged()
  self.hidden = self.pogDashcam ~= true
  self.camCid, self.camFor = nil, nil
end

function C:reset()
  self.look = { yaw = 0, pitch = 0 }
  self.manualzoom:reset()
end

function C:setRefNodes(centerNodeID, leftNodeID, backNodeID)
  self.refNodes = { ref = centerNodeID, left = leftNodeID, back = backNodeID }
end

-- The front dash cam node's cid, looked up by name in the vehicle data (cached per vehicle data).
local function findCam(self, veh)
  local vm = extensions.core_vehicle_manager
  local data = vm and vm.getVehicleData and vm.getVehicleData(veh:getId())
  local vdata = data and data.vdata
  if not vdata then return nil end
  if self.camFor == vdata then return self.camCid end
  self.camFor, self.camCid = vdata, nil
  for cid, node in pairs(vdata.nodes or {}) do
    if type(node) == "table" and node.name == layout.FRONT_NODE then
      self.camCid = node.cid or cid
      break
    end
  end
  return self.camCid
end

-- True while pog_parts_dashcam draws the rear view (mod running, split screen setting on).
local function splitOn()
  local dc = rawget(_G, "pog_parts_dashcam")
  return type(dc) == "table" and type(dc.splitEnabled) == "function" and dc.splitEnabled() == true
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
  self.look.yaw = math.max(-LOOK_LIMIT_DEG, math.min(LOOK_LIMIT_DEG, self.look.yaw))
  self.look.pitch = math.max(-LOOK_LIMIT_DEG, math.min(LOOK_LIMIT_DEG, self.look.pitch))
  self.manualzoom:update(data)

  local ref, left, back = xyz(veh, self.refNodes.ref), xyz(veh, self.refNodes.left), xyz(veh, self.refNodes.back)
  local fwd = { x = ref.x - back.x, y = ref.y - back.y, z = ref.z - back.z }
  local toLeft = { x = left.x - ref.x, y = left.y - ref.y, z = left.z - ref.z }
  local up = { x = fwd.y * toLeft.z - fwd.z * toLeft.y, y = fwd.z * toLeft.x - fwd.x * toLeft.z,
    z = fwd.x * toLeft.y - fwd.y * toLeft.x }
  local pitch = layout.frontPitch(self.pitchDeg, self.rear == true and splitOn())
  local dir, viewUp = view.direction(fwd, up, { pitchDeg = pitch + self.look.pitch,
    yawDeg = self.look.yaw, lookBack = data.lookBack })
  if not dir then return false end

  local camCid = findCam(self, veh)
  local p = camCid and xyz(veh, camCid) or ref
  data.res.pos = vec3(data.pos.x + p.x, data.pos.y + p.y, data.pos.z + p.z)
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

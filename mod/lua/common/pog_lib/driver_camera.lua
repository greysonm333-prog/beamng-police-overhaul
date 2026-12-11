--- The driver's head node of a car, from its jbeam camera data (pure, unit-tested).
--
-- Every vanilla car puts its driver camera where the driver dummy's eyes are, so this node is "the dummy's head"
-- that the player's gun hand and the window choice are measured from (Greyson 2026-12-11: "the origin of
-- shooting is inconsistent across cars ... maybe based on location of human dummy").
--
-- 0.40.6 jbeam (lua/common/jbeam/sections/camera.lua) renames "camerasInternal" to cameras.onboard and removes
-- the old key, adds cameras.driver = { seatId, camNodeID, seatSide } for the onboard camera named "driver", and
-- moves seat cameras to cameras.occupant[seatId] (with defaultPermissionMode "driver" for the driver's seat).
-- The mod used to read v.data.camerasInternal (as vanilla sounds.lua still does), found nothing on any car and
-- guessed the head from the car's box. Order here: the game's driver entry, the driver's occupant seat, an
-- onboard camera named "driver", then the old camerasInternal layout (older versions, old mod cars).
local M = {}

local function node(cam)
  local cid = type(cam) == "table" and tonumber(cam.camNodeID) or nil
  return cid
end

--- data = the car's jbeam data (v.data in the vehicle VM). Returns { cid, source } or nil.
function M.find(data)
  if type(data) ~= "table" then return nil end
  local cams = type(data.cameras) == "table" and data.cameras or {}
  if node(cams.driver) then return { cid = node(cams.driver), source = "cameras.driver" } end
  if type(cams.occupant) == "table" then
    local ids = {}
    for id, cam in pairs(cams.occupant) do
      if type(cam) == "table" and cam.defaultPermissionMode == "driver" and node(cam) then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b) return tostring(a) < tostring(b) end) -- the same seat every time
    if ids[1] then return { cid = node(cams.occupant[ids[1]]), source = "cameras.occupant." .. tostring(ids[1]) } end
  end
  if type(cams.onboard) == "table" then
    for _, cam in pairs(cams.onboard) do
      if type(cam) == "table" and cam.name == "driver" and node(cam) then
        return { cid = node(cam), source = "cameras.onboard.driver" }
      end
    end
  end
  if type(data.camerasInternal) == "table" then
    for _, cam in pairs(data.camerasInternal) do
      if node(cam) then return { cid = node(cam), source = "camerasInternal" } end
    end
  end
  return nil
end

return M

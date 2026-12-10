-- pog_lib/gapcam_view: the gap camera view's numbers and lens position. Pure math, plain {x, y, z} tables.
--
-- The view sits at the camera on the pole tip and looks the way the car faces, tipped down so the car stays
-- in frame (like a reframed 360 clip from a pole cam), plus the player's look-around. The rotation itself is
-- vanilla onboard.lua's code in core/cameraModes/pog_gapcam.lua (our own vector version panned the wrong
-- way, 2026-12-10).
--
--   local pos = view.lensPos(tipPos, carUp)

local M = {}

M.DEFAULT_PITCH_DEG = 14   -- tipped down so the roof and the road behind the car stay in view
M.DEFAULT_FOV_DEG = 115    -- wide, like a reframed 360 clip
M.LENS_UP = 0.10           -- m above the tip node: the lens centre in pog_gapcam_head (make_pog_meshes.py)

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

local function scale(a, s) return { x = a.x * s, y = a.y * s, z = a.z * s } end

local function addv(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

local function normalize(a)
  local l = math.sqrt(dot(a, a))
  if l < 1e-9 then return nil end
  return scale(a, 1 / l)
end
M.normalize = normalize

-- Lens position from the tip node (both relative to the same origin) and the car's up vector.
function M.lensPos(tip, up)
  local u = up and normalize(up) or { x = 0, y = 0, z = 1 }
  return addv(tip, scale(u, M.LENS_UP))
end

return M

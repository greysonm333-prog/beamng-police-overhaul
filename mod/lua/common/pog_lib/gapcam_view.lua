-- pog_lib/gapcam_view: the gap camera view's numbers and lens position. Pure math, plain {x, y, z} tables.
--
-- The view sits at the camera on the pole tip and looks the way the car faces, tipped down so the car stays
-- in frame (like a reframed 360 clip from a pole cam), plus the player's look-around. The rotation itself is
-- vanilla onboard.lua's code in core/cameraModes/pog_gapcam.lua (our own vector version panned the wrong
-- way, 2026-12-10).
--
--   local pos = view.axisPos(knucklePos, tipPos)   -- on the pole's own line, just past the tip
--   local pos = view.lensPos(tipPos, carUp)         -- fallback: straight above the tip
--
-- Blind spot (Greyson 2026-12-11: show the stick, but let it vanish into the camera's blind spot instead
-- of a sharp clip edge): a 360 camera cannot see the stick right below it. The view sits on the pole's
-- axis, LENS_ON_AXIS past the tip, so the pole runs straight away from the eye. The pole mesh is an open
-- tube (no end caps, make_pog_meshes.py), so seen down its own axis it covers nothing; when the pole
-- flexes it shows only as a thin line running into the mount.

local M = {}

M.DEFAULT_PITCH_DEG = 14   -- tipped down so the roof and the road behind the car stay in view
M.DEFAULT_FOV_DEG = 115    -- wide, like a reframed 360 clip
M.LENS_UP = 0.10           -- m above the tip node: the lens centre in pog_gapcam_head (make_pog_meshes.py)
M.LENS_ON_AXIS = 0.10      -- m past the tip along the pole: about where the lenses are
M.FOV_MIN_DEG = 30         -- zoom limits (the tuning slider is 60..150)
M.FOV_MAX_DEG = 150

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

-- Eye position on the pole's line (knuckle -> tip), LENS_ON_AXIS past the tip. nil if the two coincide.
function M.axisPos(knuckle, tip)
  local d = normalize({ x = tip.x - knuckle.x, y = tip.y - knuckle.y, z = tip.z - knuckle.z })
  if not d then return nil end
  return addv(tip, scale(d, M.LENS_ON_AXIS))
end

return M

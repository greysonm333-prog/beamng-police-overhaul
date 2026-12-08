-- pog_lib/gapcam_view: where the gap camera view looks. Pure math, plain {x, y, z} tables.
--
-- The view sits at the camera on the pole tip and looks the way the car faces, tipped down so
-- the car stays in frame (like a reframed 360 clip from a pole cam), plus the player's mouse
-- look. Used by the camera mode core/cameraModes/pog_gapcam.lua.
--
--   local dir, up = view.direction(fwd, up, { pitchDeg = 14, yawDeg = 0, lookBack = false })

local M = {}

M.DEFAULT_PITCH_DEG = 14   -- tipped down so the roof and the road behind the car stay in view
M.DEFAULT_FOV_DEG = 115    -- wide, like a reframed 360 clip
M.LENS_UP = 0.06           -- m above the tip node (the lens sits above the pole end)
M.MAX_PITCH_DEG = 85

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

local function cross(a, b)
  return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end

local function scale(a, s) return { x = a.x * s, y = a.y * s, z = a.z * s } end

local function addv(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

local function normalize(a)
  local l = math.sqrt(dot(a, a))
  if l < 1e-9 then return nil end
  return scale(a, 1 / l)
end
M.normalize = normalize

-- Rotate v about the unit axis k by angle a (Rodrigues).
local function rotate(v, k, a)
  local c, s = math.cos(a), math.sin(a)
  return addv(addv(scale(v, c), scale(cross(k, v), s)), scale(k, dot(k, v) * (1 - c)))
end

-- View direction and up vector. fwd/up are the car's forward and up (need not be exactly
-- orthogonal); opts.pitchDeg tips the view down, opts.yawDeg turns it left (+) / right (-),
-- opts.lookBack turns it around. Returns nil when the car frame is degenerate.
function M.direction(fwd, up, opts)
  opts = opts or {}
  local f = normalize(fwd)
  local u0 = up and normalize(up)
  if not f or not u0 then return nil end
  local left = normalize(cross(u0, f))
  if not left then return nil end
  local u = cross(f, left)
  local yaw = math.rad(opts.yawDeg or 0) + (opts.lookBack and math.pi or 0)
  local pitch = math.rad(math.max(-M.MAX_PITCH_DEG, math.min(M.MAX_PITCH_DEG, opts.pitchDeg or M.DEFAULT_PITCH_DEG)))
  local d = rotate(f, u, yaw)
  local side = normalize(cross(u, d)) or left
  d = rotate(d, side, pitch)          -- positive pitch tips the view down
  local viewUp = normalize(cross(d, side)) or u
  return d, viewUp
end

-- Lens position from the tip node (both relative to the same origin) and the car's up vector.
function M.lensPos(tip, up)
  local u = up and normalize(up) or { x = 0, y = 0, z = 1 }
  return addv(tip, scale(u, M.LENS_UP))
end

return M

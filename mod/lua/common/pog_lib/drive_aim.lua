--- Drive-by aiming (pure, unit-tested): where the player aims from their car and whether the shot is allowed.
--
-- Greyson, 2026-12-08: the run-4 aiming (a lagging 3D reticle, cursor aim in third person, own-car probes from
-- the vehicle VM) felt janky; a new, simpler way to aim, realism optional. Modelled on how car-combat games do
-- it (GTA-style drive-bys, Scraps' "aim where the camera looks, the gun follows"):
--
--   * The crosshair is fixed on the screen (HUD): the centre in first person, a little above the centre in
--     third person so it sits over the car instead of on it. The camera aims; nothing lags behind it.
--   * The aim point is what lies under the crosshair: a ray from the camera through the crosshair that
--     ignores your own car (castRayStatic for the world, box tests for other cars).
--   * The round leaves from a hidden muzzle just outside the window on the side you aim at (driver or
--     passenger window) and flies to the aim point, so it lands under the crosshair.
--   * Zones instead of probes: no shot within frontBlockDeg of straight ahead (the windshield) or when the line
--     from the muzzle to the aim point runs through your own car; a closed, unbroken side window breaks on the
--     first shot (yellow crosshair); open or broken = clear (white).
local B = require("pog_lib/ballistics")

local M = {}

M.FRONT_BLOCK_DEG = 25   -- default: no shots this close to straight ahead (through the windshield)
M.TP_RAISE = 0.18        -- third person: crosshair height above the screen centre, fraction of half the height
M.MUZZLE_OUT = 0.25      -- m beyond the side of the car's box
M.MUZZLE_UP = 0.08       -- m above the driver's eye
M.OWN_BOX_SHRINK = 0.15  -- m: the own-car test uses a slightly smaller box (mirrors, rounded corners)
M.RANGE = 400            -- m: aim ray length; beyond it the aim point is this far along the ray

local WORLD_UP = { x = 0, y = 0, z = 1 }

--- Car frame from its forward vector: forward and right levelled against world up, up = right x forward.
function M.frame(fwd)
  local f = B.norm({ x = fwd.x, y = fwd.y, z = 0 }) or { x = 0, y = 1, z = 0 }
  local r = { x = f.y * WORLD_UP.z - f.z * WORLD_UP.y, y = f.z * WORLD_UP.x - f.x * WORLD_UP.z,
    z = f.x * WORLD_UP.y - f.y * WORLD_UP.x }
  r = B.norm(r) or { x = 1, y = 0, z = 0 }
  local u = { x = r.y * f.z - r.z * f.y, y = r.z * f.x - r.x * f.z, z = r.x * f.y - r.y * f.x }
  return { fwd = f, right = r, up = u }
end

--- Components of v along the frame (forward, right, up).
function M.toLocal(v, fr)
  return B.dot(v, fr.fwd), B.dot(v, fr.right), B.dot(v, fr.up)
end

function M.fromLocal(fr, f, r, u)
  return B.add(B.add(B.scale(fr.fwd, f), B.scale(fr.right, r)), B.scale(fr.up, u))
end

--- Horizontal angle of v from the car's forward direction, degrees (positive = to the right).
function M.yawDeg(v, fr)
  local f, r = M.toLocal(v, fr)
  return math.deg(math.atan2(r, f))
end

--- The aim ray: from the camera through the crosshair. cam = { pos, fwd, up, fovDeg (vertical) }.
-- First person aims through the screen centre; third person through a point raised by `raise` (fraction of
-- half the screen height).
function M.aimRay(cam, inside, raise)
  if inside or not cam.up then return cam.pos, cam.fwd end
  local halfTan = math.tan(math.rad((cam.fovDeg or 60) * 0.5))
  local d = B.norm(B.add(cam.fwd, B.scale(cam.up, (raise or M.TP_RAISE) * halfTan)))
  return cam.pos, d or cam.fwd
end

--- Half width of a box (center, axes, half) across the given direction.
function M.halfWidth(box, right)
  local w = 0
  for i = 1, 3 do w = w + math.abs(B.dot(box.axes[i], right)) * box.half[i] end
  return w
end

--- The hidden muzzle: just outside the car's side on `side` (+1 right, -1 left), level with the driver's eye.
-- eye = { f, u } car-frame offsets of the driver's eye from the car position (nil: a guess near the B-pillar).
function M.muzzle(carPos, fr, eye, side, halfWidth)
  local f = eye and eye.f or -0.3
  local u = (eye and eye.u or 0.9) + M.MUZZLE_UP
  return B.add(carPos, M.fromLocal(fr, f, side * (halfWidth + M.MUZZLE_OUT), u))
end

--- Which window a side is: "driver" if it is the driver's eye side (eyeSide +1 right / -1 left; nil = left-hand
-- drive), else "passenger".
function M.windowFor(side, eyeSide)
  return side == (eyeSide or -1) and "driver" or "passenger"
end

--- True if the segment p -> q runs through the box shrunk by OWN_BOX_SHRINK.
function M.crossesBox(p, q, box)
  local d = B.sub(q, p)
  local len = B.len(d)
  if len < 1e-6 then return false end
  local tIn = B.rayBox(p, B.scale(d, 1 / len), len, box, -M.OWN_BOX_SHRINK)
  return tIn ~= nil
end

--- Shot status: "blocked" (no shot), "glass" (the side window breaks first) or "clear".
-- a = { yawDeg (aim point from the car), frontBlockDeg, crossesOwn, windowIntact }
function M.status(a)
  local block = a.frontBlockDeg or M.FRONT_BLOCK_DEG
  if block > 0 and math.abs(a.yawDeg) < block then return "blocked" end
  if a.crossesOwn then return "blocked" end
  if a.windowIntact then return "glass" end
  return "clear"
end

--- Spread as a fraction of half the screen height (for the crosshair gap), fovDeg vertical.
function M.spreadFrac(spreadDeg, fovDeg)
  local halfTan = math.tan(math.rad((fovDeg or 60) * 0.5))
  if halfTan <= 0 then return 0 end
  return math.tan(math.rad(spreadDeg or 0)) / halfTan
end

return M

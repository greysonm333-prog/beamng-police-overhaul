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
--   * Where the gun is (Greyson's markup, 2026-12-09 run): the driver holds it out of the driver window at
--     arm's reach (ARM_OUT beyond the car's side, a little ahead of and below the eye). Any line from there
--     that does not run through your own car is a shot: the whole half of the world on the driver's side,
--     forward along the car included (not just what the head sees through the window).
--   * Targets on the passenger side: the driver points the gun across the cabin from inside (CABIN_REACH
--     toward the passenger) and the round has to leave through the passenger window; a line that leaves
--     through the windshield, the rear window or the roof is no shot.
--   * A closed, unbroken window the round has to pass breaks on the first shot (yellow crosshair); open,
--     broken or no window on that side = clear (white). The old "no shots near straight ahead" cone is off by
--     default (gun.frontBlockDeg).
local B = require("pog_lib/ballistics")

local M = {}

M.FRONT_BLOCK_DEG = 0    -- default off: optional cone around straight ahead with no shots (old rule)
M.TP_RAISE = 0.18        -- third person: crosshair height above the screen centre, fraction of half the height
M.ARM_OUT = 0.35         -- m: the gun hand beyond the side of the car's box (driver window, arm out)
M.ARM_FWD = 0.30         -- m: ... ahead of the driver's eye
M.ARM_DOWN = 0.12        -- m: ... below the driver's eye
M.CABIN_REACH = 0.35     -- m: the gun hand inside the cabin toward the passenger window (across-the-car shots)
M.EYE_GUESS = { f = 0, r = 0.38, u = 0.40 } -- m from the box centre when the car reports no driver eye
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

--- Index of the box axis closest to the given direction (1..3).
function M.axisAlong(box, dir)
  local best, bestDot = 1, -1
  for i = 1, 3 do
    local d = math.abs(B.dot(box.axes[i], dir))
    if d > bestDot then best, bestDot = i, d end
  end
  return best
end

--- Where a ray starting inside the box leaves it: (axis index of the face, sign of that face), or nil when the
-- start is outside or the direction is zero.
function M.exitFace(p, dir, box)
  local rel = B.sub(p, box.center)
  local tExit, axis, sign = math.huge, nil, nil
  for i = 1, 3 do
    local e = B.dot(box.axes[i], rel)
    if math.abs(e) > box.half[i] then return nil end
    local f = B.dot(box.axes[i], dir)
    if math.abs(f) > 1e-9 then
      local t = ((f > 0 and box.half[i] or -box.half[i]) - e) / f
      if t < tExit then tExit, axis, sign = t, i, f > 0 and 1 or -1 end
    end
  end
  return axis, sign
end

--- The driver's eye in the world: from the car's reported eye (car-frame offsets from carPos) or a guess
-- beside the box centre on the eye side.
function M.eyeWorld(carPos, fr, eye, box, eyeSide)
  if eye and eye.f and eye.u then return B.add(carPos, M.fromLocal(fr, eye.f, eye.r or 0, eye.u)) end
  local g = M.EYE_GUESS
  return B.add(box.center, M.fromLocal(fr, g.f, (eyeSide or -1) * g.r, g.u))
end

--- The gun hand out of the driver window: ARM_OUT beyond the box side on the eye side, ARM_FWD ahead of and
-- ARM_DOWN below the eye.
function M.armHand(box, fr, eyePos, eyeSide)
  local f, _, u = M.toLocal(B.sub(eyePos, box.center), fr)
  local side = eyeSide or -1
  return B.add(box.center, M.fromLocal(fr, f + M.ARM_FWD, side * (M.halfWidth(box, fr.right) + M.ARM_OUT),
    u - M.ARM_DOWN))
end

--- The gun hand pointed across the cabin: CABIN_REACH from the eye toward the passenger side, ARM_FWD ahead,
-- ARM_DOWN below (inside the car).
function M.cabinHand(fr, eyePos, eyeSide)
  return B.add(eyePos, M.fromLocal(fr, M.ARM_FWD, -(eyeSide or -1) * M.CABIN_REACH, -M.ARM_DOWN))
end

--- The shot the player would fire at `target`:
-- a = { box, fr, carPos, eye (car report or nil), eyeSide (+1/-1, nil = left-hand drive), target,
--       frontBlockDeg, windows = { driver = true/false, passenger = true/false } (true = closed glass there) }
-- Returns { status = "clear" | "glass" | "blocked", which = "driver" | "passenger", muzzle }.
function M.solve(a)
  local box, fr, side = a.box, a.fr, a.eyeSide or -1
  local eyePos = M.eyeWorld(a.carPos or box.center, fr, a.eye, box, side)
  local hand = M.armHand(box, fr, eyePos, side)
  local windows = a.windows or {}
  local block = a.frontBlockDeg or M.FRONT_BLOCK_DEG
  if block > 0 and math.abs(M.yawDeg(B.sub(a.target, box.center), fr)) < block then
    return { status = "blocked", which = "driver", muzzle = hand }
  end
  if not M.crossesBox(hand, a.target, box) then
    return { status = windows.driver and "glass" or "clear", which = "driver", muzzle = hand }
  end
  local _, lat = M.toLocal(B.sub(a.target, box.center), fr)
  if (lat >= 0 and 1 or -1) ~= side then
    local cabin = M.cabinHand(fr, eyePos, side)
    local dir = B.norm(B.sub(a.target, cabin))
    local axis, sign
    if dir then axis, sign = M.exitFace(cabin, dir, box) end
    local latAxis = M.axisAlong(box, fr.right)
    if axis == latAxis and sign * B.dot(box.axes[latAxis], fr.right) * side < 0 then
      return { status = windows.passenger and "glass" or "clear", which = "passenger", muzzle = cabin }
    end
    return { status = "blocked", which = "passenger", muzzle = cabin }
  end
  return { status = "blocked", which = "driver", muzzle = hand }
end

--- Spread as a fraction of half the screen height (for the crosshair gap), fovDeg vertical.
function M.spreadFrac(spreadDeg, fovDeg)
  local halfTan = math.tan(math.rad((fovDeg or 60) * 0.5))
  if halfTan <= 0 then return 0 end
  return math.tan(math.rad(spreadDeg or 0)) / halfTan
end

return M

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
--     arm's reach (HAND_OUT beyond the door glass, level with the head). Any line from there
--     that does not run through your own car is a shot: the whole half of the world on the driver's side,
--     forward along the car included (not just what the head sees through the window).
--   * Targets on the passenger side: the driver points the gun across the cabin from inside (CABIN_REACH
--     toward the passenger) and the round has to leave through the passenger window; a line that leaves
--     through the windshield, the rear window or the roof is no shot.
--   * Targets behind (Greyson, run 8: "shoot through the rear glass during a getaway"): turned back over the seat,
--     out through the rear window (upper half of the tail; the trunk lid below blocks).
--   * A closed, unbroken window the round has to pass breaks on the first shot (yellow crosshair); open,
--     broken or no window on that side = clear (white). The old "no shots near straight ahead" cone is off by
--     default (gun.frontBlockDeg).
local B = require("pog_lib/ballistics")

local M = {}

M.FRONT_BLOCK_DEG = 0    -- default off: optional cone around straight ahead with no shots (old rule)
M.TP_RAISE = 0.18        -- third person: crosshair height above the screen centre, fraction of half the height
-- The gun hand out of the driver window (Greyson 2026-12-11, top-down screenshots: "aligned with the dummy's
-- head, and like half a foot outside the window"). Measured from the driver's door glass the car reports;
-- until then from the box side, which the mirrors widen, so the hand sat ~0.45 m out and 0.3 m ahead.
M.HAND_OUT = 0.15        -- m: the gun hand beyond the driver's door glass (half a foot)
M.HAND_FWD = 0           -- m: ... ahead of the driver's eye (level with the head)
M.HAND_DOWN = 0.05       -- m: ... below the driver's eye
M.GLASS_INSET = 0.25     -- m: door glass inside the box side when the car reports none (mirrors, tumblehome)
M.HAND_CLEAR = 0.12      -- m: the own-car test box on the driver side ends this far inside the hand (the
                         -- zone Greyson approved 2026-12-10 stays: forward along the car still shoots)
M.ARM_FWD = 0.30         -- m: the hand across the cabin / over the seat: ahead of the driver's eye ...
M.ARM_DOWN = 0.12        -- m: ... below the driver's eye
M.CABIN_REACH = 0.35     -- m: the gun hand inside the cabin toward the passenger window (across-the-car shots)
M.EYE_GUESS = { f = 0, r = 0.38, u = 0.40 } -- m from the box centre when the car reports no driver eye
-- Run-8 limits (Greyson's walkthrough, 2026-12-09):
M.ARM_INWARD_DEG = 4     -- deg: the arm out of the window can point at most this far in toward the car's other
                         -- side (no shots across the hood / right-front from the driver's hand)
M.WINDOW_FWD = 0.90      -- m: the passenger window reaches this far ahead of the eye (A-pillar beyond; 0.55
                         -- until 2026-12-10, Greyson: the front part of the window refused shots) ...
M.WINDOW_BACK = 0.95     -- m: ... and this far behind it (B-pillar / rear door glass)
M.BELT_BELOW = 0.45      -- m: the window sill is this far below the eye (lower = door / body)
M.REAR_REACH = 0.35      -- m: shooting back over the seat: the hand behind the eye ...
M.REAR_IN = 0.20         -- m: ... and toward the car's centre
M.REAR_SILL_BELOW = 0.25 -- m: the rear window's lower edge below the eye (lower = trunk lid)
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

--- Third-person cursor aim (Greyson 2026-12-10, "free-cursor" drive-bys as in GTA-style games): the ray from
-- the camera through the mouse cursor. fx, fy = the cursor as fractions of the view (0,0 top left .. 1,1 bottom
-- right), aspect = view width / height, cam = { pos, fwd, right, up, fovDeg (vertical) }. The exact inverse of
-- the game's own world-to-screen math (core/vehicleTriggers.lua worldPosToScreenPercent01, 0.40.6), so the
-- ray runs through the pixel under the cursor. Returns origin, unit direction.
function M.cursorRay(cam, fx, fy, aspect)
  if not (cam.right and cam.up and fx and fy) then return cam.pos, cam.fwd end
  local halfTan = math.tan(math.rad((cam.fovDeg or 60) * 0.5))
  local nx, ny = 2 * fx - 1, 1 - 2 * fy
  local d = B.add(cam.fwd, B.add(B.scale(cam.right, nx * halfTan * (aspect or 16 / 9)), B.scale(cam.up, ny * halfTan)))
  return cam.pos, B.norm(d) or cam.fwd
end

M.ORBIT_QUIET_S = 0.25 -- s after the mouse last turned the camera before the cursor aims again

--- How third person aims right now (pure; the gun feeds it what the game reports):
--   "orbit"  - the player is swinging the camera with the mouse (right button held: the game locks the mouse,
--              or the mouse turned the camera within ORBIT_QUIET_S and the cursor has stood still since: a
--              locked mouse moves the camera, not the cursor, so a moving cursor is never a swing): crosshair
--              hidden, no shots;
--   "cursor" - the crosshair is the mouse cursor;
--   "centre" - the fixed crosshair a little above the screen centre: cursor aim switched off, no cursor
--              position, or the camera was last turned by a pad / keys (like the game's own aim for car
--              triggers: the cursor counts again as soon as the mouse moves).
-- s = { enabled, locked, cursor (bool), cursorMovedAt, rotatedAt, rotatedBy ("relative" = mouse,
-- "absolute" = pad / keys), now }; times in seconds on one clock.
function M.thirdPersonMode(s)
  if not s.enabled then return "centre" end
  local sinceTurn = s.rotatedAt and s.now and (s.now - s.rotatedAt) or math.huge
  local movedSince = s.rotatedAt ~= nil and (s.cursorMovedAt or -math.huge) > s.rotatedAt
  if s.locked or (s.rotatedBy == "relative" and sinceTurn < M.ORBIT_QUIET_S and not movedSince) then
    return "orbit"
  end
  if not s.cursor then return "centre" end
  if s.rotatedBy == "absolute" and s.rotatedAt and (s.cursorMovedAt or -math.huge) < s.rotatedAt then
    return "centre"
  end
  return "cursor"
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

--- The gun hand out of the driver window: HAND_OUT beyond the driver's door glass on the eye side, HAND_FWD
-- ahead of and HAND_DOWN below the eye. glassR = the glass's distance from carPos across the car (the car's
-- report); without it the glass is taken GLASS_INSET inside the box side.
function M.armHand(box, fr, eyePos, eyeSide, carPos, glassR)
  local side = eyeSide or -1
  local base, out
  if glassR and carPos then
    base, out = carPos, glassR + M.HAND_OUT
  else
    base, out = box.center, M.halfWidth(box, fr.right) - M.GLASS_INSET + M.HAND_OUT
  end
  local f, _, u = M.toLocal(B.sub(eyePos, base), fr)
  return B.add(base, M.fromLocal(fr, f + M.HAND_FWD, side * out, u - M.HAND_DOWN))
end

--- The own-car box for shots from the hand out of the window: on the driver side it ends HAND_CLEAR inside
-- the hand (the hand sits inside the mirror-wide box), elsewhere it is the box.
function M.armBox(box, fr, hand, eyeSide)
  local lat = M.axisAlong(box, fr.right)
  local _, r = M.toLocal(B.sub(hand, box.center), fr)
  local reach = math.abs(r) - M.HAND_CLEAR + M.OWN_BOX_SHRINK -- crossesBox shrinks by OWN_BOX_SHRINK
  if reach >= box.half[lat] then return box end
  -- move the centre toward the far side so only the driver-side face comes in
  local cut = box.half[lat] - reach
  local half = { box.half[1], box.half[2], box.half[3] }
  half[lat] = box.half[lat] - cut / 2
  local sign = B.dot(box.axes[lat], fr.right) >= 0 and 1 or -1
  local shift = B.scale(box.axes[lat], -(eyeSide or -1) * sign * cut / 2)
  return { center = B.add(box.center, shift), axes = box.axes, half = half }
end

--- The gun hand pointed across the cabin: CABIN_REACH from the eye toward the passenger side, ARM_FWD ahead,
-- ARM_DOWN below (inside the car).
function M.cabinHand(fr, eyePos, eyeSide)
  return B.add(eyePos, M.fromLocal(fr, M.ARM_FWD, -(eyeSide or -1) * M.CABIN_REACH, -M.ARM_DOWN))
end

--- The gun hand turned back over the seat (rear-window shots): REAR_REACH behind the eye, REAR_IN toward the centre.
function M.rearHand(fr, eyePos, eyeSide)
  return B.add(eyePos, M.fromLocal(fr, -M.REAR_REACH, -(eyeSide or -1) * M.REAR_IN, -M.ARM_DOWN))
end

-- Where a ray from inside the box leaves it, in car-frame offsets from the eye: f, r, u (nil if it does not).
local function exitLocal(p, dir, box, fr, eyePos)
  local axis = M.exitFace(p, dir, box)
  if not axis then return nil end
  local rel = B.sub(p, box.center)
  local tExit = math.huge
  for i = 1, 3 do
    local e, f = B.dot(box.axes[i], rel), B.dot(box.axes[i], dir)
    if math.abs(f) > 1e-9 then tExit = math.min(tExit, ((f > 0 and box.half[i] or -box.half[i]) - e) / f) end
  end
  return M.toLocal(B.sub(B.add(p, B.scale(dir, tExit)), eyePos), fr)
end

--- The shot the player would fire at `target`:
-- a = { box, fr, carPos, eye (car report or nil), eyeSide (+1/-1, nil = left-hand drive), target,
--       frontBlockDeg, windows = { driver, passenger, rear = true/false } (true = closed glass there) }
-- Returns { status = "clear" | "glass" | "blocked", which = "driver" | "passenger" | "rear", muzzle }.
-- Order: the arm out of the driver window (not pointing more than ARM_INWARD_DEG in toward the car); a target
-- behind: back over the seat through the rear window (upper half of the tail); a target on the passenger side:
-- across the cabin through the passenger window (between the pillars, above the sill); else no shot.
function M.solve(a)
  local box, fr, side = a.box, a.fr, a.eyeSide or -1
  local eyePos = M.eyeWorld(a.carPos or box.center, fr, a.eye, box, side)
  local hand = M.armHand(box, fr, eyePos, side, a.carPos, a.eye and a.eye.glassR)
  local windows = a.windows or {}
  local block = a.frontBlockDeg or M.FRONT_BLOCK_DEG
  if block > 0 and math.abs(M.yawDeg(B.sub(a.target, box.center), fr)) < block then
    return { status = "blocked", which = "driver", muzzle = hand }
  end
  local armDir = B.norm(B.sub(a.target, hand))
  local inward = armDir and B.dot(armDir, fr.right) * -side or 0
  if armDir and inward <= math.sin(math.rad(M.ARM_INWARD_DEG))
    and not M.crossesBox(hand, a.target, M.armBox(box, fr, hand, side)) then
    return { status = windows.driver and "glass" or "clear", which = "driver", muzzle = hand }
  end
  local tf = M.toLocal(B.sub(a.target, eyePos), fr)
  if tf < 0 then
    local rear = M.rearHand(fr, eyePos, side)
    local dir = B.norm(B.sub(a.target, rear))
    local axis, sign
    if dir then axis, sign = M.exitFace(rear, dir, box) end
    local lonAxis = M.axisAlong(box, fr.fwd)
    if axis == lonAxis and sign * B.dot(box.axes[lonAxis], fr.fwd) < 0 then
      local _, _, u = exitLocal(rear, dir, box, fr, eyePos)
      if u and u >= -M.REAR_SILL_BELOW then
        return { status = windows.rear and "glass" or "clear", which = "rear", muzzle = rear }
      end
    end
  end
  local _, lat = M.toLocal(B.sub(a.target, box.center), fr)
  if (lat >= 0 and 1 or -1) ~= side then
    local cabin = M.cabinHand(fr, eyePos, side)
    local dir = B.norm(B.sub(a.target, cabin))
    local axis, sign
    if dir then axis, sign = M.exitFace(cabin, dir, box) end
    local latAxis = M.axisAlong(box, fr.right)
    if axis == latAxis and sign * B.dot(box.axes[latAxis], fr.right) * side < 0 then
      local f, _, u = exitLocal(cabin, dir, box, fr, eyePos)
      if f and f <= M.WINDOW_FWD and f >= -M.WINDOW_BACK and u >= -M.BELT_BELOW then
        return { status = windows.passenger and "glass" or "clear", which = "passenger", muzzle = cabin }
      end
    end
    return { status = "blocked", which = "passenger", muzzle = cabin }
  end
  return { status = "blocked", which = "driver", muzzle = hand }
end

M.LEAN_START = 0.45 -- m inside the car's side where the gunshot starts to sound like outside (head moving out)
M.LEAN_SPAN = 0.55  -- m further out where it is fully the outside sound

--- How far the listener (camera) is out of the car, 0 = in the seat .. 1 = outside (head out of the window,
-- or any camera away from the car), for the gunshot's inside/outside cross-fade. Gradual, unlike the camera's
-- inside/outside flag, which flips when the head crosses the car's side.
function M.outsideMix(camPos, box, fr)
  local f, r, u = M.toLocal(B.sub(camPos, box.center), fr)
  local len = M.halfWidth(box, fr.fwd)
  local hgt = M.halfWidth(box, fr.up)
  if math.abs(f) > len + 0.5 or math.abs(u) > hgt + 0.8 then return 1 end
  local x = (math.abs(r) - (M.halfWidth(box, fr.right) - M.LEAN_START)) / M.LEAN_SPAN
  return math.max(0, math.min(1, x))
end

--- Spread as a fraction of half the screen height (for the crosshair gap), fovDeg vertical.
function M.spreadFrac(spreadDeg, fovDeg)
  local halfTan = math.tan(math.rad((fovDeg or 60) * 0.5))
  if halfTan <= 0 then return 0 end
  return math.tan(math.rad(spreadDeg or 0)) / halfTan
end

return M

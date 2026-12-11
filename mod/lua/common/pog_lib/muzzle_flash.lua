--- The muzzle flash of the player's gun as a handful of triangles (pure, unit-tested).
--
-- Greyson's first run (2026-12-09): the old flash (a 22 cm cone of four solid triangles plus five petals, shown
-- for 60 ms an arm's length from the eye) was "too much" and "literally just looks like a yellow triangle".
-- This one is a small star burst that always faces the eye:
--
--   glow    a small soft-edged disc behind everything (orange, see-through);
--   spikes  SPIKES thin slivers of different lengths around the muzzle, each an orange outer sliver with a
--           shorter pale-yellow one on top;
--   core    a tiny white-hot disc in the middle;
--   tongue  seen from the side only: a thin flame along the shot, so a third-person view shows the direction.
--
-- Greyson 2026-12-11: "i dont see any muzzle flash". The 2026-12-09 star was ~2 cm across in first person
-- (MAX_TAN cap), about 9 cm from the street, and lived 32 ms: one or two frames, often none worth seeing. Now
-- about twice the size, 60 ms and at least MIN_FRAMES drawn frames; the gun draws it from both faces.
--
-- It lives LIFE_S (about four frames at 70 fps), shrinks and cools from white-yellow to orange while it does, and is
-- never wider on screen than MAX_TAN (the tangent of the angle between its centre and its longest spike), so
-- a muzzle right next to the first-person camera cannot fill the view.
--
--   local f = MF.new({ pos = muzzle, dir = shotDir, rand = math.random, scale = 1 })
--   local n = MF.build(f, ageS, camPos, out)   -- out[1..n] = { a, b, c, colour }
--
-- Colours are the constant tables in M.COLOURS: the adapter's drawTriSolid caches its packed colour per table.
local B = require("pog_lib/ballistics")

local M = {}

M.LIFE_S = 0.06                  -- s the flash shows
M.MIN_FRAMES = 3                 -- drawn frames at least, however slow the frame rate
M.SPIKES = 7                     -- slivers around the muzzle
M.SPIKE_LEN_M = { 0.06, 0.16 }   -- m, shortest / longest sliver at scale 1
M.SPIKE_HALF_WIDTH_M = 0.012     -- m, half the width of a sliver at its root
M.SPIKE_INNER = 0.55             -- length and width of the pale inner sliver relative to the outer one
M.SPIKE_JITTER = 0.55            -- share of the even spacing a sliver's direction may wander
M.CORE_RADIUS_M = 0.02           -- m, white-hot centre
M.GLOW_RADIUS_M = 0.06           -- m, soft disc behind the star
M.DISC_SIDES = 8                 -- triangles of the core and of the glow
M.TONGUE_LEN_M = 0.26            -- m, flame along the shot (side views)
M.TONGUE_HALF_WIDTH_M = 0.02     -- m
M.TONGUE_MIN_SIDE = 0.25         -- sine of the angle between view and shot below which there is no tongue
M.MAX_TAN = 0.06                 -- widest half-angle on screen (about 3.4 deg: ~55 px of a 1080p view)
M.SHRINK = 0.5                   -- share of its size the flash loses over its life
M.COOL_AT = 0.5                  -- share of its life after which the cooler colours are used

--- Constant colour tables { r, g, b, a } (never build one per frame, see the header).
M.COLOURS = {
  coreHot = { 1, 1, 0.94, 1 }, coreCool = { 1, 0.9, 0.62, 0.95 },
  innerHot = { 1, 0.93, 0.62, 0.95 }, innerCool = { 1, 0.74, 0.34, 0.85 },
  outerHot = { 1, 0.66, 0.2, 0.8 }, outerCool = { 0.95, 0.42, 0.1, 0.6 },
  glowHot = { 1, 0.55, 0.15, 0.28 }, glowCool = { 0.9, 0.36, 0.08, 0.16 },
}

local UP = { x = 0, y = 0, z = 1 }
local SIDE = { x = 1, y = 0, z = 0 }

--- A new flash for one shot. o = { pos, dir (unit), rand (0..1 generator), scale (default 1) }.
-- Every shot gets its own sliver directions, lengths and widths.
function M.new(o)
  local rand = o.rand or math.random
  local spikes = {}
  local step = 2 * math.pi / M.SPIKES
  local roll = rand() * 2 * math.pi
  for i = 1, M.SPIKES do
    spikes[i] = {
      angle = roll + (i - 1 + (rand() - 0.5) * M.SPIKE_JITTER) * step,
      len = M.SPIKE_LEN_M[1] + rand() * (M.SPIKE_LEN_M[2] - M.SPIKE_LEN_M[1]),
      width = M.SPIKE_HALF_WIDTH_M * (0.7 + rand() * 0.6),
    }
  end
  return { pos = o.pos, dir = o.dir, scale = o.scale or 1, spikes = spikes }
end

local function put(out, n, a, b, c, colour)
  n = n + 1
  local t = out[n]
  if not t then
    t = {}
    out[n] = t
  end
  t.a, t.b, t.c, t.colour = a, b, c, colour
  return n
end

-- point at `pos` + x * right + y * up
local function at(pos, right, up, x, y)
  return { x = pos.x + right.x * x + up.x * y, y = pos.y + right.y * x + up.y * y,
    z = pos.z + right.z * x + up.z * y }
end

local function disc(out, n, pos, right, up, radius, colour)
  local prev = at(pos, right, up, radius, 0)
  for i = 1, M.DISC_SIDES do
    local th = i / M.DISC_SIDES * 2 * math.pi
    local nextP = at(pos, right, up, math.cos(th) * radius, math.sin(th) * radius)
    n = put(out, n, pos, prev, nextP, colour)
    prev = nextP
  end
  return n
end

local function sliver(out, n, pos, right, up, angle, len, halfWidth, colour)
  local cx, cy = math.cos(angle), math.sin(angle)
  return put(out, n, at(pos, right, up, -cy * halfWidth, cx * halfWidth),
    at(pos, right, up, cy * halfWidth, -cx * halfWidth), at(pos, right, up, cx * len, cy * len), colour)
end

--- The flash's triangles `age` seconds after the shot, for a camera at camPos (nil: seen along the shot).
-- Fills out[1..n] with { a, b, c, colour } (tables are reused) and returns n; 0 once the flash is over.
function M.build(flash, age, camPos, out)
  if not flash or age < 0 or age >= M.LIFE_S then return 0 end
  local pos, dir = flash.pos, flash.dir
  local toMuzzle = camPos and B.sub(pos, camPos) or nil
  local dist = toMuzzle and B.len(toMuzzle) or 0
  local view = (dist > 1e-6) and B.scale(toMuzzle, 1 / dist) or dir
  local right = B.norm(B.cross(view, UP)) or B.norm(B.cross(view, SIDE)) or SIDE
  local up = B.cross(right, view)

  local k = age / M.LIFE_S
  local size = flash.scale * (1 - M.SHRINK * k)
  if dist > 1e-6 then
    -- never wider on screen than MAX_TAN: the longest sliver sets the limit
    size = math.min(size, M.MAX_TAN * dist / M.SPIKE_LEN_M[2])
  end
  local C = M.COLOURS
  local cool = k >= M.COOL_AT
  local n = 0

  n = disc(out, n, pos, right, up, M.GLOW_RADIUS_M * size, cool and C.glowCool or C.glowHot)

  -- tongue: only when the shot runs across the view; in the plane of the screen, so it never shows edge-on
  local across = B.sub(dir, B.scale(view, B.dot(dir, view)))
  local side = B.len(across)
  if side >= M.TONGUE_MIN_SIDE then
    local along = B.scale(across, 1 / side)
    local wide = B.cross(view, along)
    local len, half = M.TONGUE_LEN_M * size * side, M.TONGUE_HALF_WIDTH_M * size
    local tip = B.add(pos, B.scale(along, len))
    n = put(out, n, B.add(pos, B.scale(wide, half)), B.sub(pos, B.scale(wide, half)), tip,
      cool and C.outerCool or C.outerHot)
    n = put(out, n, B.add(pos, B.scale(wide, half * M.SPIKE_INNER)), B.sub(pos, B.scale(wide, half * M.SPIKE_INNER)),
      B.add(pos, B.scale(along, len * M.SPIKE_INNER)), cool and C.innerCool or C.innerHot)
  end

  for _, s in ipairs(flash.spikes) do
    n = sliver(out, n, pos, right, up, s.angle, s.len * size, s.width * size, cool and C.outerCool or C.outerHot)
  end
  for _, s in ipairs(flash.spikes) do
    n = sliver(out, n, pos, right, up, s.angle, s.len * size * M.SPIKE_INNER, s.width * size * M.SPIKE_INNER,
      cool and C.innerCool or C.innerHot)
  end
  n = disc(out, n, pos, right, up, M.CORE_RADIUS_M * size, cool and C.coreCool or C.coreHot)
  return n
end

return M

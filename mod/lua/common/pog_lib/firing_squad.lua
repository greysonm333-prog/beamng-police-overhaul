--- "Firing squad" weapons test: where each round comes from and where it is aimed (pure, unit-tested).
--
-- Greyson 2026-12-10: "tons of bullets hit ur car in random spread", like the police volley (which fires from
-- one point off the left side) but with a choice of side (front / back / left / right, or all around), gun, rate,
-- rounds, spread and distance. A squad of shooters stands in a line across the chosen side, `distanceM` from the
-- car's skin, and they take turns; "around" spreads them evenly around the car. Each round is aimed at a random
-- point over the face of the car the shooter sees (AIM_SHARE of its width and height); the gun's spread is added
-- by the weapons module when it fires. Positions are worked out at the moment of each shot, so a moving car is
-- followed.
--
--   local volley = FS.volley(opts, rand)
--   local s = FS.shot(i, opts, volley, car, rand) -- s.origin, s.aim; car = { center, fwd, axes, half }
--   local gapS = FS.gap(opts.rpm, weaponRpm)
local B = require("pog_lib/ballistics")

local M = {}

M.SIDES = { "left", "right", "front", "back", "around" }
M.SPACING_M = 2.5   -- m between shooters standing in a line
M.HEIGHT_M = 0.4    -- m above the car's centre: shoulder height of a standing shooter, roughly
M.AIM_SHARE = 0.85  -- share of the car's half-width / half-height the aim points cover
M.MIN_RPM = 10
M.MAX_RPM = 3000

local UP = { x = 0, y = 0, z = 1 }

-- half-extent of the car's box along direction d
local function extent(car, d)
  local e = 0
  for i = 1, 3 do e = e + car.half[i] * math.abs(B.dot(car.axes[i], d)) end
  return e
end

local function horizontal(v)
  return B.norm({ x = v.x, y = v.y, z = 0 }) or { x = 0, y = 1, z = 0 }
end

local function rotate(v, a)
  local c, s = math.cos(a), math.sin(a)
  return { x = v.x * c - v.y * s, y = v.x * s + v.y * c, z = 0 }
end

--- Random choices made once per volley (where "around" starts).
function M.volley(_, rand)
  return { angle = rand() * 2 * math.pi }
end

--- Seconds between rounds for a squad rate of `rpm` rounds per minute (0 or nil = the gun's own rate).
function M.gap(rpm, weaponRpm)
  local r = (rpm and rpm > 0) and rpm or weaponRpm or 600
  return 60 / math.max(M.MIN_RPM, math.min(M.MAX_RPM, r))
end

--- Round i (1-based) of the volley: { origin, aim, dir (from the car out to the shooter) }.
function M.shot(i, opts, volley, car, rand)
  local n = math.max(1, math.floor(opts.shooters or 1))
  local j = (i - 1) % n + 1
  local fwd = horizontal(car.fwd)
  local left = { x = -fwd.y, y = fwd.x, z = 0 }
  local side = opts.side or "left"
  local dir, offset
  if side == "around" then
    dir = rotate(fwd, volley.angle + 2 * math.pi * (j - 1) / n)
    offset = 0
  else
    if side == "right" then dir = B.scale(left, -1)
    elseif side == "front" then dir = fwd
    elseif side == "back" then dir = B.scale(fwd, -1)
    else dir = left end
    offset = (j - (n + 1) / 2) * M.SPACING_M
  end
  local across = { x = -dir.y, y = dir.x, z = 0 }
  local origin = B.add(car.center, B.add(B.scale(dir, (opts.distanceM or 15) + extent(car, dir)),
    B.add(B.scale(across, offset), B.scale(UP, M.HEIGHT_M))))
  local aim = B.add(car.center, B.add(B.scale(across, (rand() * 2 - 1) * extent(car, across) * M.AIM_SHARE),
    B.scale(UP, (rand() * 2 - 1) * extent(car, UP) * M.AIM_SHARE)))
  return { origin = origin, aim = aim, dir = dir }
end

return M

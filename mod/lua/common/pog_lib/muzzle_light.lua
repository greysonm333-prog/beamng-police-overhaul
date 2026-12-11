--- A short warm light at the muzzle when a gun fires at night (pure, unit-tested).
--
-- Greyson 2026-12-11: "muzzle flash should have small light at night. Toggle on/off in case it drips performance".
-- Cheap by design: a pool of a few PointLights made once and reused, no shadows, a small radius, a flash of
-- LIFE_S (a real flash lasts a few milliseconds; a frame or three is what the eye can catch), only at night and
-- only near the camera. The game side owns the lights; this module decides which one to use and how bright it is.
local M = {}

M.POOL = 3             -- lights made at most (rounds of a burst take turns)
M.LIFE_S = 0.06        -- s from full to dark
M.RANGE_M = 7          -- m the light reaches
M.LUMENS = 2500        -- PointLight intensity at full (the helicopter's nav lights use 400 at 10 m)
M.COLOR = "1 0.66 0.32 1" -- warm orange-yellow, like the flash itself
M.MAX_CAMERA_M = 150   -- further from the camera the light is not worth drawing

--- Should a shot light up its surroundings? enabled = the setting, night = the game's time of day says night,
-- cameraM = distance from the camera (nil = unknown: light it).
function M.wanted(enabled, night, cameraM)
  if not (enabled and night) then return false end
  return cameraM == nil or cameraM <= M.MAX_CAMERA_M
end

--- Brightness 0..1 at age (s) since the shot: full at once, then down to dark at LIFE_S.
function M.envelope(age)
  if type(age) ~= "number" or age < 0 or age >= M.LIFE_S then return 0 end
  local x = age / M.LIFE_S
  return (1 - x) * (1 - x)
end

--- Pool of n lights' timings.
function M.pool(n)
  local p = { n = n or M.POOL, litAt = {} }
  for i = 1, p.n do p.litAt[i] = -math.huge end
  return p
end

--- Light to use for a shot at time now: the one lit longest ago (a dark one if any is dark). Marks it lit.
function M.take(p, now)
  local best = 1
  for i = 2, p.n do
    if p.litAt[i] < p.litAt[best] then best = i end
  end
  p.litAt[best] = now
  return best
end

--- How many lights are still lit at time now.
function M.lit(p, now)
  local n = 0
  for i = 1, p.n do
    if now - p.litAt[i] < M.LIFE_S then n = n + 1 end
  end
  return n
end

return M

--- How late a sound arrives: distance over the speed of sound (pure, unit-tested).
--
-- Greyson 2026-12-11 ("realism"): a rifle fired 300 m away is heard almost a second after it fires, so its round
-- (900 m/s, there in a third of a second) cracks past and hits before the bang arrives. Until then every sound
-- played the moment its event happened.
local M = {}

M.SPEED_OF_SOUND = 343 -- m/s in air at 20 C
M.MIN_DISTANCE_M = 7   -- closer than this (about a frame of delay) sounds play at once
M.MAX_DELAY_S = 3      -- about 1 km; anything further is barely audible anyway

--- Delay (s) of a sound made distance (m) from the listener.
function M.delay(distance)
  if type(distance) ~= "number" or distance < M.MIN_DISTANCE_M then return 0 end
  return math.min(M.MAX_DELAY_S, distance / M.SPEED_OF_SOUND)
end

--- Delay (s) between two points {x, y, z}; 0 when either is missing.
function M.between(a, b)
  if not (a and b) then return 0 end
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return M.delay(math.sqrt(dx * dx + dy * dy + dz * dz))
end

return M
